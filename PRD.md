TerminalWeave — Version 1.0 Product Requirements Document (PRD)

1. Product Overview

TerminalWeave is a macOS desktop workspace application built around a terminal wrapper for developers running multiple AI coding agents (claude-code, codex, etc.) across multiple projects and subscription accounts. It replaces scattered, high-overhead terminal windows with a single organized workspace that preserves custom shell aliases, groups sessions by project, and automatically restores your exact workspace layout and agent sessions after every macOS restart.

2. Goals & Success Criteria

⚬ Eliminate Window Sprawl: Consolidate 10+ scattered terminal windows into a single, structured workspace window with clear visual hierarchy.
⚬ Preserve Existing Alias Workflows: Work out of the box with existing user-defined shell aliases (e.g., claude-ABC, claude-XYZ, codex) without forcing account reconfiguration.
⚬ Zero-Friction Reboot Recovery: Automatically restore every project, working directory, custom alias binding, and session resume state upon macOS login/restart so you never have to rebuild sessions manually one by one.

3. Target User & Core Workflow

⚬ User: A developer working concurrently on multiple codebases using multiple CLI coding agents and separate subscription profiles.
⚬ Core Pain Point: Frequent mandatory macOS restarts wipe out open terminal windows, working directories, active agent contexts, and mental focus.

4. Functional Requirements (v1 Scope)

4.1 Workspace & Project Organization

⚬ Single-Window Hub: All projects and terminal sessions live inside one primary application window (with optional support for popping a session out if desired, defaulting to single-window focus).
⚬ Project Folders / Workspaces:
  ⚬ Users can create, rename, reorder, and archive Projects (e.g., ABC-Backend, XYZ-Frontend).
  ⚬ Each Project has a default root directory path and an optional color tag or icon for rapid visual scanning.
⚬ Nested Terminal Sessions:
  ⚬ Each Project can contain multiple named Sessions (e.g., Claude Agent, Codex Review, Local Server).
  ⚬ Users can quickly switch between any session across any project from a persistent left sidebar or via keyboard shortcuts (Cmd+1–9, Cmd+K quick switcher).

4.2 Custom Alias & Agent Profile Support

⚬ Native Shell Alias Compatibility: Every terminal session automatically inherits the user's standard interactive shell environment so existing aliases (claude-ABC, claude-XYZ, etc.) work identically to iTerm2.
⚬ Reusable Agent Profiles:
  ⚬ Users can save named Agent Profiles (e.g., Claude — ABC Company, Claude — XYZ Company, Codex CLI, Plain Shell).
  ⚬ Each profile defines:
    ⚬ Profile Name & Badge (for clear visual distinction in the sidebar).
    ⚬ Launch Command / Alias (e.g., claude-ABC).
    ⚬ Resume Command (e.g., claude-ABC --continue or codex resume --last).
    ⚬ Optional Environment Variables (e.g., custom config directory or API profile overrides).
⚬ One-Click Session Creation: Starting a new session inside a project lets the user pick a saved Agent Profile and automatically opens in that project's directory and runs the configured command.

4.3 Post-Restart Session Persistence & Auto-Restore

⚬ Continuous State Saving: TerminalWeave automatically saves the current workspace state—open projects, active sessions, custom session names, working directories, assigned Agent Profiles, and scrollback/notes—whenever changes occur.
⚬ Auto-Launch at Login: An optional toggle in Settings ("Open TerminalWeave automatically at login") ensures the app launches immediately after a macOS restart.
⚬ Reboot Recovery Modes (Configurable Globally or Per Session):
  ⚬ Auto-Resume Mode: Automatically recreates all open project tabs, navigates to each session's saved working directory, and executes the session's Resume Command (or Launch Command if no resume command is set).
  ⚬ Staged / Ready-to-Run Mode: Recreates all open project tabs in their saved directories and pre-fills the Resume Command at the prompt so the user only needs to press Enter to re-engage.
⚬ Manual Workspace Snapshots: Users can save named workspace presets (e.g., "Morning Sprint", "Client ABC Deep Work") and restore them anytime with one click.

4.4 Session Visibility & Cognitive Load Reduction

⚬ Live Session Status Badges: Each session in the sidebar displays a clear visual indicator:
  ⚬ Active / Generating (agent is actively outputting).
  ⚬ Waiting for Input / Approval (output has paused—highlights sessions needing user attention).
  ⚬ Idle / Exited (shell prompt ready or process finished).
⚬ Unread Activity Indicator: Highlights background sessions that finished a long task or asked for permission while you were working in another project.
⚬ Session Notes / Pinning: Users can attach a short one-line note or goal label to any session (e.g., "Refactoring auth middleware") so context is immediately obvious after a reboot.

5. Non-Functional Requirements (User Experience & Quality)

⚬ Native macOS Feel: Fast launch time, native keyboard navigation, system dark/light mode support, and low idle resource consumption.
⚬ Full Terminal Fidelity: Supports standard terminal features expected by CLI coding agents (truecolor rendering, interactive prompts, copy/paste, clickable file paths/URLs, search within scrollback, and custom fonts/themes).
⚬ Safe & Predictable Restarts: Never executes destructive commands automatically on restore; users maintain clear visibility and control over which commands auto-run after a reboot.
⚬ Local-First Privacy: All workspace configurations, alias profiles, and session states are stored locally on the user's Mac with zero cloud dependency or account sign-in required.

6. Out of Scope for v1 (Future v2+ Candidates)

⚬ Split-pane grids within a single tab (v1 focuses on clean sidebar-driven single-pane tabs per session to keep UI simple).
⚬ Automated Git worktree creation/cleanup per agent.
⚬ Built-in diff viewer or file tree browser.
⚬ Cross-device cloud sync of workspace configurations.
