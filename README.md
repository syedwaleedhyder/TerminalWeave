# TerminalWeave

A native macOS hub for long-running terminal and AI-agent sessions, organised by project, that comes back the way you left it after a restart. See [PRD.md](PRD.md) for the full product spec.

## Requirements

- macOS 14+
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build & run

```sh
xcodegen generate
xcodebuild -project TerminalWeave.xcodeproj -scheme TerminalWeave \
  -derivedDataPath build -skipPackagePluginValidation build
open build/Build/Products/Debug/TerminalWeave.app
```

`-skipPackagePluginValidation` is needed because of SwiftTerm's build plugin. To open the project in Xcode instead, run `xcodegen generate`, open `TerminalWeave.xcodeproj` and trust the plugin when Xcode asks.

Run the tests:

```sh
xcodebuild -project TerminalWeave.xcodeproj -scheme TerminalWeave \
  -derivedDataPath build -skipPackagePluginValidation test
```

## Development environment variables

| Variable | Effect |
| --- | --- |
| `TERMINALWEAVE_DATA_DIR=/path` | Uses this folder instead of `~/Library/Application Support/TerminalWeave` |
| `TERMINALWEAVE_DEBUG=1` | Logs status transitions and attention events to stderr |

## Layout

```
TerminalWeave/
  App/        App entry, AppModel (live terminals + UI state), menu commands
  Model/      Codable workspace model, JSON persistence, WorkspaceStore, RestorePlanner + CommandSafety
  Terminal/   SwiftTerm-backed TerminalSession, status detection, login-shell environment, theme
  Views/      Sidebar, session detail, sheets, ⌘K quick switcher, settings
TerminalWeaveTests/   Restore planner, command-safety, store/persistence, shell environment tests
```

## How restore works

1. Every session starts as an **interactive login shell** in its saved working directory, so `.zprofile`, `.zshrc` and your aliases all load.
2. Saved scrollback is replayed dimmed, above a `restored from previous session` marker.
3. The session's recovery mode decides what happens next (each session can override the global default):
   - **Auto-Resume** runs the profile's resume command (or its launch command if there is no resume command).
   - **Staged** types the command but leaves it for you to press Return.
   - **Shell only** runs nothing.
4. **Exact agent conversations (zsh).** TerminalWeave shells load a small wrapper around your own zsh files (nothing in them is changed). It records the command running in each session, and small `claude`/`codex` wrappers report each session's conversation ID (a Claude `SessionStart` hook, and a Codex `notify` program chained in front of your own). On restore, a session that was running `claude-T3` comes back as `claude-T3 --resume <its own id>`, even in a Plain Shell session and with 10 sessions in the same folder. If the ID is unknown, the "most recent" fallback (`--continue` / `resume --last`) is only typed, never run, with a warning. Any other command that was running (e.g. `npm run dev`) is typed for you to confirm. State lives in `<data>/state/`; the scripts are rewritten at every launch in `<data>/shell-integration/`.
5. A command that looks destructive (for example `rm -rf`, `git reset --hard`, `sudo` or `--dangerously-skip-permissions`) is **never** run automatically on restore. It is staged with a warning instead.

All data stays on this Mac as JSON plus scrollback text files. There is no network access and no telemetry.
