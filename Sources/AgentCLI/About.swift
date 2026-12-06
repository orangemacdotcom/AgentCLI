import AppKit
import SwiftUI

/// Who is signed in to the Claude CLI, from `claude auth status --json`.
struct ClaudeAccount {
    var loggedIn = false
    var email: String?
    var name: String?
    var organization: String?
    var plan: String?
    var authMethod: String?

    static func fetch() -> ClaudeAccount {
        var account = ClaudeAccount()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-i", "-c", "claude auth status --json"]
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") { env.removeValue(forKey: key) }
        p.environment = env
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        // Don't let a stuck CLI hang the About box.
        guard let output = try? ProcessRunner.run(p, timeout: 8), !output.timedOut else { return account }
        let data = output.data

        // Output may have shell noise before the JSON.
        guard let text = String(data: data, encoding: .utf8),
              let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let json = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
        else { return account }

        account.loggedIn = json["loggedIn"] as? Bool ?? false
        account.email = json["email"] as? String
        account.organization = json["orgName"] as? String
        account.plan = (json["subscriptionType"] as? String) ?? (json["planTier"] as? String)
        account.authMethod = json["authMethod"] as? String
        account.name = displayNameFromConfig()
        return account
    }

    /// The CLI's JSON has no display name; the CLI's own config does.
    private static func displayNameFromConfig() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["oauthAccount"] as? [String: Any] else { return nil }
        let name = (oauth["fullName"] as? String) ?? (oauth["displayName"] as? String)
        return (name?.isEmpty ?? true) ? nil : name
    }
}

/// About window that sizes itself to its content (the standard About panel puts
/// credits in a fixed-height scrolling box).
enum AboutPanel {
    private static var window: NSWindow?

    static func show() {
        DispatchQueue.global(qos: .userInitiated).async {
            let account = ClaudeAccount.fetch()
            DispatchQueue.main.async { present(AboutView(account: account)) }
        }
    }

    private static func present(_ view: AboutView) {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let w = window ?? {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = ""
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.tabbingMode = .disallowed
            w.center()
            window = w
            return w
        }()
        w.contentView = hosting
        w.setContentSize(size)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

private struct AboutView: View {
    let account: ClaudeAccount

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            VStack(spacing: 2) {
                Text("Agent CLI").font(.title2.weight(.semibold))
                Text(version).font(.callout).foregroundStyle(.secondary)
            }

            VStack(spacing: 3) {
                if account.loggedIn {
                    Text("Signed in to Claude as").font(.caption).foregroundStyle(.secondary)
                    Text(account.name ?? account.email ?? "Unknown user").font(.body.weight(.semibold))
                    if account.name != nil, let email = account.email { Text(email).font(.callout) }
                    let orgPlan = [account.organization, account.plan.map { $0.capitalized }].compactMap { $0 }
                    if !orgPlan.isEmpty { Text(orgPlan.joined(separator: " · ")).font(.callout) }
                } else {
                    Text("Not signed in to Claude").font(.body.weight(.semibold))
                    Text("Run claude auth login in a tab to sign in.").font(.callout)
                }
            }
            .textSelection(.enabled)

            Divider()

            VStack(spacing: 6) {
                VStack(spacing: 8) {
                    Text(BundledFonts.fontNotice)
                    Text(BundledFonts.terminalNotice)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Button("Show License Files") {
                    if let dir = Bundle.main.resourceURL?.appendingPathComponent("Licenses") {
                        NSWorkspace.shared.open(dir)
                    }
                }
                .controlSize(.small)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }
}
