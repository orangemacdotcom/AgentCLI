import AppKit
import SwiftUI

final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: SettingsView(settings: .shared))
        window.center()
        window.setFrameAutosaveName("AgentCLISettings")
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        TabView {
            AppearancePane(settings: settings)
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
            TerminalPane(settings: settings)
                .tabItem { Label("Terminal", systemImage: "terminal") }
            SessionsPane(settings: settings)
                .tabItem { Label("Sessions", systemImage: "person.crop.rectangle.stack") }
        }
        .padding(20)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private extension AppSettings {
    func binding(_ key: ReferenceWritableKeyPath<AppSettings, NSColor>) -> Binding<Color> {
        Binding(get: { Color(nsColor: self[keyPath: key]) },
                set: { self[keyPath: key] = NSColor($0) })
    }
}

private struct AppearancePane: View {
    @ObservedObject var settings: AppSettings
    private let fonts = AppSettings.monospacedFontNames

    var body: some View {
        Form {
            Section {
                Picker("Font", selection: $settings.fontName) {
                    ForEach(fonts, id: \.self) { name in
                        Text(displayName(name)).tag(name)
                    }
                }
                LabeledContent("Size") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.fontSize, in: 9...28, step: 1)
                            .frame(minWidth: 160)
                        Stepper(value: $settings.fontSize, in: 9...28, step: 1) {
                            Text("\(Int(settings.fontSize)) pt").monospacedDigit()
                        }
                        .fixedSize()
                    }
                }
            }

            Section {
                Picker("Theme", selection: Binding<String>(
                    get: { "" },
                    set: { name in
                        if let t = AppSettings.themes.first(where: { $0.name == name }) { settings.apply(theme: t) }
                    })) {
                    Text("Choose a preset…").tag("")
                    ForEach(AppSettings.themes) { Text($0.name).tag($0.name) }
                }
                ColorPicker("Text", selection: settings.binding(\.foreground), supportsOpacity: false)
                ColorPicker("Background", selection: settings.binding(\.background), supportsOpacity: false)
                LabeledContent("Background opacity") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.backgroundOpacity, in: 0.3...1.0)
                            .frame(minWidth: 160)
                        Text("\(Int((settings.backgroundOpacity * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                ColorPicker("Cursor", selection: settings.binding(\.cursorColor), supportsOpacity: false)
                ColorPicker("Selection", selection: settings.binding(\.selectionColor), supportsOpacity: false)
            }

            Section {
                Picker("Cursor shape", selection: $settings.cursorShape) {
                    ForEach(AppSettings.CursorShape.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Blinking cursor", isOn: $settings.cursorBlink)
            }

            Section("Preview") {
                Preview(settings: settings)
            }
        }
        .formStyle(.grouped)
    }

    private func displayName(_ name: String) -> String {
        if name == AppSettings.systemFontName { return "SF Mono (System)" }
        if name == BundledFonts.defaultFontName { return "\(BundledFonts.displayName) (Default)" }
        return NSFont(name: name, size: 12)?.displayName ?? name
    }
}

private struct Preview: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("> Moriarty (qa) ready").foregroundColor(Color(nsColor: settings.cursorColor))
            HStack(spacing: 0) {
                Text("claude --agent moriarty ")
                Text("selected").background(Color(nsColor: settings.selectionColor))
                Rectangle().fill(Color(nsColor: settings.cursorColor)).frame(width: 8, height: settings.fontSize + 2)
            }
        }
        .font(Font(settings.font))
        .foregroundColor(Color(nsColor: settings.foreground))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(nsColor: settings.background).opacity(settings.backgroundOpacity),
                    in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct TerminalPane: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Use Option as Meta key", isOn: $settings.optionAsMeta)
                Text("Lets Option-key shortcuts reach the CLI. Turn off to type special characters such as é or ™ with Option.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Allow mouse reporting", isOn: $settings.mouseReporting)
                Text("Lets the CLI use mouse clicks and scrolling. Hold Option to select text anyway.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Scrollback", selection: $settings.scrollback) {
                    Text("1,000 lines").tag(1_000)
                    Text("5,000 lines").tag(5_000)
                    Text("10,000 lines").tag(10_000)
                    Text("50,000 lines").tag(50_000)
                    Text("100,000 lines").tag(100_000)
                }
                Text("Applies to new and restarted tabs.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Show the CLI's task title in the window title", isOn: $settings.showCLITitle)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SessionsPane: View {
    @ObservedObject var settings: AppSettings
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("Starting folder") {
                Picker("New tabs start in", selection: $settings.useLastFolder) {
                    Text("The last folder I used").tag(true)
                    Text("A fixed folder").tag(false)
                }
                .pickerStyle(.radioGroup)
                HStack {
                    Text((settings.defaultFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(settings.useLastFolder ? .tertiary : .primary)
                    Spacer()
                    Button("Choose…", action: chooseFolder)
                }
                .disabled(settings.useLastFolder)
            }
            Section("Claude CLI") {
                TextField("Extra arguments", text: $settings.extraArguments, prompt: Text("e.g. --model opus --permission-mode acceptEdits"))
                Text("Added to every `claude` command when a tab starts. Applies to new and restarted sessions.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Ask before closing a tab while Claude is running", isOn: $settings.confirmClose)
                Toggle("Close the tab when Claude exits normally", isOn: $settings.closeTabOnExit)
                Text("For example after you type quit or /exit. If Claude stops with an error, the tab stays open so you can read it.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Notify me when a session needs me", isOn: $settings.notifyWhenNeeded)
                Text("When Claude asks for permission or input, rings the bell, or ends in a tab you aren't looking at. Click the notification to open that tab.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Reopen tabs after quitting", isOn: $settings.reopenTabs)
                Text("Next time Agent CLI opens, each running tab comes back with its agent and folder, and picks up its conversation where it left off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Agent run options") {
                Toggle("Ask Claude to work out each agent's run options", isOn: $settings.useClaudeForRunOptions)
                Text("After you pick an agent, the app offers the ways its definition says it can run (for example one issue, all, or loop). To have them ready, the app sends every agent's definition to Claude (the small Haiku model, with no tools) in the background when it opens, and again only when an agent's files change. Turn this off to send nothing.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Re-read All Agents' Options") { AgentOptionsStore.shared.clearCache() }
                        .disabled(!settings.useClaudeForRunOptions)
                }
            }
            Section {
                HStack {
                    Spacer()
                    Button("Reset All Settings…") { confirmReset = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { settings.resetToDefaults() }
        }
    }

    private func chooseFolder() {
        FolderChooser.choose(startingAt: settings.defaultFolder) { settings.defaultFolder = $0 }
    }
}
