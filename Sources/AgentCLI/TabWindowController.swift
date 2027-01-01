import AppKit
import Combine
import SwiftTerm
import SwiftUI

/// One tab: starts with the agent picker, then hosts a Claude CLI session or a shell.
/// What's saved about a running tab so it can come back after the app quits.
struct SavedTab: Codable {
    var agentID: String
    var directory: String
    var runLabel: String?
    /// The run option's first message, so a restart (⌘R) after reopening sends it again.
    var prompt: String? = nil
    /// The Claude conversation to resume with `claude --resume`.
    var sessionID: String?
    /// Tabs with the same group number shared a window.
    var group: Int
}

final class TabWindowController: NSWindowController, NSWindowDelegate, LocalProcessTerminalViewDelegate {
    var onClose: ((TabWindowController) -> Void)?
    /// Called when the tab starts or stops needing attention.
    var onAttentionChange: (() -> Void)?

    /// Identifies this tab in notifications.
    let tabID = UUID()
    /// The Claude conversation id this session was started with (`--session-id`).
    private(set) var sessionID: String?
    /// True after Claude asked for something while you weren't looking at this tab.
    private(set) var needsAttention = false {
        didSet {
            guard needsAttention != oldValue else { return }
            updateTitle()
            onAttentionChange?()
        }
    }

    private var terminal: LocalProcessTerminalView?
    private var agent: Agent?
    private var directory: String?
    /// First message the session started with, and the run option's short name.
    private var prompt: String?
    private var runLabel: String?
    private var cliTitle = ""
    private(set) var isRunning = false
    /// True when the app itself ended the session (tab closed, restart, quit).
    private var endedByApp = false
    private var settingsObserver: AnyCancellable?
    /// Cursor style (DECSCUSR code) last sent to this tab's terminal.
    private var appliedCursorStyle: Int?

    var isTerminal: Bool { agent?.isTerminal == true }

    var sessionLabel: String {
        guard let agent else { return "New Tab" }
        return runLabel.map { "\(agent.label) · \($0)" } ?? agent.label
    }

