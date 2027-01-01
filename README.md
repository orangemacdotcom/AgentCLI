<div align="center">

<img src="docs/images/icon.png" width="128" height="128" alt="Agent CLI app icon">

# Agent CLI

**A native macOS home for your Claude Code agents. One agent per tab, and sessions that keep running after you close the window.**

An app by [OrangeMac](https://orangemac.com). 🌴 Made in South Carolina.

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white)
![Xcode 26](https://img.shields.io/badge/Xcode-26-147EFB?logo=xcode&logoColor=white)
[![Latest release](https://img.shields.io/github/v/release/orangemacdotcom/AgentCLI?label=release&color=F26B1D)](https://github.com/orangemacdotcom/AgentCLI/releases/latest)
[![MIT License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**[⬇︎ Download Agent CLI for macOS](https://github.com/orangemacdotcom/AgentCLI/releases/latest/download/Agent-CLI.zip)**<br>
<sub>Universal (Apple silicon and Intel) · macOS 13 or later · Notarized by Apple · <a href="#release-notes">What's new</a> · <a href="https://orangemac.com/AgentCLI-Support.html">Help and support</a></sub>

</div>

---

## Overview

Agent CLI wraps the [Claude Code](https://docs.claude.com/en/docs/claude-code) command-line interface in a native macOS app.

- **Pick an agent for every tab.** Each new tab asks which agent to run and how to run it, then starts `claude --agent <name>` in a full terminal.
- **Sessions outlive the window.** Close the window and your sessions keep working in the background. Bring them back from the menu bar at any time.

> [!NOTE]
> Yes, this is a graphical app whose whole job is to run a command-line tool. We know. One of our friends specifically called us out about it. We feel shame. We still built it because the terminal is still right there in every tab; Agent CLI just saves you from remembering which agent takes which flags, and gives your long-running sessions somewhere to live besides a pile of Terminal windows. Think of this as chaotic good.

## Help and support

Agent CLI is an [OrangeMac](https://orangemac.com) product. For help, questions and feedback, visit the **[Agent CLI support page](https://orangemac.com/AgentCLI-Support.html)**, which has setup steps, answers to common questions and how to reach us. You can also email [support@orangemac.com](mailto:support@orangemac.com).

Found a bug in the code, or want to contribute? [Open an issue](https://github.com/orangemacdotcom/AgentCLI/issues) here on GitHub.

## Windows version

**Alpha.** An early test version for Windows 10 and 11 is available: [download Agent CLI for Windows 1.0.0-alpha.2](https://github.com/orangemacdotcom/AgentCLI/releases/tag/windows-v1.0.0-alpha.2). Choose `AgentCLI-Setup-1.0.0-alpha.2-x64.exe` for most PCs, or the `-arm64` file for Arm PCs such as Snapdragon laptops. It may have bugs; please report problems to [support@orangemac.com](mailto:support@orangemac.com).

The installer isn't signed yet, so Windows SmartScreen warns before it runs: click **More info**, then **Run anyway**. You need [Claude Code](https://claude.com/claude-code) installed and signed in first.

It's built with Electron, the xterm.js terminal and node-pty, in [`windows/`](windows/), and has the same tabs, agent picker, resume and notifications as the Mac app. See [windows/README.md](windows/README.md) to build it yourself.

## Rust version (preview)

[`app/`](app/) has an experimental version of Agent CLI written in Rust with [Tauri](https://tauri.app). One codebase builds it for macOS, Windows and Linux. It isn't released, and the Mac app stays in Swift.

Rust runs each tab's `claude` in a pseudo-terminal (portable-pty), reads the agents and their run options, keeps settings, and owns windows, menus and the menu bar icon. Each window's page draws its tabs with the xterm.js terminal. It has the Mac app's features (agent picker, run options, background sessions in the menu bar, notifications, tabs that come back, drag and drop) with the Windows app's Ctrl-based shortcuts on Windows and Linux.

Not done yet: notarized and signed release builds, automatic updates, opening the right tab from a clicked notification, and saving images dragged in without a file. To build it, see [Development › Rust app](#rust-app-tauri).

## Features

| Feature | Description |
| --- | --- |
| **Agent picker** | Lists the agents `claude --agent` can run: yours in `~/.claude/agents`, the project folder's `.claude/agents` (marked *project*), and those from installed plugins (marked with the plugin's name, run as `plugin:agent`). Your most-used agents come first, then the rest alphabetically. **Claude** starts a plain session with no agent. Type in the search field to filter by name, role or description; a ✓ marks agents whose run options are ready, and a spinner shows one still being read. |
| **Run options** | After you choose an agent, Agent CLI offers the ways that agent can start, such as *One issue*, *All*, *Loop* or *Demo*. They're read from the agent's own definition, so new agents need no app changes. **Custom instructions…** and **Just open** are always available. |
| **Terminal tabs** | **New Terminal Session** opens a bash shell in the chosen folder, with the same font and theme as Claude tabs. |
| **Notifications** | When Claude asks for permission or input, rings the bell, or a session ends in a tab you aren't looking at, macOS shows a notification. Click it to open that tab. The tab gets a ● and the menu bar icon shows how many sessions need you. |
| **Tabs come back** | Quit with sessions running, and they reopen next time with the same agents and folders, each resuming its conversation (`claude --resume`). |
| **Recent folders** | The arrow on **Choose Folder…** lists the last three folders you started sessions in. |
| **Drag and drop** | Drop files, folders or images onto a session to paste their paths, as Terminal.app does. Claude Code attaches dropped images to your message. Images with no file behind them, such as one dragged from a browser, are saved as PNG files first. |
| **Native tabs and windows** | Standard macOS window tabs. ⌘T opens a new tab and ⌘N a new window; both ask for an agent. |
| **Background sessions** | The close button hides the window and the Dock icon, and every `claude` process keeps running. |
| **Menu bar access** | **Open Current Session**, **New Agent Session** and **Exit Agent CLI**, plus how many sessions are running and how many need you. About and Check for Updates… are in the Agent CLI menu. |
| **Configurable terminal** | Fonts, themes, colors, opacity, cursor and terminal behavior, applied live to open tabs. |
| **Account at a glance** | The About panel shows the Claude account you're signed in with. |
| **Automatic updates** | Agent CLI checks for new versions with [Sparkle](https://sparkle-project.org) and asks before installing one. Updates are signed, and installing one asks first if Claude sessions are running. Use **Agent CLI › Check for Updates…** to check now. |

### How run options are found

When you pick an agent, Agent CLI asks Claude to read:

- the agent's definition file, and for an alias, the base file it points to
- your roster notes in `~/.claude/agents/README.txt`, if you have them

Claude then lists the distinct ways that agent can start. The lookup is read-only:

- It uses the Haiku model with **no tools and no MCP servers**.
- Each lookup takes a few seconds and costs a fraction of a cent.
- Results are cached until the definition files change.
- Agents with no cached result are read in the background, three at a time, as soon as the app opens and again whenever it comes forward. A new tab usually finds its options ready.
- To read an agent again, click ↻ on the options screen.

Agents whose description has the form `Alias for the qa agent (display name moriarty)` are shown by display name, for example *Moriarty (qa)*. Their base agent is hidden, so each agent appears once.

## Requirements

| Requirement | Details |
| --- | --- |
| **To run** | macOS 13 Ventura or later |
| **To build** | Xcode 26 or later; its `actool` compiles the Icon Composer app icon |
| **Claude Code** | The `claude` CLI, installed, signed in and on your `PATH` in zsh |

## Installation

### Download

1. Download **[Agent-CLI.zip](https://github.com/orangemacdotcom/AgentCLI/releases/latest/download/Agent-CLI.zip)** from the [latest release](https://github.com/orangemacdotcom/AgentCLI/releases/latest).
2. Unzip it and move **Agent CLI** to your Applications folder.
3. Open it. The app is signed with Developer ID and notarized by Apple, so it opens without a security warning.

You also need the [Claude Code](https://docs.claude.com/en/docs/claude-code) CLI, installed and signed in.

### Homebrew

Homebrew only loads casks from taps you've trusted, so trust the cask first, then install it:

```bash
brew trust --cask orangemacdotcom/tap/agent-cli
```

```bash
brew install --cask orangemacdotcom/tap/agent-cli
```

If you already have Agent CLI in your Applications folder (from the download, for example), Homebrew stops with "It seems there is already an App". Add `--adopt` to have Homebrew take over that copy instead:

```bash
brew install --cask --adopt orangemacdotcom/tap/agent-cli
```

Agent CLI updates itself, so `brew upgrade` leaves it alone unless you add `--greedy`.

### Build from source

```bash
git clone https://github.com/orangemacdotcom/AgentCLI.git
cd AgentCLI
./build.sh --install
```

This builds `build/Agent CLI.app` and copies it to `~/Applications`. Leave out `--install` to build only, and add `--universal` for an app that runs on both Apple silicon and Intel Macs.

> [!NOTE]
> `build.sh` signs the app with your *Developer ID Application* certificate if you have one, otherwise with your *Apple Development* certificate. To use a different one, set `SIGN_IDENTITY`. A stable signature lets macOS remember the permissions you grant. Using Developer ID gives local builds the same identity as published releases, so switching between them keeps those permissions. Without a certificate, the app is signed ad hoc, and macOS asks for permissions again after every rebuild.

## Usage

1. Launch **Agent CLI**, choose a working folder, and click an agent. An agent with no run options starts right away.
2. Click a run option, or **Just open**, to start. For **Custom instructions…** and options that need text, type it and click **Run**.
3. To share a file or screenshot with Claude, drag it onto the session.
4. Press ⌘T for more agents in more tabs, or ⌘N for a separate window.
5. Close the window when you're done looking. Your sessions keep running in the background.
6. To return, click the Agent CLI icon in the menu bar and choose **Open Current Session**.

### Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd> <kbd>N</kbd> | New window (asks for an agent) |
| <kbd>⌘</kbd> <kbd>T</kbd> | New tab (asks for an agent) |
| <kbd>⌘</kbd> <kbd>W</kbd> | Close tab and end its session (asks first if Claude is running). Closing a window's last tab closes the window. |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>W</kbd> | Close window; sessions keep running |
| <kbd>⌘</kbd> <kbd>R</kbd> | Restart the session in this tab |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>[</kbd> / <kbd>]</kbd> | Previous / next tab |
| <kbd>⌘</kbd> <kbd>,</kbd> | Settings |
| <kbd>⌘</kbd> <kbd>Q</kbd> | Quit (asks first if sessions are running) |

In the agent picker, click an agent, or type to search and use the arrow keys and <kbd>Return</kbd>. <kbd>Esc</kbd> clears the search, then cancels.

## Settings

<details>
<summary><strong>Appearance</strong></summary>

- Font and size. The default is **Courier Prime Code**, bundled with the app. Any installed monospaced font works.
- Theme presets: Claude Dark, Claude Light, Solarized Dark, Solarized Light, Midnight, Terminal Basic
- Text, background, cursor and selection colors
- Background opacity (below 100%, the window is translucent)
- Cursor shape (block, underline, bar) and blinking

</details>

<details>
<summary><strong>Terminal</strong></summary>

- Use Option as the Meta key
- Allow mouse reporting (hold Option to select text anyway)
- Scrollback length (applies to new and restarted tabs)
- Show the CLI's task title in the window title

</details>

<details>
<summary><strong>Sessions</strong></summary>

- Start new tabs in the last folder used, or in a fixed folder
- Extra arguments for every `claude` command, for example `--model opus`. Quotes group words and `~` means your home folder. Shell operators such as `;` or `|` are passed as plain text and never run.
- Ask before closing a tab while Claude is running
- Close the tab when Claude exits normally (on by default). If Claude stops with an error, the tab stays open and shows the exit code.
- Notify me when a session needs me (on by default). Unless you've picked a notification channel in Claude Code yourself, each session is started with `--settings '{"preferredNotifChannel":"iterm2"}'` so Claude's alerts reach Agent CLI.
- Reopen tabs after quitting (on by default). Each session is started with `--session-id`, so it can be resumed later. If your extra arguments already choose a session (`--resume`, `--continue`, `--session-id`), Agent CLI leaves that alone.
- Use Claude to find each agent's run options (on by default), and re-read every agent's options
- Reset all settings

</details>

## Permissions and privacy

Agent CLI asks for nothing when it launches. macOS asks for permission to show notifications the first time a session needs you, and asks for folders only when a session actually uses a protected location. Examples are Desktop, Documents, Downloads, cloud storage, external drives, Photos or Music. The prompt explains that a Claude session you started wants the access.

macOS shows these prompts for Agent CLI itself, because the Claude CLI, and everything it runs, counts as part of the app. To review what you've allowed, open **System Settings › Privacy & Security › Files & Folders**.

**What's sent to Anthropic.** Your sessions talk to Anthropic exactly as `claude` does in Terminal. Agent CLI adds one thing: to work out run options, it sends each agent's definition file (and `~/.claude/agents/README.txt`, if you have one) to Claude. This happens in the background when the app opens, for every agent without a saved result, and again only when an agent's files change. Turn off **Settings › Agent run options** to send nothing extra.

Files you drag onto a session stay where they are; Agent CLI pastes only their paths. Images dropped without a file, and files promised by another app such as Mail or Photos, are saved to a temporary `AgentCLI-Drops` folder that macOS clears over time. Nothing is uploaded until you send the message to Claude.

> [!TIP]
> **Is your home folder a git repository?** Claude Code runs `git status` when it starts. In a repository at `~`, that touches every folder in your home directory, so macOS may ask for several folders at once. Start sessions in a project folder, or turn off untracked-file listing for that one repository:
>
> ```bash
> git -C ~ config status.showUntrackedFiles no
> ```

## How it works

Each tab runs:

```
/bin/zsh -l -i -c "exec claude [--agent <name>] [extra arguments] ['<first message>']"
```

- **Folder:** the session starts in the folder you chose.
- **Environment:** an interactive login shell gives the session the same `PATH` and environment as Terminal.
- **Isolation:** variables from a parent Claude Code session (`CLAUDECODE`, `CLAUDE_CODE_*`) are removed, so they don't leak into the child CLI.
- **Terminal:** [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), added with Swift Package Manager.
- **Font:** the bundled font is registered for this app only. Nothing is installed system-wide.

## Development

### Xcode

Open `AgentCLI.xcodeproj` and run the **Agent CLI** scheme (<kbd>⌘</kbd> <kbd>R</kbd>). It builds the same app bundle as `build.sh`.

1. **Trust the plug-in.** On first open, Xcode fetches SwiftTerm and asks you to trust *SwiftTermBuildInfoPlugin*. Click **Trust & Enable**.
2. **Set up signing.** Shared settings are in `Config/Base.xcconfig`. Put your own team in `Config/Local.xcconfig`, which git ignores:

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   CODE_SIGN_IDENTITY = Apple Development
   ```

   Without this file, Xcode signs the app to run locally only.
3. **Add new files to the target.** When you add a source file, add it to the Xcode target. `Package.swift` picks it up on its own.

To build from the command line, add a flag that skips the plug-in trust prompt:

```bash
xcodebuild -project AgentCLI.xcodeproj -scheme "Agent CLI" -skipPackagePluginValidation build
```

### Rust app (Tauri)

You need [Rust](https://rustup.rs), Node.js (only to fetch xterm.js) and the Tauri CLI. On Linux, also Tauri's [system packages](https://tauri.app/start/prerequisites/).

```bash
cargo install tauri-cli --version "^2" --locked
cd app
npm install
cargo tauri dev
```

`cargo tauri build` makes the app and installers in `app/src-tauri/target/release/bundle`. `npm test` runs the Rust tests. The app keeps its settings in `agent-cli.json` in its data folder (`~/Library/Application Support/com.orangemac.agentcli` on a Mac).

```
app/
  ui/                          The page: tabs, agent picker, settings and help (xterm.js)
  scripts/vendor.mjs           Copies xterm.js into ui/vendor
  src-tauri/
    tauri.conf.json            App name, version, bundle and security settings
    capabilities/default.json  What the page may call
    src/lib.rs                 Windows, menus, menu bar icon, notifications, commands the page calls
    src/pty.rs                 One pseudo-terminal per tab; spots Claude's "needs you" alerts
    src/command.rs             Finds claude and builds its command line (macOS, Windows, Linux)
    src/agents.rs              Finds your, project and plugin agents
    src/options.rs             Run options: asks Claude once per agent, caches the answer
    src/store.rs               Settings and saved tabs
```

### Swift Package Manager

```bash
swift build
swift run
```

`swift run` starts a bare executable rather than an app bundle, so it has no menu bar icon or bundled font. To see the real app, use Xcode or `build.sh`.

### Publishing a release

`release.sh` builds a universal app, signs it with your Developer ID certificate, has Apple notarize it, and publishes it as a GitHub release named after the version in `Resources/Info.plist`.

One-time setup:

1. **Developer ID certificate.** In Xcode, open **Settings › Accounts**, choose your team, click **Manage Certificates…**, then **+** › **Developer ID Application**. This requires a paid Apple Developer Program membership, as the team's Account Holder or Admin.
2. **Notarization credentials.** Save them in your keychain. The command asks for an [app-specific password](https://account.apple.com):

   ```bash
   xcrun notarytool store-credentials AgentCLI --apple-id <your Apple ID> --team-id <team ID>
   ```
3. **Update-signing key.** Installed copies only accept updates signed with this key. Its public half is `SUPublicEDKey` in `Resources/Info.plist`; the private half is in your login keychain. To make a key on a new Mac, run `.build/artifacts/sparkle/Sparkle/bin/generate_keys` after a build. To move or back up the existing key, export and import it:

   ```bash
   .build/artifacts/sparkle/Sparkle/bin/generate_keys -x agentcli-update-key.txt
   ```

   ```bash
   .build/artifacts/sparkle/Sparkle/bin/generate_keys -f agentcli-update-key.txt
   ```

   > [!WARNING]
   > Keep a backup of this key somewhere safe, and never commit it. If it's lost, installed copies can't update automatically and need one manual download of a release signed with a new key.

Then, for each release:

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`. Automatic updates compare `CFBundleVersion`, so it must go up every release.
2. Add a `### <version>` section to the release notes in this README. The update window shows it.
3. Run the script:

   ```bash
   ./release.sh
   ```

After publishing the GitHub release, the script signs the zip for Sparkle, adds it to `appcast.xml`, signs the feed itself and pushes it. Installed copies only accept a signed feed (`SURequireSignedFeed`), so edit `appcast.xml` only through the script. Installed copies read the feed from `https://raw.githubusercontent.com/orangemacdotcom/AgentCLI/main/appcast.xml`.

To notarize without publishing, use `./release.sh --no-publish`.

### Project layout

```
AgentCLI.xcodeproj             Xcode project and shared scheme
Package.swift                  Swift package manifest (SwiftTerm and Sparkle)
build.sh                       Builds, signs and optionally installs the app
release.sh                     Notarizes a universal build and publishes a GitHub release
appcast.xml                    Update feed read by Sparkle (written by release.sh)
LICENSE                        MIT License
.github/workflows/build.yml    Builds the app on every push and pull request
scripts/update_appcast.py      Adds a release to appcast.xml
Config/
  Base.xcconfig                Shared Xcode build settings
  Local.xcconfig               Your signing team (not in git)
Resources/
  Info.plist                   Bundle metadata and privacy descriptions
  AppIcon.icon                 App icon (Icon Composer, compiled by actool)
  MenuIcon.svg                 Menu bar icon source
  MenuIcon.png, @2x            Menu bar template icon, rendered from MenuIcon.svg
  Fonts/                       Courier Prime Code and its license
Sources/AgentCLI/
  main.swift                   Entry point
  AppDelegate.swift            Menus, menu bar item, tabs, Dock visibility, quit
  TabWindowController.swift    One tab: agent picker, then a terminal session
  AgentPickerView.swift        Agent picker with search, and run-option picker (SwiftUI)
  AgentCatalog.swift           Finds your, project and plugin agents; usage ordering; recent folders
  AgentOptions.swift           Finds, prefetches and caches each agent's run options
  Settings.swift               Settings model, stored in UserDefaults
  SettingsView.swift           Settings window (SwiftUI)
  About.swift                  About panel with the signed-in Claude account
  BundledFonts.swift           Registers the bundled font
  Migration.swift              Carries settings over from the app's former name
  ProcessSupport.swift         Safe argument splitting; helper processes with timeouts
  DroppableTerminalView.swift  Drag-and-drop of files and images into a session
  FolderChooser.swift          Folder picker shown as a sheet
  SessionNotifier.swift        Notifications when a session needs you
  Updater.swift                Automatic updates (Sparkle)
docs/images/                   Images used in this README
```

## Troubleshooting

Quick fixes for common problems. For anything else, see the [support page](https://orangemac.com/AgentCLI-Support.html).

| Problem | Solution |
| --- | --- |
| `command not found: claude` in a tab | Make sure `claude` is on your `PATH` in an interactive zsh: `zsh -l -i -c 'which claude'` |
| An agent is missing from the picker | The agent's `.md` file must be in `~/.claude/agents`, the project folder's `.claude/agents` or an installed plugin, and have YAML front matter with a `name:` field. |
| An agent's run options are wrong or incomplete | Click ↻ on the options screen, or use **Custom instructions…**. Clearer start instructions in the agent's file, or in `~/.claude/agents/README.txt`, give better options. |
| About says "Not signed in" | Run `claude auth login` in a tab. |
| Dropping a file does nothing | Drop it on the terminal area of a running session, not on the agent picker or a tab that has ended. If macOS asks for access to the file's folder, allow it. |
| The window is gone but the app is running | Click the Agent CLI icon in the menu bar and choose **Open Current Session**. |

## Release notes

### 1.0.2

- **Open agents in one click.** Click an agent to see its options, or to start it straight away when there is nothing to choose. Click an option to start it, unless it needs input.
- **Terminal tabs.** **New Terminal Session** on the agent picker opens a bash shell in your chosen folder, with your theme and a margin around the text.
- **Rust version (preview).** An experimental version in Rust with Tauri, in `app/`, for macOS, Windows and Linux. The Mac app stays in Swift. See [Rust version](#rust-version-preview).

### Windows 1.0.0-alpha.2

The second test version of Agent CLI for Windows ([download](https://github.com/orangemacdotcom/AgentCLI/releases/tag/windows-v1.0.0-alpha.2)).

- **Closing the last tab closes the window.** Ctrl+Shift+W on the last tab used to open a new tab instead.

### 1.0.1

- **⌘W closes only the current tab.** It used to hide every window. Closing a window's last tab closes that window. ⌘⇧W and the close button still hide Agent CLI and keep your sessions running.

### Windows 1.0.0-alpha.1

The first test version of Agent CLI for Windows ([download](https://github.com/orangemacdotcom/AgentCLI/releases/tag/windows-v1.0.0-alpha.1)). It's an alpha, so expect bugs. It has:

- **Tabs and the agent picker.** One `claude` session per tab. The picker lists the same agents as on the Mac, with search, a folder chooser, recent folders and an optional first message.
- **Resume.** Press Enter in a tab whose session ended to resume it. Sessions that were open when you quit reopen next time, each picking up its conversation where it left off.
- **Notifications.** When a session needs you, Windows shows a notification, the tab gets a dot and the taskbar button flashes.
- **Windows Terminal-style editing.** Ctrl+C copies selected text and otherwise interrupts, Ctrl+V pastes, and right-click opens a menu. Drop files on a session to type their paths.
- **Settings and help.** The Mac app's six themes (Midnight by default), font, cursor, scrollback, extra `claude` arguments, and help inside the app (F1).
- **Finds `claude` on its own,** whether Claude Code was installed with its installer or with npm.
- **Windows 10 and 11,** on x64 and Arm PCs.

Not done yet: a signed installer, automatic updates and the run-options list. Not yet tested on many Windows PCs.

### 1.0

- **Agent picker.** Lists your agents from `~/.claude/agents`, the project folder's `.claude/agents` and installed plugins, each shown once. Type to search by name, role or description; the arrow keys and Return work while you type.
- **Run options.** Claude reads each agent's definition and offers the ways it can start, such as one issue, all, a loop or a demo. Options are worked out in the background when the app opens, so they're usually ready before you pick. A ✓ marks agents whose options are ready.
- **Native tabs and windows.** ⌘T opens a tab and ⌘N a new window. Closing the window keeps sessions running in the background.
- **Notifications.** When Claude needs you in a tab you aren't looking at, macOS tells you. Click the notification to go straight to that tab. The menu bar icon shows how many sessions are waiting.
- **Tabs come back.** Quit with sessions running and they reopen next time, each picking up its conversation where it left off.
- **Recent folders.** The arrow on **Choose Folder…** lists the last three folders you started sessions in.
- **Drag and drop.** Drop files, folders or images onto a session to paste their paths. Images from a browser, screenshots, Mail attachments and Photos are saved as files first.
- **Configurable terminal.** Fonts, colors and theme presets (Midnight by default), cursor, scrollback and more, applied to open tabs as you change them.
- **Automatic updates.** Agent CLI checks for new versions and asks before installing them. Choose **Check for Updates…** in the Agent CLI menu to check now.
- **Homebrew.** Install with `brew install --cask orangemacdotcom/tap/agent-cli`, after `brew trust --cask orangemacdotcom/tap/agent-cli`.
- **Open source.** Available under the MIT License. Universal, signed with Developer ID and notarized by Apple.

All releases are on the [Releases page](https://github.com/orangemacdotcom/AgentCLI/releases).

## License

Agent CLI is released under the [MIT License](LICENSE). © 2026 OrangeMac LLC.

## Acknowledgements and licenses

**[Sparkle](https://sparkle-project.org)** by the Sparkle Project contributors, MIT License.
Embedded as `Contents/Frameworks/Sparkle.framework`; its license ships at `Contents/Resources/Licenses/Sparkle-LICENSE.txt`.

**[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)** by Miguel de Icaza and contributors, © 2019–2026, MIT License.
Swift Package Manager downloads it at build time. Because it's compiled into the app, its license ships at `Contents/Resources/Licenses/SwiftTerm-LICENSE.txt`.

**Courier Prime Code** by Alan Dague-Greene, © 2015 Quote-Unquote Apps (<http://quoteunquoteapps.com>), with Reserved Font Name Courier Prime Code.
Bundled unmodified under the [SIL Open Font License 1.1](https://openfontlicense.org). The license text is in [`Resources/Fonts/OFL.txt`](Resources/Fonts/OFL.txt) and ships inside the app. The About panel shows the same notice.

Claude and Claude Code are products of Anthropic. Agent CLI is an independent project, not affiliated with or endorsed by Anthropic.
