# TerminalWeave architecture

This document shows how TerminalWeave's components talk to each other: who owns what, which way data flows, and what happens at launch, while sessions run, and at quit. File references are relative to the repository root.

## The big picture

```mermaid
flowchart TB
    subgraph App["App layer (main actor)"]
        TWApp["TerminalWeaveApp + AppDelegate<br/><small>App/TerminalWeaveApp.swift</small>"]
        AppModel["AppModel<br/><small>coordinator · App/AppModel.swift</small>"]
        Commands["AppCommands<br/><small>menus + shortcuts</small>"]
    end

    subgraph Views["Views (SwiftUI)"]
        Content["ContentView"]
        Sidebar["SidebarView"]
        Detail["SessionDetailView<br/>+ TerminalContainer"]
        Sheets["Sheets · QuickSwitcher · SettingsView"]
    end

    subgraph Model["Model (persisted, pure logic)"]
        Store["WorkspaceStore<br/><small>@Observable state + debounced save</small>"]
        Persist["Persistence<br/><small>workspace.json + scrollback/*.txt</small>"]
        Planner["RestorePlanner + CommandSafety"]
        Tracking["AgentTracking<br/><small>AgentInvocation · ClaudeTranscript · ClaudeTitleCache</small>"]
    end

    subgraph Terminal["Terminal (live processes)"]
        TS["TerminalSession × N<br/><small>SwiftTerm view + PTY + status</small>"]
        Env["ShellEnvironment"]
        Integ["ShellIntegration<br/><small>zsh hooks + claude/codex wrappers</small>"]
        Inspector["ProcessInspector"]
        Importer["ShellAliasImporter"]
    end

    subgraph Disk["On disk (outside the app process)"]
        Data[("~/Library/Application Support/TerminalWeave<br/>workspace.json · scrollback/ · state/ · shell-integration/")]
        Transcripts[("~/.claude*/projects/*/{id}.jsonl<br/>Claude transcripts")]
        Shells["zsh login shells<br/>+ claude / codex"]
    end

    TWApp -->|creates| AppModel
    TWApp -->|injects via .environment| Views
    Commands --> AppModel
    Views -->|reads state, calls actions| AppModel
    Views -->|direct edits| Store
    AppModel -->|owns| Store
    AppModel -->|owns terminals by session id| TS
    AppModel -->|plan start-up command| Planner
    AppModel -->|titles, conversation parsing| Tracking
    AppModel -->|install, observe| Integ
    Store --> Persist --> Data
    TS --> Env --> Integ
    TS -->|foreground job, cwd| Inspector
    TS -->|spawns PTY| Shells
    Shells -->|hooks write state files| Data
    Integ -->|reads state files| Data
    Tracking -->|reads /rename titles| Transcripts
    Shells -->|claude writes| Transcripts
    Sheets -->|import profiles| Importer -->|runs zsh -ic alias| Shells
```

### Responsibilities

| Component | Owns | Talks to |
| --- | --- | --- |
| `TerminalWeaveApp` / `AppDelegate` | App lifecycle, the main window, Settings scene, Login Item | Creates `AppModel`; calls `bootIfNeeded()` at launch and `prepareForTermination()` at quit |
| `AppModel` | The live `terminals: [UUID: TerminalSession]` map, UI state (sheets, selection, restore banner), timers | Everything: it is the only place that joins persisted sessions with live terminals |
| `WorkspaceStore` | `WorkspaceState` (projects, sessions, profiles, snapshots, settings) | `Persistence`; observed by every view |
| `Persistence` | Files under the data dir | Disk only |
| `RestorePlanner` | The decision "what to type into a fresh shell, and whether to press Return" | Pure function of profile, recovery mode and `ResumeContext` |
| `AgentTracking` | Parsing agent command lines, conversation IDs, Claude `/rename` titles | Pure functions + `ClaudeTitleCache` (file reads) |
| `TerminalSession` | One SwiftTerm `LocalProcessTerminalView`, its process, status, unread flag | `ShellEnvironment`, `ProcessInspector`; reports back to `AppModel` through callbacks |
| `ShellEnvironment` | The environment and argv[0] of each shell | `ShellIntegration` for the zsh additions |
| `ShellIntegration` | Generated zsh files, `claude`/`codex` wrappers, `state/` files | Written at launch, read on every sync |
| `ProcessInspector` | `libproc` / `tcgetpgrp` queries | The kernel |
| `ShellAliasImporter` | Turning `claude-*` / `codex-*` aliases into Agent Profiles | Runs the user's interactive zsh once, from Settings |

## Two halves of a session

A session exists twice: once as data that survives a restart and once as a running process.

