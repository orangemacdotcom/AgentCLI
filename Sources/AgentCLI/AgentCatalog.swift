import Foundation

/// One choice in the agent picker.
struct Agent: Identifiable, Hashable {
    /// Stable id used for selection and to remember the last choice.
    let id: String
    /// Value passed to `claude --agent`. `nil` runs plain Claude.
    let cliName: String?
    /// Friendly name, e.g. "Moriarty".
    let displayName: String
    /// Short role shown in parentheses, e.g. "qa".
    let role: String?
    let summary: String
    /// The agent's definition file, and for an alias the base agent's file it points to.
    var fileURL: URL? = nil
    var baseFileURL: URL? = nil
    /// Where the agent comes from when it isn't one of your own: "project" or a plugin's name.
    var source: String? = nil

    var label: String {
        if let role { return "\(displayName) (\(role))" }
        return displayName
    }

    static let plainClaude = Agent(
        id: "__plain__",
        cliName: nil,
        displayName: "Claude",
        role: nil,
        summary: "A plain Claude Code session with your default settings, no agent."
    )

    /// A shell tab, opened with "New Terminal Session". Not part of the agent list.
    static let terminal = Agent(
        id: "__terminal__",
        cliName: nil,
        displayName: "Terminal",
        role: nil,
        summary: "A bash shell."
    )

    var isTerminal: Bool { id == Agent.terminal.id }
}

