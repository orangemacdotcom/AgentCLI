import AppKit
import SwiftUI

/// What the user chose to start: the agent, the folder, and optionally a first message.
struct LaunchChoice {
    let agent: Agent
    let directory: String
    /// First message sent to the agent so it starts working; nil just opens it.
    let prompt: String?
    /// Short name of the chosen run option, shown in the tab title (e.g. "All").
    let runLabel: String?
}

struct AgentPickerView: View {
    /// Reads the agents for a folder (project agents depend on it).
    let loadAgents: (String) -> [Agent]
    let onOpen: (LaunchChoice) -> Void
    let onCancel: () -> Void

    @State private var agents: [Agent] { didSet { searchIndex = Self.index(agents) } }
    /// Each agent's searchable text, lowercased once rather than on every keystroke.
    @State private var searchIndex: [String: String]
    @State private var selection: String?
    @State private var directory: String
    /// Set once an agent is chosen: shows the "How should … run?" step.
    @State private var chosen: Agent?
    @State private var query = ""
    /// Bumped when a run-options lookup starts or ends, so the rows' markers redraw.
    @State private var optionsTick = 0

    init(loadAgents: @escaping (String) -> [Agent], initialSelection: String?, initialDirectory: String,
         onOpen: @escaping (LaunchChoice) -> Void, onCancel: @escaping () -> Void) {
        self.loadAgents = loadAgents
        let agents = loadAgents(initialDirectory)
        _agents = State(initialValue: agents)
        _searchIndex = State(initialValue: Self.index(agents))
        self.onOpen = onOpen
        self.onCancel = onCancel
        let valid = agents.contains { $0.id == initialSelection } ? initialSelection : agents.first?.id
        _selection = State(initialValue: valid)
        _directory = State(initialValue: initialDirectory)
    }

    var body: some View {
        if let chosen {
            RunOptionsView(agent: chosen, directory: directory,
                           onBack: { self.chosen = nil },
                           onRun: onOpen)
        } else {
            agentList
        }
    }

