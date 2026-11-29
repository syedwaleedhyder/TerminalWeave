# AGENTS.md

Guidance for AI coding agents (Claude Code, Codex, …) working in this repository.

TerminalWeave is a native macOS app (SwiftUI + AppKit, macOS 14+) that hosts long-running terminal and AI-agent sessions grouped by project, and brings every session back after a restart, down to the exact Claude/Codex conversation. Product spec: [PRD.md](PRD.md). How the pieces talk to each other: [docs/architecture.md](docs/architecture.md).

## Build, run, test

The Xcode project is generated from `project.yml` with XcodeGen and is not committed (`*.xcodeproj/` is gitignored).

```sh
xcodegen generate                      # after adding/removing/renaming source files
xcodebuild -project TerminalWeave.xcodeproj -scheme TerminalWeave \
  -configuration Debug -derivedDataPath build \
  -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation build
xcodebuild -project TerminalWeave.xcodeproj -scheme TerminalWeave \
  -derivedDataPath build -destination 'platform=macOS,arch=arm64' \
  -skipPackagePluginValidation test
```

- Always pass `-project TerminalWeave.xcodeproj`: stray Finder copies such as `TerminalWeave 2.xcodeproj` make a bare `xcodebuild` fail with "contains 2 projects".
- `-skipPackagePluginValidation` is required (SwiftTerm ships a build plugin).
- All tests must pass before committing. Tests never touch real user data: the app skips `bootIfNeeded()` under XCTest and `WorkspaceStore(persistence: nil)` keeps state in memory.

### Launching the app from an agent

- **Never launch the app from inside an agent's shell with your environment intact.** The app passes its own environment to every terminal it opens, so variables such as `CLAUDE_CODE_CHILD_SESSION`, `CLAUDE_CONFIG_DIR` and `CLAUDECODE` leak into the user's sessions: Claude then stops saving transcripts (breaking exact resume and `/rename` sync) and uses the wrong config dir. For the user's real app, ask them to open `build/Build/Products/Debug/TerminalWeave.app` from Finder/Dock.
- For screenshots or experiments, use a scratch data dir: `TERMINALWEAVE_DATA_DIR=/tmp/some-dir …/TerminalWeave.app/Contents/MacOS/TerminalWeave -ApplePersistenceIgnoreState YES`. Never put the user's real workspace, transcripts or scrollback in screenshots.
- Don't start real `claude` / `codex` processes to test the integration; fake the state files instead (see `TerminalWeaveTests/AgentTrackingTests.swift`).

Dev environment variables: `TERMINALWEAVE_DATA_DIR` (data folder instead of `~/Library/Application Support/TerminalWeave`), `TERMINALWEAVE_DEBUG=1` (logs status transitions to stderr).

## Layout

```
TerminalWeave/
  App/       TerminalWeaveApp (entry + AppDelegate), AppModel (coordinator), AppCommands (menus/shortcuts)
  Model/     Codable models, Persistence (JSON + scrollback), WorkspaceStore, RestorePlanner + CommandSafety,
             AgentTracking (conversation IDs, Claude transcripts / titles)
  Terminal/  TerminalSession (SwiftTerm view + status), ShellEnvironment, ShellIntegration (zsh hooks +
             claude/codex wrappers), ProcessInspector, ShellAliasImporter, TerminalTheme
  Views/     ContentView, SidebarView, SessionDetailView, Sheets, QuickSwitcher, SettingsView, Components
TerminalWeaveTests/  RestorePlanner, WorkspaceStore, AgentTracking, ShellAliasImporter tests
```

## Architecture rules of thumb

- **Two halves per session.** `Session` (Model, Codable, persisted) is what survives a restart; `TerminalSession` (Terminal, live) is the PTY + view + status. `AppModel.terminals[session.id]` links them. Never persist live objects.
- **All mutations go through `WorkspaceStore`** (`updateSession`, `updateProject`, …). Changing `store.state` schedules a debounced (400 ms) atomic save with a backup; don't write `workspace.json` yourself.
- **Decisions are pure functions.** `RestorePlanner.plan(...)`, `CommandSafety`, `AgentInvocation.parse`, `ClaudeTranscript.customTitle` take values and return values, so they are unit tested without a terminal. Keep new logic in that style and add tests next to the existing ones.
- **Shell hooks talk to the app only through files** under `<data>/state/` (`running/<session>`, `agents/<session>`). `AppModel.syncAgentState()` polls them every 2 s. Validate anything read from those files (`AgentInvocation.isConversationID`) because it can end up typed into a shell.
- **Never modify the user's dotfiles or agent configs.** The zsh integration loads the user's files unchanged via a `ZDOTDIR` wrapper; the scripts in `ShellIntegration.Scripts` are rewritten at every launch, so edit them in Swift, not on disk.
- **Restore must stay safe.** Anything destructive (`CommandSafety`) or ambiguous (unknown conversation ID) is typed but never executed on restore.
- **Keep old workspaces loading.** `Session`, `Project` and `AgentProfile` use synthesized `Codable`: new fields must be optional (or decoded with `decodeIfPresent`), otherwise an existing `workspace.json` fails to decode.
- `AppModel` and `WorkspaceStore` are `@MainActor @Observable`; SwiftTerm output arrives on an IO thread, so only touch `ActivityClock` (lock-protected) from there.

## Style

- Swift 5 language mode, 4-space indent, ~120-column lines, `///` doc comments on types and non-obvious members explaining *why*.
- Small focused types; prefer `enum` namespaces for stateless helpers.
- UI text is sentence case and plain English. Sidebar typography: project 13pt semibold, session 12pt, subtitles 11pt.

## Git and PRs

- Work on a branch, never commit to `main` directly; PRs are squash-merged.
- PR descriptions include before/after screenshots for UI changes, with the changes boxed in red. Upload images as GitHub attachments in the PR description; **never commit screenshots or host them on a branch**.