```mermaid
classDiagram
    class Session {
        <<Codable, persisted>>
        id: UUID
        name, note, pinned
        workingDirectory
        profileID
        recovery: RecoveryOverride
        lastRunning: RunningCommand?
        conversation: AgentConversation?
        agentTitle: String?
    }
    class TerminalSession {
        <<@Observable, live>>
        id: UUID
        view: WeaveTerminalView
        status: SessionStatus
        unread: Bool
        foregroundName: String?
        onDirectoryChange()
        onAttention()
    }
    class AppModel {
        store: WorkspaceStore
        terminals: [UUID: TerminalSession]
    }
    class WorkspaceStore {
        state: WorkspaceState
    }
    class WorkspaceState {
        projects: [Project]
        profiles: [AgentProfile]
        snapshots: [WorkspaceSnapshot]
        settings: AppSettings
        selectedSessionID
    }
    class Project {
        sessions: [Session]
        archived, isExpanded
    }
    AppModel --> WorkspaceStore
    AppModel --> "0..*" TerminalSession : keyed by Session.id
    WorkspaceStore --> WorkspaceState
    WorkspaceState --> "0..*" Project
    Project --> "0..*" Session
    Session ..> AgentProfile : profileID
```

`TerminalSession` never writes to the store itself. It raises callbacks (`onDirectoryChange`, `onAttention`) that `AppModel` turns into `store.updateSession(...)` calls and Dock badge updates.

## Launch and restore

```mermaid
sequenceDiagram
    autonumber
    participant D as AppDelegate
    participant M as AppModel
    participant S as WorkspaceStore
    participant P as Persistence
    participant I as ShellIntegration
    participant R as RestorePlanner
    participant T as TerminalSession
    participant Z as zsh

    D->>M: AppModel(store: WorkspaceStore(persistence: .standard))
    S->>P: load() workspace.json (falls back to workspace.backup.json)
    D->>M: bootIfNeeded()
    M->>P: pruneScrollback(keeping: live session ids)
    M->>I: install() rewrites shell-integration/ scripts
    M->>I: observe() each session (pick up IDs reported after the last save)
    loop every saved session, in sidebar order
        M->>R: plan(.restore, profile, recoveryMode, ResumeContext)
        R-->>M: StartupAction(command, execute, safetyNote)
        M->>P: loadScrollback(session)
        M->>T: start(directory, profile, action, scrollback, integration)
        T->>T: replay old scrollback dimmed + "restored" marker
        T->>Z: spawn login shell (-zsh) with ShellEnvironment.build(...)
        T->>Z: after the prompt appears, type command (+ Return if execute)
    end
    M->>M: start 0.5 s tick timer and 120 s scrollback timer
    M-->>D: RestoreSummary banner ("3 auto-resumed, 1 staged…")
```

### How `RestorePlanner` decides

Priority order: the exact agent conversation, then whatever else was running, then the profile.

```mermaid
flowchart TD
    A[plan reason] -->|new / restart| L[type launch command, execute]
    A -->|restore / snapshot with Shell only| N[run nothing]
    A -->|resume, or restore / snapshot| B{was something running?}
    B -->|yes, an agent: claude-T3, codex …| C{conversation id known?<br/>on the command line, or reported<br/>by the hook during that run}
    C -->|yes| E["claude-T3 --resume {id}<br/>execute = Auto-Resume"]
    C -->|no| F["--continue / resume --last<br/>typed only, with a warning"]
    B -->|yes, the profile's own command| G[profile resume command]
    B -->|yes, anything else: npm run dev| H[typed only: press Return to rerun]
    B -->|no, shell was at prompt| J{profile launch is an agent<br/>with a known conversation?}
    J -->|yes| E
    J -->|no| G
    E & G --> K{CommandSafety:<br/>looks destructive?}
    K -->|yes| X[typed only, with a safety note]
    K -->|no| OK[as planned]
```

## Agent tracking: how the app learns what each shell is doing

The shells and the app never talk directly. The zsh hooks and agent wrappers write small files under `<data>/state/`, and `AppModel.syncAgentState()` reads them every 2 seconds (every 4th tick) and before quitting.