    private var agentList: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Which agent would you like to run?")
                        .font(.title2.weight(.semibold))
                    Text("Opens the Claude CLI in this tab using the agent you pick.")
                        .foregroundStyle(.secondary)
                }
            }

            AgentSearchField(text: $query,
                             onMove: moveSelection,
                             onSubmit: { open(selection) })
                .frame(height: 28)

            ScrollViewReader { proxy in
                List(filtered, selection: $selection) { agent in
                    AgentRow(agent: agent, status: status(for: agent))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        // A click opens; the arrow keys only move the selection.
                        .onTapGesture { selection = agent.id; open(agent.id) }
                        .tag(agent.id).id(agent.id)
                }
                .listStyle(.inset(alternatesRowBackgrounds: false))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .overlay {
                    if filtered.isEmpty {
                        Text("No agents match \u{201C}\(query)\u{201D}")
                            .foregroundStyle(.secondary)
                    }
                }
                .onAppear {
                    if let selection { proxy.scrollTo(selection, anchor: .center) }
                }
                .onChange(of: query) { _ in
                    // Keep a match selected so Return always opens something sensible.
                    if !filtered.contains(where: { $0.id == selection }) { selection = filtered.first?.id }
                    if let selection { proxy.scrollTo(selection) }
                }
                .onChange(of: selection) { id in
                    if let id { proxy.scrollTo(id) }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(abbreviated(directory))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(directory)
                Spacer()
                let recents = Prefs.recentDirectories.filter { $0 != directory }
                if recents.isEmpty {
                    Button("Choose Folder…", action: chooseFolder)
                } else {
                    // Click for the folder dialog; the arrow lists recent folders.
                    Menu {
                        Section("Recent Folders") {
                            ForEach(recents, id: \.self) { path in
                                Button(abbreviated(path)) { directory = path }
                            }
                        }
                        Divider()
                        Button("Choose Folder…", action: chooseFolder)
                    } label: {
                        Text("Choose Folder…")
                    } primaryAction: {
                        chooseFolder()
                    }
                    .menuStyle(.borderedButton)
                    .fixedSize()
                    .help("Click to choose a folder, or use the arrow for recent folders")
                }
            }

            HStack {
                Text("Click an agent, or type to search and press Return")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("New Terminal Session") {
                    onOpen(LaunchChoice(agent: .terminal, directory: directory, prompt: nil, runLabel: nil))
                }
            }
            // Return opens the selected agent wherever the keyboard focus is.
            .background {
                Button("Open") { open(selection) }
                    .keyboardShortcut(.defaultAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .padding(28)
        .frame(minWidth: 520, idealWidth: 640, maxWidth: 720, minHeight: 420, maxHeight: 640)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // Work out run options in the background so the next step is instant.
            if AppSettings.shared.useClaudeForRunOptions { AgentOptionsStore.shared.prefetch(agents) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AgentOptionsStore.didChange)) { _ in
            if AppSettings.shared.useClaudeForRunOptions { optionsTick += 1 }
        }
        .onChange(of: directory) { dir in
            // A different folder can have its own project agents.
            agents = loadAgents(dir)
            if !agents.contains(where: { $0.id == selection }) { selection = filtered.first?.id }
            if AppSettings.shared.useClaudeForRunOptions { AgentOptionsStore.shared.prefetch(agents) }
        }
    }

    /// Agents whose name, role or description contain every word typed in the search field.
    private var filtered: [Agent] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return agents }
        return agents.filter { agent in
            let text = searchIndex[agent.id] ?? ""
            return words.allSatisfy { text.contains($0) }
        }
    }

    private static func index(_ agents: [Agent]) -> [String: String] {
        Dictionary(agents.map { agent in
            (agent.id, [agent.displayName, agent.role ?? "", agent.cliName ?? "", agent.source ?? "", agent.summary]
                .joined(separator: " ").lowercased())
        }, uniquingKeysWith: { a, _ in a })
    }

    private func status(for agent: Agent) -> AgentOptionsStore.Status? {
        _ = optionsTick
        guard agent.cliName != nil, AppSettings.shared.useClaudeForRunOptions else { return nil }
        return AgentOptionsStore.shared.status(for: agent)
    }

    /// Up and down arrows typed in the search field move the list selection.
    private func moveSelection(_ step: Int) {
        let list = filtered
        guard !list.isEmpty else { return }
        let current = list.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : list.count)
        selection = list[min(max(current + step, 0), list.count - 1)].id
    }

    private func open(_ id: String?) {
        guard let id, let agent = agents.first(where: { $0.id == id }) else { return }
        if !hasChoices(agent) {
            // Nothing to choose between: open it straight away.
            onOpen(LaunchChoice(agent: agent, directory: directory, prompt: nil, runLabel: nil))
        } else {
            chosen = agent
        }
    }

    /// False when we already know there's nothing to ask: plain Claude, run options turned
    /// off, or an agent whose definition describes none. An agent not read yet gets the
    /// options screen, which opens it if the answer turns out to be "none".
    private func hasChoices(_ agent: Agent) -> Bool {
        guard agent.cliName != nil, AppSettings.shared.useClaudeForRunOptions else { return false }
        guard let cached = AgentOptionsStore.shared.cachedOptions(for: agent) else { return true }
        return RunOption.offersChoice(cached)
    }

    private func chooseFolder() {
        FolderChooser.choose(startingAt: directory, message: "Folder the Claude CLI starts in") { directory = $0 }
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

private struct AgentRow: View {
    let agent: Agent
    /// Where the agent's run options stand; nil hides the marker.
    let status: AgentOptionsStore.Status?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(agent.displayName).font(.headline)
                if let role = agent.role {
                    Text(role)
                        .font(.caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                if let source = agent.source {
                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(.tertiary))
                        .help(source == "project" ? "From this folder's .claude/agents" : "From the \(source) plugin")
                }
                Spacer(minLength: 8)
                marker
            }
            if !agent.summary.isEmpty {
                Text(agent.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var marker: some View {
        switch status {
        case .ready:
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.secondary)
                .help("Run options are ready")
        case .reading:
            ProgressView()
                .controlSize(.small)
                .help("Claude is reading this agent's run options")
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .help("Run options couldn't be read; you can still open the agent or retry on the next screen")
        case .unknown, nil:
            EmptyView()
        }
    }
}

/// Search box above the agent list. It takes focus when the picker opens, and passes
/// the up and down arrows and Return to the list, so you can type, arrow and open.
private struct AgentSearchField: NSViewRepresentable {
    @Binding var text: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search agents"
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: AgentSearchField
        init(_ parent: AgentSearchField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSSearchField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1); return true
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1); return true
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit(); return true
            case #selector(NSResponder.cancelOperation(_:)):
                // Esc clears the search first; with nothing typed it falls through to Cancel.
                if parent.text.isEmpty { return false }
                parent.text = ""; return true
            default: return false
            }
        }
    }
}