/// Reads the agents `claude --agent` can run: your own in ~/.claude/agents, the project's in
/// <folder>/.claude/agents, and those that installed plugins provide (named "plugin:agent").
enum AgentCatalog {
    static var agentsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/agents", isDirectory: true)
    }

    /// One folder or list of agent files, and how its agents are named and labelled.
    private struct AgentSource {
        var files: [URL]
        /// Plugin name, used as the "plugin:" prefix; nil for your own and project agents.
        var namespace: String?
        /// Badge shown in the picker; nil for your own agents.
        var label: String?
    }

    private static let recentLock = NSLock()
    private static var recent: (directory: String?, date: Date, agents: [Agent])?

    /// Reads the agents for a folder. Calls a moment apart (for example one per tab being
    /// reopened at launch) share one read of the disk.
    static func load(projectDirectory: String? = nil) -> [Agent] {
        recentLock.lock()
        if let r = recent, r.directory == projectDirectory, Date().timeIntervalSince(r.date) < 2 {
            recentLock.unlock()
            return r.agents
        }
        recentLock.unlock()
        let agents = readAgents(projectDirectory: projectDirectory)
        recentLock.lock()
        recent = (projectDirectory, Date(), agents)
        recentLock.unlock()
        return agents
    }

    private static func readAgents(projectDirectory: String?) -> [Agent] {
        struct Entry {
            let name: String; let description: String; let fileBase: String; let url: URL
            let source: String?; let namespace: String?
        }

        // Later sources win a name clash, matching Claude Code: plugins, then yours, then the project's.
        var sources = pluginSources()
        sources.append(AgentSource(files: markdownFiles(in: agentsDirectory), namespace: nil, label: nil))
        if let projectDirectory {
            let dir = URL(fileURLWithPath: projectDirectory).appendingPathComponent(".claude/agents")
            if dir.standardizedFileURL != agentsDirectory.standardizedFileURL {
                sources.append(AgentSource(files: markdownFiles(in: dir), namespace: nil, label: "project"))
            }
        }

        // Dedupe by agent name; within a folder prefer the file whose name matches the agent name.
        var byName: [String: Entry] = [:]
        for source in sources {
            var seenHere = Set<String>()
            for url in source.files {
                guard let text = try? String(contentsOf: url, encoding: .utf8),
                      let fm = frontMatter(text),
                      let short = fm["name"], !short.isEmpty else { continue }
                let name = source.namespace.map { "\($0):\(short)" } ?? short
                let entry = Entry(name: name,
                                  description: fm["description"] ?? "",
                                  fileBase: url.deletingPathExtension().lastPathComponent,
                                  url: url, source: source.label, namespace: source.namespace)
                if seenHere.contains(name), let existing = byName[name],
                   existing.fileBase.lowercased() == short.lowercased() { continue }
                seenHere.insert(name)
                byName[name] = entry
            }
        }

        // "Alias for the qa agent (display name moriarty). <rest>"
        let aliasPattern = try! NSRegularExpression(
            pattern: #"^Alias for the ([\w:-]+) agent \(display name ([^)]+)\)\.?\s*(.*)$"#,
            options: [.dotMatchesLineSeparators])

        var aliasTargets = Set<String>()
        var agents: [Agent] = []
        // A fixed order, so the same agent wins a tie every time.
        for entry in byName.keys.sorted().compactMap({ byName[$0] }) {
            let d = entry.description
            let range = NSRange(d.startIndex..., in: d)
            if let m = aliasPattern.firstMatch(in: d, range: range),
               let target = Range(m.range(at: 1), in: d),
               let display = Range(m.range(at: 2), in: d),
               let rest = Range(m.range(at: 3), in: d) {
                aliasTargets.insert(String(d[target]))
                agents.append(Agent(id: entry.name,
                                    cliName: entry.name,
                                    displayName: capitalized(String(d[display])),
                                    // "team-skills:qa" shows as "qa"; the plugin has its own badge.
                                    role: String(d[target].split(separator: ":").last ?? d[target]),
                                    summary: String(d[rest]),
                                    fileURL: entry.url,
                                    baseFileURL: byName[String(d[target])]?.url,
                                    source: entry.source))
            } else {
                agents.append(Agent(id: entry.name,
                                    cliName: entry.name,
                                    displayName: capitalized(String(entry.name.split(separator: ":").last ?? Substring(entry.name))),
                                    role: nil,
                                    summary: d,
                                    fileURL: entry.url,
                                    source: entry.source))
            }
        }

        // Base agents that have a named alias (qa -> Moriarty) are shown once, by name.
        agents.removeAll { $0.role == nil && aliasTargets.contains($0.id) }
        // The same agent often comes from more than one place, for example Moriarty in
        // ~/.claude/agents and team-skills:moriarty in a plugin. Show it once, preferring the
        // copy, then a plugin's (the order Claude Code itself prefers). Project agents never
        // hide another agent this way: a folder you open (maybe a repo you just cloned) could
        // otherwise slip its own agent in under a familiar name. A project agent with the very
        // same name already replaced yours above, as Claude Code does.
        let rank: (Agent) -> Int = { $0.source == nil ? 1 : 0 }
        var best: [String: Agent] = [:]
        for agent in agents where agent.source != "project" {
            let key = agent.displayName.lowercased()
            if let kept = best[key], rank(kept) > rank(agent) || (rank(kept) == rank(agent) && kept.id < agent.id) { continue }
            best[key] = agent
        }
        agents = agents.filter { $0.source == "project" || best[$0.displayName.lowercased()]?.id == $0.id }
        // Most-used agents first (by sessions started from the picker), then the rest A–Z.
        let uses = Prefs.agentUseCounts
        agents.sort { a, b in
            let ua = uses[a.id] ?? 0, ub = uses[b.id] ?? 0
            if ua != ub { return ua > ub }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
        return [Agent.plainClaude] + agents
    }

    private static func markdownFiles(in dir: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "md" && $0.lastPathComponent != "README.md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: Plugins

    private static var pluginsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/plugins", isDirectory: true)
    }

    /// Agents from installed plugins: those your organization syncs to you, and those you
    /// turned on in ~/.claude/settings.json ("enabledPlugins").
    private static func pluginSources() -> [AgentSource] {
        var roots: [(name: String, dir: URL)] = []
        let fm = FileManager.default

        // Organization plugins: plugins/synced/<org>/manifest.json names each plugin and the
        // folder generation in use ("team-skills~g2"); older generations are left behind.
        let synced = pluginsDirectory.appendingPathComponent("synced")
        for org in (try? fm.contentsOfDirectory(at: synced, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: org.appendingPathComponent("manifest.json")),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let plugins = json["plugins"] as? [[String: Any]] else { continue }
            for plugin in plugins {
                guard let name = plugin["name"] as? String else { continue }
                let generation = plugin["generation"] as? Int ?? 0
                let folder = generation > 0 ? "\(name)~g\(generation)" : name
                roots.append((name, org.appendingPathComponent(folder)))
            }
        }

        // Marketplace plugins turned on in settings: "name@marketplace": true.
        let settingsURL = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
        if let data = try? Data(contentsOf: settingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let enabled = json["enabledPlugins"] as? [String: Any] {
            for (key, value) in enabled where (value as? Bool) == true {
                let parts = key.split(separator: "@", maxSplits: 1).map(String.init)
                guard parts.count == 2, let dir = marketplacePluginDirectory(name: parts[0], marketplace: parts[1])
                else { continue }
                roots.append((parts[0], dir))
            }
        }

        var seen = Set<String>()
        return roots.compactMap { root in
            guard !seen.contains(root.name) else { return nil }
            let files = pluginAgentFiles(in: root.dir)
            guard !files.isEmpty else { return nil }
            seen.insert(root.name)
            return AgentSource(files: files, namespace: root.name, label: root.name)
        }
    }

    /// A marketplace plugin's installed copy (plugins/cache/<marketplace>/<name>/<version>,
    /// newest first), or failing that its folder inside the marketplace checkout.
    private static func marketplacePluginDirectory(name: String, marketplace: String) -> URL? {
        let fm = FileManager.default
        let cache = pluginsDirectory.appendingPathComponent("cache/\(marketplace)/\(name)")
        let versions = ((try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
        if let newest = versions.first { return newest }
        let market = pluginsDirectory.appendingPathComponent("marketplaces/\(marketplace)")
        for sub in ["plugins", "external_plugins", ""] {
            let dir = sub.isEmpty ? market.appendingPathComponent(name) : market.appendingPathComponent("\(sub)/\(name)")
            if fm.fileExists(atPath: dir.path) { return dir }
        }
        return nil
    }

    /// The agent files a plugin lists in .claude-plugin/plugin.json ("agents"), or its agents/ folder.
    private static func pluginAgentFiles(in dir: URL) -> [URL] {
        let manifest = dir.appendingPathComponent(".claude-plugin/plugin.json")
        var listed: [String] = []
        if let data = try? Data(contentsOf: manifest),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let one = json["agents"] as? String { listed = [one] }
            if let many = json["agents"] as? [String] { listed = many }
        }
        var files: [URL] = []
        for path in listed {
            let url = dir.appendingPathComponent(path).standardizedFileURL
            // Stay inside the plugin's folder.
            guard url.path.hasPrefix(dir.standardizedFileURL.path + "/") else { continue }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                files += isDir.boolValue ? markdownFiles(in: url) : [url]
            }
        }
        return files.isEmpty ? markdownFiles(in: dir.appendingPathComponent("agents")) : files
    }

    private static func capitalized(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }

    /// Minimal YAML front matter reader: top-level `key: value` pairs, including block values
    /// written as `key: |` (lines kept) or `key: >` (lines folded into one), and plain values
    /// continued on indented lines.
    private static func frontMatter(_ text: String) -> [String: String]? {
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        let body = Array(lines.dropFirst().prefix { $0.trimmingCharacters(in: .whitespaces) != "---" })

        var result: [String: String] = [:]
        var i = 0
        while i < body.count {
            let line = body[i]
            i += 1
            guard let colon = line.firstIndex(of: ":"),
                  !line.hasPrefix(" "), !line.hasPrefix("\t") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            // Indented lines (and blank lines between them) that follow belong to this key.
            var continuation: [String] = []
            while i < body.count,
                  body[i].hasPrefix(" ") || body[i].hasPrefix("\t") || body[i].trimmingCharacters(in: .whitespaces).isEmpty {
                continuation.append(body[i].trimmingCharacters(in: .whitespaces))
                i += 1
            }
            while continuation.last?.isEmpty == true { continuation.removeLast() }

            if let style = value.first, style == "|" || style == ">", value.count <= 2 {
                // Block scalar: "|" keeps line breaks, ">" folds lines into spaces.
                value = style == "|"
                    ? continuation.joined(separator: "\n")
                    : continuation.split(separator: "", omittingEmptySubsequences: true)
                        .map { $0.joined(separator: " ") }.joined(separator: "\n")
            } else {
                if !continuation.isEmpty {
                    value = ([value] + continuation.filter { !$0.isEmpty }).joined(separator: " ")
                }
                if value.count >= 2,
                   let f = value.first, let l = value.last,
                   (f == "\"" && l == "\"") || (f == "'" && l == "'") {
                    value = String(value.dropFirst().dropLast())
                }
            }
            result[key] = value
        }
        return result
    }
}

enum Prefs {
    private static let agentKey = "lastAgentID"
    private static let useCountsKey = "agentUseCounts"

    /// How many sessions each agent has been started with, keyed by agent id.
    static var agentUseCounts: [String: Int] {
        (UserDefaults.standard.dictionary(forKey: useCountsKey) as? [String: Int]) ?? [:]
    }

    static func recordUse(of agentID: String) {
        var counts = agentUseCounts
        counts[agentID, default: 0] += 1
        UserDefaults.standard.set(counts, forKey: useCountsKey)
    }
    private static let dirKey = "lastDirectory"

    static var lastAgentID: String? {
        get { UserDefaults.standard.string(forKey: agentKey) }
        set { UserDefaults.standard.set(newValue, forKey: agentKey) }
    }

    static var lastDirectory: String {
        // Don't check the folder here: looking inside a protected folder (Documents, Desktop…)
        // makes macOS ask for access. It's checked only when a session actually starts.
        get {
            UserDefaults.standard.string(forKey: dirKey)
                ?? FileManager.default.homeDirectoryForCurrentUser.path
        }
        set {
            UserDefaults.standard.set(newValue, forKey: dirKey)
            var recent = recentDirectories.filter { $0 != newValue }
            recent.insert(newValue, at: 0)
            UserDefaults.standard.set(Array(recent.prefix(3)), forKey: recentKey)
        }
    }

    private static let recentKey = "recentDirectories"

    /// The last three folders sessions started in, newest first. Like `lastDirectory`,
    /// these aren't checked here; a folder that's gone is caught when the session starts.
    static var recentDirectories: [String] {
        UserDefaults.standard.stringArray(forKey: recentKey) ?? []
    }
}
