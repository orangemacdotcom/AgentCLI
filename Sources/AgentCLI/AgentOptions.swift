import CryptoKit
import Foundation

/// One way to start an agent, e.g. Moriarty "All" → first message "all".
struct RunOption: Codable, Hashable, Identifiable {
    var label: String
    var detail: String
    /// First message sent to the agent. `{input}` is replaced with what the user types.
    var prompt: String
    /// Label for the text the user must type; empty when nothing is needed.
    var input: String

    var id: String { label + "\u{1F}" + prompt }
    var needsInput: Bool { prompt.contains("{input}") }

    /// False when there's nothing to choose between: no options, or only the generic "Run"
    /// that the lookup returns for an agent whose definition describes none.
    static func offersChoice(_ options: [RunOption]) -> Bool {
        guard let only = options.first, options.count == 1 else { return !options.isEmpty }
        return only.needsInput || only.label != "Run"
    }

    func resolvedPrompt(with text: String) -> String {
        prompt.replacingOccurrences(of: "{input}", with: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Works out each agent's run options by asking Claude to read its definition, so new
/// agents and changed switches are picked up without changing this app. Results are
/// cached per agent and reused until the definition files (or the roster README) change.
final class AgentOptionsStore {
    static let shared = AgentOptionsStore()

    enum LookupError: LocalizedError {
        case noDefinition, launchFailed(String), timedOut, badOutput(String)
        var errorDescription: String? {
            switch self {
            case .noDefinition: return "The agent's definition file couldn't be read."
            case .launchFailed(let why): return "Couldn't start the Claude CLI (\(why))."
            case .timedOut: return "Claude took too long to answer."
            case .badOutput(let why): return "Claude's answer couldn't be read (\(why))."
            }
        }
    }

    private struct CacheEntry: Codable { var fingerprint: String; var options: [RunOption]; var date: Date }
    /// A lookup that failed, kept so new tabs don't retry it (and pay for it) again and again.
    private struct Failure { var fingerprint: String; var error: Error; var date: Date }
    /// How long a failed lookup is remembered, unless the agent's files change or you press ↻.
    private let failureMemory: TimeInterval = 60 * 60

    /// Bump when the lookup prompt or schema changes so old answers are re-read.
    private let promptVersion = "3"
    /// Guards cache, waiting, failures and generation. Only quick work happens while it's held:
    /// file reads, hashing and disk writes are done outside it, so the picker never waits on them.
    private let queue = DispatchQueue(label: "AgentOptionsStore")
    /// Writes the cache file, in the order the changes were made.
    private let ioQueue = DispatchQueue(label: "AgentOptionsStore.io", qos: .utility)
    private var cache: [String: CacheEntry] = [:]
    private var waiting: [String: [(Result<[RunOption], Error>) -> Void]] = [:]
    private var failures: [String: Failure] = [:]
    /// Bumped by clearCache, so a lookup already running doesn't write its old answer back.
    private var generation = 0
    /// Each agent's fingerprint, reused while its files' sizes and dates stay the same, so
    /// drawing the agent list doesn't read and hash every definition again.
    private var fingerprints: [String: (stamp: String, value: String)] = [:]
    private let fingerprintLock = NSLock()

    private init() { cache = loadCache() }

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Agent CLI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private var cacheURL: URL { Self.supportDirectory.appendingPathComponent("agent-options.json") }

    /// Posted on main whenever a lookup starts or finishes, so the picker can update its markers.
    static let didChange = Notification.Name("AgentOptionsStoreDidChange")

    enum Status { case ready, reading, failed, unknown }

    /// Where an agent's options are kept. Your own agents keep their name; project and plugin
    /// agents use their file, so a project's copy of "qa" and yours don't replace each other.
    private func key(for agent: Agent) -> String {
        guard agent.source != nil, let file = agent.fileURL else { return agent.id }
        return file.path
    }

    // MARK: Public

    /// Where this agent's run options stand, for the marker in the agent list.
    func status(for agent: Agent) -> Status {
        let k = key(for: agent)
        let fp = fingerprint(for: agent)
        return queue.sync {
            if let fp, cache[k]?.fingerprint == fp { return .ready }
            if waiting[k] != nil { return .reading }
            if let fp, failureLocked(k, fp) != nil { return .failed }
            return .unknown
        }
    }

    /// Options already worked out for this exact definition, without asking Claude.
    func cachedOptions(for agent: Agent) -> [RunOption]? {
        guard let fp = fingerprint(for: agent) else { return nil }
        let k = key(for: agent)
        return queue.sync { cache[k].flatMap { $0.fingerprint == fp ? $0.options : nil } }
    }

    /// A recent failure for this exact definition. Call on `queue`.
    private func failureLocked(_ k: String, _ fp: String) -> Error? {
        guard let f = failures[k], f.fingerprint == fp,
              Date().timeIntervalSince(f.date) < failureMemory else { return nil }
        return f.error
    }

    /// Returns cached options (or a recent failure), or asks Claude (once at a time per agent).
    /// `forceRefresh` (the ↻ button) always asks again. `background` lookups run at low
    /// priority. Completion runs on main.
    func options(for agent: Agent, forceRefresh: Bool = false, background: Bool = false,
                 completion: @escaping (Result<[RunOption], Error>) -> Void) {
        enum Next { case done(Result<[RunOption], Error>), joined, start(generation: Int) }
        let k = key(for: agent)
        let fp = fingerprint(for: agent)
        // Checking the cache and joining a running lookup happen together, so a lookup that
        // finishes in between can't lead to a second (paid) one.
        let next: Next = queue.sync {
            if !forceRefresh, let fp {
                if let e = cache[k], e.fingerprint == fp { return .done(.success(e.options)) }
                if let error = failureLocked(k, fp) { return .done(.failure(error)) }
            }
            let isFirst = waiting[k] == nil
            waiting[k, default: []].append(completion)
            return isFirst ? .start(generation: generation) : .joined
        }
        let gen: Int
        switch next {
        case .done(let result):
            DispatchQueue.main.async { completion(result) }
            return
        case .joined:
            return
        case .start(let g):
            gen = g
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
        DispatchQueue.global(qos: background ? .utility : .userInitiated).async {
            // The answer is filed under the fingerprint of the files Claude actually read, so an
            // edit made while it was reading still gets read again.
            let (sentFingerprint, result) = self.lookUp(agent)
            let callbacks: [(Result<[RunOption], Error>) -> Void] = self.queue.sync {
                if gen == self.generation, let sentFingerprint {
                    switch result {
                    case .success(let opts):
                        self.cache[k] = CacheEntry(fingerprint: sentFingerprint, options: opts, date: Date())
                        self.failures[k] = nil
                        self.saveCacheLocked()
                    case .failure(let error):
                        self.failures[k] = Failure(fingerprint: sentFingerprint, error: error, date: Date())
                    }
                }
                return self.waiting.removeValue(forKey: k) ?? []
            }
            DispatchQueue.main.async {
                callbacks.forEach { $0(result) }
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
        }
    }

    /// At most this many background lookups run at once, across every prefetch. Each is a
    /// short `claude -p` call.
    private let prefetchSlots = DispatchSemaphore(value: 3)

    /// Quietly works out options for agents that have none cached, a few at a time.
    /// Agents whose lookup failed recently are skipped until the hour is up or their files change.
    /// Project agents are skipped too: they come from whatever folder you open, maybe a repo
    /// you just cloned, so their definitions go to Claude only when you choose one.
    /// Safe to call often: agents already cached or already being read are skipped.
    func prefetch(_ agents: [Agent]) {
        guard AppSettings.shared.useClaudeForRunOptions else { return }
        DispatchQueue.global(qos: .utility).async { self.prefetchNow(agents) }
    }

    private func prefetchNow(_ agents: [Agent]) {
        let missing = agents.filter { $0.cliName != nil && $0.source != "project" && status(for: $0) == .unknown }
        for agent in missing {
            prefetchSlots.wait()
            // A lookup that's already running (from the picker or an earlier prefetch)
            // just gets another callback, so nothing is read twice.
            options(for: agent, background: true) { _ in self.prefetchSlots.signal() }
        }
    }

    /// Main thread only.
    private var lastPrefetchAll: Date?

    /// Prefetches every agent in ~/.claude/agents and installed plugins, if run options are
    /// turned on in Settings. Called at launch and when the app comes forward (at most once a
    /// minute), so a new tab usually finds its options already worked out. Call on main.
    func prefetchAll(force: Bool = false) {
        guard AppSettings.shared.useClaudeForRunOptions else { return }
        if !force, let last = lastPrefetchAll, Date().timeIntervalSince(last) < 60 { return }
        lastPrefetchAll = Date()
        DispatchQueue.global(qos: .utility).async { self.prefetchNow(AgentCatalog.load()) }
    }

    /// Forgets every answer and reads them all again ("Re-read All Agents' Options").
    func clearCache() {
        queue.sync {
            cache = [:]
            failures = [:]
            generation += 1
            saveCacheLocked()
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        prefetchAll(force: true)
    }

    // MARK: Last choice per agent

    func lastOptionID(for agent: Agent) -> String? {
        (UserDefaults.standard.dictionary(forKey: "lastRunOption") as? [String: String])?[agent.id]
    }

    func rememberOption(_ id: String, for agent: Agent) {
        var all = (UserDefaults.standard.dictionary(forKey: "lastRunOption") as? [String: String]) ?? [:]
        all[agent.id] = id
        UserDefaults.standard.set(all, forKey: "lastRunOption")
    }

    // MARK: Lookup

    private var rosterURL: URL { AgentCatalog.agentsDirectory.appendingPathComponent("README.txt") }

    private func sources(for agent: Agent) -> [(name: String, data: Data)]? {
        guard let file = agent.fileURL, let main = try? Data(contentsOf: file) else { return nil }
        var parts = [(file.lastPathComponent, main)]
        if let base = agent.baseFileURL, let data = try? Data(contentsOf: base) { parts.append((base.lastPathComponent, data)) }
        if let data = try? Data(contentsOf: rosterURL) { parts.append(("README.txt", data)) }
        return parts
    }

    private func fingerprint(for agent: Agent) -> String? {
        guard let file = agent.fileURL else { return nil }
        let stamp = ([agent.id, file.path] + [file, agent.baseFileURL, rosterURL].compactMap { $0 }.map { url in
            let a = try? FileManager.default.attributesOfItem(atPath: url.path)
            let date = (a?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? -1
            let size = (a?[.size] as? NSNumber)?.int64Value ?? -1
            return "\(date)|\(size)"
        }).joined(separator: "\n")
        let k = key(for: agent)
        fingerprintLock.lock()
        let known = fingerprints[k]
        fingerprintLock.unlock()
        if let known, known.stamp == stamp { return known.value }
        guard let parts = sources(for: agent) else { return nil }
        let value = fingerprint(of: parts, for: agent)
        fingerprintLock.lock()
        fingerprints[k] = (stamp, value)
        fingerprintLock.unlock()
        return value
    }

    private func fingerprint(of parts: [(name: String, data: Data)], for agent: Agent) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(promptVersion.utf8))
        for p in parts {
            hasher.update(data: Data(p.name.utf8))
            hasher.update(data: p.name == "README.txt" ? rosterNotes(p.data, for: agent) : p.data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Only the roster paragraphs that mention this agent count toward its fingerprint, so
    /// editing the notes about one agent doesn't re-read (and pay for) every agent's options.
    private func rosterNotes(_ data: Data, for agent: Agent) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        let names = Set([agent.id, agent.cliName, agent.displayName]
            .compactMap { $0?.lowercased() }
            .flatMap { [$0, String($0.split(separator: ":").last ?? Substring($0))] }
            .filter { $0.count > 1 })
        let mentions = text.components(separatedBy: "\n\n").filter { paragraph in
            let lower = paragraph.lowercased()
            return names.contains { lower.contains($0) }
        }
        return Data(mentions.joined(separator: "\n\n").utf8)
    }

    private static let schema = """
    {"type":"object","additionalProperties":false,"required":["options"],"properties":{"options":{"type":"array","maxItems":6,"items":{"type":"object","additionalProperties":false,"required":["label","detail","prompt","input"],"properties":{"label":{"type":"string"},"detail":{"type":"string"},"prompt":{"type":"string"},"input":{"type":"string"}}}}}}
    """

    private static let instructions = """
    You are helping a launcher app start a Claude Code agent. Below is the agent's definition (for an alias, also the base definition it points to) and possibly the user's agent roster notes. List the distinct ways a person can start a run of this agent by hand, exactly as these files describe them: for example one item, all items, a loop, a dry run, a demo.

    For each option return:
    - label: 1-3 words, e.g. "One issue", "All", "Loop", "Demo".
    - detail: one short sentence saying what it does.
    - prompt: the exact first message that starts it, using the wording the files say triggers it (a slash command such as "/loop deploycheck loop" is fine if the files say so). Put the literal text {input} where the person must supply something.
    - input: if the prompt contains {input}, a short label for what to type (e.g. "Issue number or URL", "Bug description"); otherwise "".

    Rules:
    - Only include options the files actually describe; never invent one.
    - The prompt is a message typed to the agent in chat. Never a shell command, script path or program name (for example never "~/bin/run.sh dry"). A "MODE=..." line is fine only if the agent's definition says it reads that line from its prompt.
    - Leave out modes meant only for scripts or schedulers (e.g. MODE=scheduled, MODE=daily, MODE=reply, batch child runs, single loop passes) unless the files say a person starts them by hand.
    - The roster notes describe how this person starts their agents. If the notes give a start phrase for this agent (for example "hourly \"qa loop\"") and the agent's definition supports that mode, include it, and use "/loop <phrase>" when the definition or notes say loops run through /loop (for example another agent's "/loop deploycheck loop"). Ignore notes about other agents otherwise.
    - Phrases that only make sense after another mode has run (for example "run it for real" after a demo, or "yes" to apply a plan) are not start options. For a normal interactive run, use a short prompt that starts the agent's usual job.
    - The {input} text is always required. If something is optional, make one option without {input} and, if useful, a second option with it.
    - If no distinct options are described, return one option labelled "Run" whose prompt starts the agent's normal job.
    - At most 6 options, most common first, demo last.
    """

    /// Asks Claude for the agent's options. Also returns the fingerprint of the files it sent.
    private func lookUp(_ agent: Agent) -> (String?, Result<[RunOption], Error>) {
        guard let parts = sources(for: agent) else { return (nil, .failure(LookupError.noDefinition)) }
        let fp = fingerprint(of: parts, for: agent)
        return (fp, ask(parts))
    }

    private func ask(_ parts: [(name: String, data: Data)]) -> Result<[RunOption], Error> {
        var input = Self.instructions + "\n"
        for p in parts {
            let label = p.name == "README.txt" ? "roster notes: README.txt" : "file: \(p.name)"
            input += "\n=== \(label) ===\n" + (String(data: p.data, encoding: .utf8) ?? "") + "\n"
        }

        // Runs in the app's support folder: no project settings, no git repo to scan.
        let dir = Self.supportDirectory
        let inputURL = dir.appendingPathComponent("lookup-\(UUID().uuidString).txt")
        do { try input.write(to: inputURL, atomically: true, encoding: .utf8) }
        catch { return .failure(LookupError.launchFailed(error.localizedDescription)) }
        defer { try? FileManager.default.removeItem(at: inputURL) }

        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = [
            "exec claude -p",
            "--model haiku",
            "--tools ''",                    // read-only: Claude gets no tools at all
            "--strict-mcp-config",           // and no MCP servers
            "--setting-sources project",     // skip user hooks such as SessionStart
            "--no-session-persistence",
            "--output-format json",
            "--json-schema \(q(Self.schema))",
            "< \(q(inputURL.path))",
        ].joined(separator: " ")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-i", "-c", command]   // login shell so PATH finds claude
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") { env.removeValue(forKey: key) }
        p.environment = env
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let output: ProcessRunner.Output
        do { output = try ProcessRunner.run(p, timeout: 90) }
        catch { return .failure(LookupError.launchFailed(error.localizedDescription)) }
        if output.timedOut { return .failure(LookupError.timedOut) }
        let data = output.data

        // The JSON result is the last line that starts with "{" (shell startup may print first).
        guard let text = String(data: data, encoding: .utf8),
              let line = text.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        else { return .failure(LookupError.badOutput("no JSON")) }
        if json["is_error"] as? Bool == true {
            return .failure(LookupError.badOutput((json["result"] as? String) ?? "error"))
        }
        guard let structured = json["structured_output"],
              let sdata = try? JSONSerialization.data(withJSONObject: structured),
              let decoded = try? JSONDecoder().decode([String: [RunOption]].self, from: sdata),
              let options = decoded["options"], !options.isEmpty
        else { return .failure(LookupError.badOutput("unexpected shape")) }
        return .success(options.filter { !$0.label.isEmpty && !$0.prompt.isEmpty })
    }

    // MARK: Disk cache

    private func loadCache() -> [String: CacheEntry] {
        guard let data = try? Data(contentsOf: cacheURL),
              let c = try? JSONDecoder().decode([String: CacheEntry].self, from: data) else { return [:] }
        return c
    }

    /// Call on `queue`. The write itself happens on `ioQueue`, outside the lock.
    private func saveCacheLocked() {
        let snapshot = cache, url = cacheURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}
