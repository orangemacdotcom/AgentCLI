# Agent CLI for Windows

An app by [OrangeMac](https://orangemac.com). Help and support: [orangemac.com/AgentCLI-Support.html](https://orangemac.com/AgentCLI-Support.html).

> **Alpha.** [Download 1.0.0-alpha.1](https://github.com/orangemacdotcom/AgentCLI/releases/tag/windows-v1.0.0-alpha.1), an early test version: `-x64.exe` for most PCs, `-arm64.exe` for Arm PCs. The installer isn't signed, so SmartScreen warns first (**More info** → **Run anyway**). Report problems to support@orangemac.com.

Agent CLI runs [Claude Code](https://claude.com/claude-code) agents in tabs. Pick an agent and a folder, and each tab runs `claude` with that agent, in a built-in terminal. It's the Windows version of the Mac app, built with Electron, [xterm.js](https://xtermjs.org) and [node-pty](https://github.com/microsoft/node-pty). It also runs on macOS, which is handy for development.

## What it does

- **Tabs.** Each tab is one `claude` session. New tab: Ctrl+Shift+T. Close: Ctrl+Shift+W (closing the last tab closes the window). Switch: Ctrl+Tab.
- **Agent picker.** Lists your agents (`%USERPROFILE%\.claude\agents`), your organization's plugin agents, plugins you turned on, and the chosen folder's project agents, with the same rules as the Mac app: aliases such as "Moriarty (qa)", one entry per agent, most-used first.
- **First message.** Optional; sent as soon as the agent starts.
- **Resume.** Each session gets a known id. When a session ends, Enter in its tab resumes it. When you quit, open sessions reopen next time, picking up where they left off.
- **Notifications.** Claude Code's "needs your input" alerts become Windows notifications, a dot on the tab, and a flashing taskbar button.
- **Copy and paste** like Windows Terminal: Ctrl+C copies selected text (and interrupts otherwise), Ctrl+V pastes, right-click for a menu. Drop files on a session to type their paths.
- **Settings:** the Mac app's six themes (Midnight by default), font and size, cursor, scrollback, extra `claude` arguments, notifications.
- **Help** inside the app (F1).

## Requirements

- Windows 10 or 11, x64 or Arm64.
- Claude Code, signed in. Agent CLI finds `claude` on your PATH, in `%USERPROFILE%\.local\bin` (Claude Code's installer) or in `%APPDATA%\npm` (npm).

## Build

```bash
cd windows
npm install
npm test
npm start            # run from source
npm run dist:win     # dist/AgentCLI-Setup-<version>-x64.exe and -arm64.exe
```

The Windows installers build on macOS too: node-pty ships prebuilt Windows binaries, so nothing is compiled. GitHub Actions ([`.github/workflows/windows.yml`](../.github/workflows/windows.yml)) builds them on Windows and runs the tests there, including one that passes awkward arguments (quotes, `&`, `|`, `%`, `!`) through `cmd.exe` to an npm-style `claude.cmd`.

## How sessions start

| | |
|---|---|
| Windows, `claude.exe` | Started directly, with an argument list. |
| Windows, `claude.cmd` (npm) | Started through `cmd.exe /d /s /c`, every argument quoted and its metacharacters escaped, as cross-spawn does. |
| macOS, Linux | `zsh -l -i -c 'exec claude …'` (Linux: your `$SHELL`), so PATH matches your terminal. |

Extra arguments from Settings are split into words and each word is quoted, so they can't run other commands. A parent Claude Code session's `CLAUDECODE` and `CLAUDE_CODE_*` variables are removed. The notification setting is passed as a settings file (`--settings <file>`), not JSON text, so it needs no quotes on any platform.

## Not done yet

- **Code signing.** The installers aren't signed, so Windows SmartScreen warns before installing ("More info" → "Run anyway"). Signing needs a Windows code-signing certificate.
- **Automatic updates.** Not set up. electron-updater with GitHub releases would be the natural fit.
- **Run options** (the Mac app's per-agent options list) isn't ported.

## Licenses

Agent CLI for Windows is MIT licensed, like the Mac app ([LICENSE](../LICENSE)). 
Courier Prime Code © 2015 Quote-Unquote Apps, SIL Open Font License 1.1 (`src/renderer/fonts/OFL.txt`). xterm.js, node-pty and Electron: MIT License.