/// Step 2: how should the chosen agent run? Options come from Claude reading the
/// agent's definition, plus "Custom instructions" and "Just open", which are always there.
private struct RunOptionsView: View {
    let agent: Agent
    let directory: String
    let onBack: () -> Void
    let onRun: (LaunchChoice) -> Void

    private enum Load { case loading, loaded([RunOption]), failed(String), off }
    private static let customID = "__custom__"
    private static let openID = "__open__"
    private static let statusID = "__status__"

    @State private var load: Load = .loading
    @State private var selection: String?
    @State private var inputText = ""
    /// Bumped when the rows change, so the list scrolls back to the top.
    @State private var scrollRequest = 0
    @FocusState private var listFocused: Bool
    @FocusState private var inputFocused: Bool

    private var options: [RunOption] {
        if case .loaded(let o) = load { return o }
        return []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("How should \(agent.displayName) run?")
                        .font(.title2.weight(.semibold))
                    Text(subtitle).foregroundStyle(.secondary)
                }
                Spacer()
                if case .loading = load {} else if AppSettings.shared.useClaudeForRunOptions {
                    Button { fetch(force: true) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Ask Claude to read \(agent.displayName)'s definition again")
                }
            }

            ScrollViewReader { proxy in
            List(selection: $selection) {
                if case .loading = load {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading \(agent.displayName)'s options…").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    .id(Self.statusID)
                }
                if case .failed(let why) = load {
                    Label("Couldn't read \(agent.displayName)'s options: \(why)", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                        .id(Self.statusID)
                }
                ForEach(options) { option in
                    OptionRow(title: option.label, detail: option.detail, prompt: option.prompt)
                        .clickable { click(option.id) }
                        .tag(option.id).id(option.id)
                }
                OptionRow(title: "Custom instructions…",
                          detail: "Type your own first message for \(agent.displayName).", prompt: nil)
                    .clickable { click(Self.customID) }
                    .tag(Self.customID).id(Self.customID)
                OptionRow(title: "Just open",
                          detail: "Start \(agent.displayName) and wait for you to type.", prompt: nil)
                    .clickable { click(Self.openID) }
                    .tag(Self.openID).id(Self.openID)
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .focused($listFocused)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .onAppear { scrollToTop(proxy) }
            .onChange(of: scrollRequest) { _ in scrollToTop(proxy) }
            }

            if let label = inputLabel {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.callout.weight(.medium))
                    if selection == Self.customID {
                        TextEditor(text: $inputText)
                            .font(.body)
                            .frame(height: 64)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                            .focused($inputFocused)
                    } else {
                        TextField(label, text: $inputText)
                            .textFieldStyle(.roundedBorder)
                            .focused($inputFocused)
                            .onSubmit { if canRun { run(selection) } }
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text((directory as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Back", action: onBack)
                    .keyboardShortcut(.cancelAction)
                Button("Run") { run(selection) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canRun)
            }
        }
        .padding(28)
        .frame(minWidth: 520, idealWidth: 640, maxWidth: 720, minHeight: 420, maxHeight: 640)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { fetch(force: false) }
        .onChange(of: selection) { id in
            inputText = ""
            if let id, needsInput(id) { DispatchQueue.main.async { inputFocused = true } }
        }
    }

    private var subtitle: String {
        switch load {
        case .loading: return "Claude is reading \(agent.displayName)'s definition."
        case .loaded: return "Options read from \(agent.displayName)'s definition by Claude."
        case .failed: return "You can still give your own instructions or just open it."
        case .off: return "Give your own instructions or just open it."
        }
    }

    /// The list can open part-way down: the table scrolls to the selected row before the rows'
    /// real heights are known. Once laid out, show the first row, then the selection if it's
    /// further down.
    private func scrollToTop(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            let top: String
            switch load {
            case .loading, .failed: top = Self.statusID
            case .loaded(let o): top = o.first?.id ?? Self.customID
            case .off: top = Self.customID
            }
            proxy.scrollTo(top, anchor: .top)
            if let selection, selection != top { proxy.scrollTo(selection) }
        }
    }

    private func needsInput(_ id: String) -> Bool {
        id == Self.customID || options.first(where: { $0.id == id })?.needsInput == true
    }

    private var inputLabel: String? {
        guard let id = selection else { return nil }
        if id == Self.customID { return "What should \(agent.displayName) do?" }
        guard let o = options.first(where: { $0.id == id }), o.needsInput else { return nil }
        return o.input.isEmpty ? "Details" : o.input
    }

    private var canRun: Bool {
        guard let id = selection else { return false }
        if needsInput(id) { return !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return true
    }

    private func fetch(force: Bool) {
        guard AppSettings.shared.useClaudeForRunOptions else {
            load = .off
            if selection == nil { selection = Self.openID }
            scrollRequest += 1
            return
        }
        if !force, let cached = AgentOptionsStore.shared.cachedOptions(for: agent) {
            apply(cached)
            return
        }
        load = .loading
        AgentOptionsStore.shared.options(for: agent, forceRefresh: force) { result in
            switch result {
            case .success(let opts):
                // The first read found nothing to choose, and you haven't picked a row
                // while waiting: open the agent. (↻ stays on this screen.)
                if !force, selection == nil, !RunOption.offersChoice(opts) {
                    onRun(LaunchChoice(agent: agent, directory: directory, prompt: nil, runLabel: nil))
                } else {
                    apply(opts)
                }
            case .failure(let error):
                load = .failed(error.localizedDescription)
                if selection == nil { selection = Self.openID }
                scrollRequest += 1
            }
        }
    }

    private func apply(_ opts: [RunOption]) {
        load = .loaded(opts)
        scrollRequest += 1
        let last = AgentOptionsStore.shared.lastOptionID(for: agent)
        let ids = opts.map(\.id) + [Self.customID, Self.openID]
        if let current = selection, ids.contains(current) { return }
        selection = (last.flatMap { ids.contains($0) ? $0 : nil }) ?? opts.first?.id ?? Self.openID
        DispatchQueue.main.async { listFocused = true }
    }

    /// A clicked row starts right away, unless it needs text first.
    private func click(_ id: String) {
        // The second half of a double-click on the agent list must not run a row here.
        guard (NSApp.currentEvent?.clickCount ?? 1) == 1 else { return }
        selection = id
        if !needsInput(id) { run(id) }
    }

    private func run(_ id: String?) {
        guard let id, needsInput(id) ? canRun : true else { return }
        AgentOptionsStore.shared.rememberOption(id, for: agent)
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch id {
        case Self.openID:
            onRun(LaunchChoice(agent: agent, directory: directory, prompt: nil, runLabel: nil))
        case Self.customID:
            onRun(LaunchChoice(agent: agent, directory: directory, prompt: text, runLabel: "Custom"))
        default:
            guard let o = options.first(where: { $0.id == id }) else { return }
            onRun(LaunchChoice(agent: agent, directory: directory,
                               prompt: o.resolvedPrompt(with: text), runLabel: o.label))
        }
    }
}

private extension View {
    /// Makes a whole list row respond to a single click.
    func clickable(_ action: @escaping () -> Void) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
    }
}

private struct OptionRow: View {
    let title: String
    let detail: String
    let prompt: String?

    private var shownPrompt: String? { prompt?.replacingOccurrences(of: "{input}", with: "…") }
    /// Long prompts get their own line, shown in full, so you always see exactly what will
    /// be sent before running it.
    private var promptIsLong: Bool { (shownPrompt?.count ?? 0) > 40 || (shownPrompt?.contains("\n") ?? false) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title).font(.headline)
                if let shownPrompt, !promptIsLong {
                    Text(shownPrompt)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }
            if !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            if let shownPrompt, promptIsLong {
                Text(shownPrompt)
                    .font(.caption.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(.vertical, 4)
    }
}