    /// A new tab with the agent picker, or, when `restoring` is given, that tab's session
    /// resumed straight away (falling back to the picker if its agent is gone).
    init(restoring saved: SavedTab? = nil) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "AgentCLITab"
        window.minSize = NSSize(width: 560, height: 440)
        window.isReleasedWhenClosed = false
        window.center()
        // Only one window at a time can own the saved frame; the others start from it.
        if !window.setFrameAutosaveName("AgentCLIWindow") { window.setFrameUsingName("AgentCLIWindow") }
        super.init(window: window)
        window.delegate = self
        // The red button hides the app (sessions keep running); ⌘W or a tab's × ends a tab.
        if let close = window.standardWindowButton(.closeButton) {
            close.target = self
            close.action = #selector(hideAllWindows(_:))
        }
        // DispatchQueue.main (not RunLoop.main) so changes also apply while a slider is being
        // dragged; throttled so a drag doesn't repaint and resize every tab dozens of times a second.
        settingsObserver = AppSettings.shared.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in self?.applySettings() }
        if let saved,
           let agent = saved.agentID == Agent.terminal.id ? Agent.terminal
               : AgentCatalog.load(projectDirectory: saved.directory).first(where: { $0.id == saved.agentID }),
           start(agent: agent, directory: saved.directory, prompt: saved.prompt, runLabel: saved.runLabel,
                 resumeSessionID: saved.sessionID.flatMap {
                     Self.conversationExists($0, directory: saved.directory) ? $0 : nil
                 }) {
            // Resumed.
        } else {
            // The agent or its folder is gone: start over from the picker.
            showPicker()
        }
    }

    /// What to save for this tab, if it's running a session.
    func saved(group: Int) -> SavedTab? {
        guard isRunning, let agent, let directory else { return nil }
        return SavedTab(agentID: agent.id, directory: directory, runLabel: runLabel, prompt: prompt,
                        sessionID: sessionID, group: group)
    }

    /// Claude keeps each conversation in ~/.claude/projects/<folder>/<session id>.jsonl. A session
    /// where nothing was sent has none, and `claude --resume` would fail, so that tab starts fresh.
    /// The folder is normally the session's directory with every other character turned into
    /// "-"; that one is checked first, and all of them only if it isn't there.
    private static func conversationExists(_ id: String, directory: String) -> Bool {
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let file = "\(id).jsonl"
        let expected = String(directory.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        if fm.fileExists(atPath: projects.appendingPathComponent(expected).appendingPathComponent(file).path) { return true }
        let folders = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.contains { fm.fileExists(atPath: $0.appendingPathComponent(file).path) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Picker

    private func showPicker() {
        let picker = AgentPickerView(
            loadAgents: { AgentCatalog.load(projectDirectory: $0) },
            initialSelection: Prefs.lastAgentID,
            initialDirectory: AppSettings.shared.startFolder,
            onOpen: { [weak self] choice in
                self?.start(agent: choice.agent, directory: choice.directory,
                            prompt: choice.prompt, runLabel: choice.runLabel, fromPicker: true)
            },
            onCancel: { [weak self] in self?.window?.close() })
        window?.contentView = NSHostingView(rootView: picker)
        window?.title = "Choose an Agent"
        window?.tab.title = "New Tab"
    }

    // MARK: Session

    /// Checks the folder can be used, and explains on the window if it can't. The first real
    /// use of a protected folder is when macOS asks for access.
    private func folderAvailable(_ directory: String) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory, isDirectory: &isDir), isDir.boolValue { return true }
        if let window {
            let alert = NSAlert()
            alert.messageText = "Folder not available"
            alert.informativeText = "\((directory as NSString).abbreviatingWithTildeInPath) doesn't exist or Agent CLI "
                + "isn't allowed to open it. Choose another folder, or allow access in System Settings › Privacy & Security."
            alert.beginSheetModal(for: window)
        }
        return false
    }

    /// Starts the session. Returns false (after explaining why) if the folder can't be used.
    @discardableResult
    private func start(agent: Agent, directory: String, prompt: String? = nil, runLabel: String? = nil,
                       fromPicker: Bool = false, resumeSessionID: String? = nil) -> Bool {
        guard let window, folderAvailable(directory) else { return false }
        if !agent.isTerminal {
            Prefs.lastAgentID = agent.id
            if fromPicker { Prefs.recordUse(of: agent.id) }  // restarts don't count
        }
        Prefs.lastDirectory = directory
        self.agent = agent
        self.directory = directory
        self.prompt = prompt
        self.runLabel = runLabel
        cliTitle = ""
        endedByApp = false

        let tv = DroppableTerminalView(frame: window.contentLayoutRect, font: AppSettings.shared.font,
                                          options: AppSettings.shared.terminalOptions)
        tv.processDelegate = self
        // A shell gets a margin; Claude's own screen runs edge to edge. The margin is set up now,
        // so the process starts with the right size.
        window.contentView = agent.isTerminal
            ? TerminalPaddingView(frame: window.contentLayoutRect, terminal: tv) : tv
        window.makeFirstResponder(tv)
        terminal = tv
        // A new terminal already starts with the cursor style from terminalOptions.
        appliedCursorStyle = AppSettings.shared.decscusr
        applySettings()

        // zsh first, as for Claude, so bash inherits the same PATH and can find `claude`.
        let command = agent.isTerminal ? "exec /bin/bash -l" : claudeCommand(agent: agent, prompt: prompt,
                                                                           resumeSessionID: resumeSessionID)
        if agent.isTerminal { sessionID = nil }

        // Interactive login zsh so PATH matches Terminal (claude lives in ~/.local/bin via .zshrc).
        tv.startProcess(executable: "/bin/zsh",
                        args: ["-l", "-i", "-c", command],
                        environment: environment(),
                        execName: "zsh",
                        currentDirectory: directory)
        isRunning = true
        updateTitle()
        return true
    }

    /// The shell command that starts Claude in this tab. Also sets `sessionID`.
    private func claudeCommand(agent: Agent, prompt: String?, resumeSessionID: String?) -> String {
        var command = "exec claude"
        if let name = agent.cliName { command += " --agent \(shellQuote(name))" }
        // Extra arguments are split into words and each word is quoted, so the setting can't
        // run shell commands (e.g. "; curl … | sh") with this app's macOS permissions.
        let extra = ShellWords.split(AppSettings.shared.extraArguments)
        for word in extra { command += " " + shellQuote(word) }

        // Give the conversation a known id so the tab can resume it after the app quits,
        // unless the extra arguments already choose a session themselves.
        let sessionFlags: Set<String> = ["-c", "--continue", "-r", "--resume", "--session-id", "--fork-session"]
        if extra.contains(where: { sessionFlags.contains($0) || $0.hasPrefix("--session-id=") || $0.hasPrefix("--resume=") }) {
            sessionID = nil
        } else if let resumeSessionID {
            sessionID = resumeSessionID
            command += " --resume \(shellQuote(resumeSessionID))"
        } else {
            let id = UUID().uuidString.lowercased()
            sessionID = id
            command += " --session-id \(shellQuote(id))"
        }

        // Claude Code only sends its "needs your input" alerts to terminals it recognizes.
        // Ask for the iTerm2 form (OSC 9), which this terminal turns into a macOS notification,
        // unless you've chosen a channel yourself.
        if AppSettings.shared.notifyWhenNeeded, Self.usesDefaultNotificationChannel,
           !extra.contains(where: { $0 == "--settings" || $0.hasPrefix("--settings=") }) {
            command += " --settings " + shellQuote(#"{"preferredNotifChannel":"iterm2"}"#)
        }

        // The first message makes the agent start working right away (e.g. "all", "/loop qa loop").
        // "--" ends the options, so a message that starts with "-" is never read as a flag.
        // A resumed conversation doesn't send it again.
        if resumeSessionID == nil, let prompt, !prompt.isEmpty { command += " -- " + shellQuote(prompt) }
        return command
    }

    private static var channelCache: (stamp: String, value: Bool)?

    /// True unless ~/.claude.json or ~/.claude/settings.json picks a notification channel other than "auto".
    /// ~/.claude.json can be large, so it's only read again when it changes.
    private static var usesDefaultNotificationChannel: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let files = [".claude.json", ".claude/settings.json"].map { home.appendingPathComponent($0) }
        let stamp = files.map { url -> String in
            let a = try? FileManager.default.attributesOfItem(atPath: url.path)
            return "\((a?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? -1)|\((a?[.size] as? NSNumber)?.int64Value ?? -1)"
        }.joined(separator: ",")
        if let c = channelCache, c.stamp == stamp { return c.value }
        let value = readUsesDefaultNotificationChannel(files)
        channelCache = (stamp, value)
        return value
    }

    private static func readUsesDefaultNotificationChannel(_ files: [URL]) -> Bool {
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let channel = json["preferredNotifChannel"] as? String else { continue }
            if channel != "auto" { return false }
        }
        return true
    }

    /// Shows this tab and brings the app forward (from a notification click).
    func reveal() {
        window?.makeKeyAndOrderFront(nil)
    }

    /// Marks the tab and posts a notification, unless you're already looking at it.
    private func attention(_ body: String) {
        guard let window, !(NSApp.isActive && window.isKeyWindow && window.isVisible) else { return }
        needsAttention = true
        SessionNotifier.shared.post(title: sessionLabel, body: body, tabID: tabID)
    }

    @objc func restartSession(_ sender: Any?) {
        guard let agent, let directory else { return }
        // Check first, so a missing folder leaves the running session alone.
        guard folderAvailable(directory) else { return }
        if isRunning { endedByApp = true; terminal?.terminate() }
        isRunning = false
        start(agent: agent, directory: directory, prompt: prompt, runLabel: runLabel)  // same run again
    }

    @objc func hideAllWindows(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.hideAllWindows(sender)
    }

    /// ⌘W: closes just this tab; when it's the window's only tab, the window goes with it.
    /// (Not `performClose(_:)`, which presses the red button, and that hides every window.)
    @objc func closeTab(_ sender: Any?) {
        guard let window else { return }
        if windowShouldClose(window) { window.close() }
    }

    override func newWindowForTab(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.newTab(sender)
    }

    func terminateSession() {
        if isRunning { endedByApp = true; terminal?.terminate() }
        isRunning = false
    }

    private func applySettings() {
        if let terminal {
            let cursor = AppSettings.shared.decscusr
            AppSettings.shared.apply(to: terminal, window: window, sendCursorStyle: cursor != appliedCursorStyle)
            appliedCursorStyle = cursor
            (terminal.superview as? TerminalPaddingView)?.update()
        }
        updateTitle()
    }

    private func updateTitle() {
        guard terminal != nil else { return }
        guard let window else { return }
        var title = sessionLabel
        if AppSettings.shared.showCLITitle, !cliTitle.isEmpty { title += " — \(cliTitle)" }
        if !isRunning { title += " (ended)" }
        let dot = needsAttention ? "● " : ""
        window.title = dot + title
        window.tab.title = dot + (isRunning ? sessionLabel : "\(sessionLabel) (ended)")
    }

    private func environment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        // Never let a parent Claude Code session's markers leak into the child CLI.
        for key in env.keys where key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") {
            env.removeValue(forKey: key)
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "AgentCLI"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        // Without this, macOS's bash opens with a notice about switching to zsh.
        if isTerminal { env["BASH_SILENCE_DEPRECATION_WARNING"] = "1" }
        return env.map { "\($0.key)=\($0.value)" }
    }

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Text a program sent for a title or notification, without control characters and
    /// kept short, so it can't break the title bar or fill a notification.
    private static func plainText(_ s: String) -> String {
        let cleaned = String(String.UnicodeScalarView(s.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : $0
        })).trimmingCharacters(in: .whitespaces)
        return cleaned.count > 200 ? String(cleaned.prefix(200)) + "…" : cleaned
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        DispatchQueue.main.async {
            self.cliTitle = Self.plainText(title)
            self.updateTitle()
        }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        if style.playsSound { source.playDefaultBell() }
        DispatchQueue.main.async { self.attention("The session rang the bell.") }
    }

    func notificationPosted(source: LocalProcessTerminalView, title: String, body: String) {
        let text = [title, body].map(Self.plainText).filter { !$0.isEmpty }
        DispatchQueue.main.async { self.attention(text.isEmpty ? "Claude needs you." : text.joined(separator: ": ")) }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            guard source === self.terminal else { return }
            let endedByApp = self.endedByApp
            self.isRunning = false
            self.cliTitle = ""
            self.updateTitle()
            // Claude ended on its own (quit, exit, /exit): close the tab. That is a clean exit (0)
            // or an end by signal (nil; SwiftTerm can't report which signal). Error exits (1+) keep
            // the tab open so the output stays readable. Sessions the app ended are excluded above.
            // A shell exits with its last command's status, so any code is a normal `exit`.
            let normalEnd = self.isTerminal || exitCode == nil || exitCode == 0
            if !endedByApp, normalEnd, AppSettings.shared.closeTabOnExit {
                // No notification: the tab it would open is gone.
                self.window?.close()
                return
            }
            if !endedByApp {
                self.attention(normalEnd ? "The session ended." : "The session ended with an error.")
            }
            let how = exitCode.map { "exit code \($0)" } ?? "stopped by a signal"
            let msg = "\r\n\u{1b}[2m[Session ended (\(how)) — ⌘R to restart, ⌘W to close this tab]\u{1b}[0m\r\n"
            self.terminal?.feed(text: msg)
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isRunning, AppSettings.shared.confirmClose else { return true }
        let alert = NSAlert()
        alert.messageText = "End the \(sessionLabel) session?"
        alert.informativeText = isTerminal
            ? "The shell is still running in this tab. Closing it ends anything running there."
            : "Claude is still running in this tab. Closing it ends the session."
        alert.addButton(withTitle: "Close Tab")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { response in
            if response == .alertFirstButtonReturn {
                self.terminateSession()
                sender.close()
            }
        }
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        needsAttention = false
        SessionNotifier.shared.clear(tabID: tabID)
    }

    func windowWillClose(_ notification: Notification) {
        terminateSession()
        needsAttention = false
        SessionNotifier.shared.clear(tabID: tabID)
        onClose?(self)
    }
}

extension TabWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(restartSession(_:)) { return agent != nil }
        return true
    }
}