```mermaid
sequenceDiagram
    autonumber
    participant Z as zsh (TerminalWeave shell)
    participant W as bin/claude wrapper
    participant C as real claude
    participant H as claude-hook.sh
    participant F as state/ files
    participant M as AppModel.syncAgentState
    participant TC as ClaudeTitleCache
    participant J as transcript .jsonl

    Note over Z: ZDOTDIR wrapper loads the user's own .zshenv/.zprofile/.zshrc/.zlogin,<br/>then puts shell-integration/bin first on PATH
    Z->>F: preexec writes running/{session} = "claude-T3"
    Z->>W: claude-T3 (alias → CLAUDE_CONFIG_DIR=… claude)
    W->>C: exec real claude --settings {SessionStart hook}
    C->>H: SessionStart JSON (session_id, transcript_path)
    H->>F: agents/{session} = "claude <id>\n<transcript path>"
    C->>J: conversation; /rename appends {"type":"custom-title",…}
    loop every 2 s
        M->>F: ShellIntegration.observe(session)
        F-->>M: runningState, conversation, transcriptPath
        M->>TC: title(conversationID, hint: transcriptPath)
        TC->>J: re-read only if size/mtime changed<br/>(else search ~/.claude*/projects, at most once a minute)
        TC-->>M: newest custom title
        M->>M: Session.syncAgentTitle: rename only when the title changed
        M->>M: store.updateSession(lastRunning, conversation, name, agentTitle)
    end
    Z->>F: precmd clears running/{session} when the prompt returns
```

Codex works the same way through `bin/codex`, which adds a `notify` program (`codex-notify.sh`) in front of the user's own and records `codex <thread id>`.

## Live status and attention

`TerminalSession` derives a status for the sidebar dot without any agent cooperation:

```mermaid
stateDiagram-v2
    [*] --> Starting
    Starting --> Idle
    Starting --> Active
    Starting --> Waiting
    Idle --> Active: output in the last 1.25 s<br/>(not just an echo of typing)
    Waiting --> Active
    Active --> Waiting: output stopped and a<br/>foreground job is running
    Active --> Idle: output stopped, shell at prompt
    Waiting --> Idle: job finished
    Idle --> Exited
    Waiting --> Exited
    Active --> Exited
    Exited --> Starting: restart / resume
```

- SwiftTerm's IO thread stamps `ActivityClock` on every chunk of output; the 0.5 s tick on the main actor reads it.
- `ProcessInspector.foregroundJob` (via `tcgetpgrp` on the PTY) separates "waiting" from "idle", and gives the name shown as activity.
- A background session that was **Active for more than 2.5 s and then stops** sets `unread` and calls `onAttention`. `AppModel` updates the Dock badge and bounces the Dock icon if the app is in the background.
- The shell's working directory (from `ProcessInspector`, or OSC 7) flows back to `Session.workingDirectory` via `onDirectoryChange`.

## Persistence and quit

```mermaid
flowchart LR
    Edit["any store.state change"] --> Debounce["400 ms debounce"] --> Save["Persistence.save<br/>copy old file to backup, then atomic write"]
    Timer["every 120 s"] --> SB["save every terminal's scrollback<br/>scrollback/{session}.txt"]
    Quit["applicationShouldTerminate"] --> Q1["syncAgentState()"] --> Q2["saveAllScrollback()"] --> Q3["store.saveNow()"] --> Q4["terminate shells"]
```

Data folder layout (`TERMINALWEAVE_DATA_DIR` overrides it):

```
~/Library/Application Support/TerminalWeave/
  workspace.json            projects, sessions, profiles, snapshots, settings
  workspace.backup.json     previous good copy
  scrollback/<session>.txt  plain-text scrollback, replayed dimmed on restore
  state/running/<session>   command currently running (written by zsh preexec/precmd)
  state/agents/<session>    "claude <id>\n<transcript>" or "codex <id>" (written by hooks)
  shell-integration/        zsh/ wrappers, bin/claude, bin/codex, claude-hook.sh, codex-notify.sh
                            (rewritten at every launch)
```

Closing the window keeps the app and every agent running. Only quitting runs the save sequence above.

## Where to make common changes

| Change | Start in |
| --- | --- |
| What a session runs after a restart | `Model/RestorePlanner.swift` + `TerminalWeaveTests/RestorePlannerTests.swift` |
| A new agent CLI to track | `AgentKind`, `AgentInvocation` in `Model/AgentTracking.swift`, plus a wrapper in `ShellIntegration.Scripts` |
| Something new recorded from the shell | `ShellIntegration` (script + `observe`), then `AppModel.syncAgentState` |
| A new persisted field | `Model/Models.swift`. `Session`, `Project` and `AgentProfile` use synthesized `Codable`, so make new fields optional (or add `decodeIfPresent` decoding like `WorkspaceState`/`AppSettings`) so existing `workspace.json` files still load |
| Status / attention heuristics | `TerminalSession.tick` / `transition` |
| Sidebar or header UI | `Views/SidebarView.swift`, `Views/SessionDetailView.swift` |
