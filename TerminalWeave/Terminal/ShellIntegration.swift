import Foundation

/// zsh integration that lets TerminalWeave know what each session is doing:
///
/// * A `ZDOTDIR` wrapper loads the user's own .zshenv/.zprofile/.zshrc/.zlogin unchanged, then adds
///   `preexec`/`precmd` hooks that record the command currently running in `state/running/<session>`.
/// * Small `claude` / `codex` wrappers (first on PATH, TerminalWeave shells only) exec the real CLI with a
///   Claude `SessionStart` hook / Codex `notify` program attached. Those report the conversation ID to
///   `state/agents/<session>`, so 10 sessions in one folder each resume *their own* conversation.
///   Aliases like `claude-T3='CLAUDE_CONFIG_DIR=… claude'` go through the wrapper too.
///
/// Nothing in the user's own dotfiles or agent configs is modified.
struct ShellIntegration: Sendable {
    let root: URL
    let stateDirectory: URL

    init(dataDirectory: URL) {
        root = dataDirectory.appendingPathComponent("shell-integration", isDirectory: true)
        stateDirectory = dataDirectory.appendingPathComponent("state", isDirectory: true)
    }

    var zshDirectory: URL { root.appendingPathComponent("zsh", isDirectory: true) }
    var binDirectory: URL { root.appendingPathComponent("bin", isDirectory: true) }
    var runningDirectory: URL { stateDirectory.appendingPathComponent("running", isDirectory: true) }
    var agentsDirectory: URL { stateDirectory.appendingPathComponent("agents", isDirectory: true) }

    static func supports(shell: String) -> Bool {
        (shell as NSString).lastPathComponent == "zsh"
    }

    // MARK: Install

    /// (Re)writes the integration scripts. Called at every launch so upgrades take effect.
    func install() throws {
        let fm = FileManager.default
        for dir in [zshDirectory, binDirectory, runningDirectory, agentsDirectory] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let files: [(URL, String, Bool)] = [
            (zshDirectory.appendingPathComponent(".zshenv"), Scripts.zshenv, false),
            (zshDirectory.appendingPathComponent(".zprofile"), Scripts.wrapper(".zprofile"), false),
            (zshDirectory.appendingPathComponent(".zshrc"), Scripts.zshrc, false),
            (zshDirectory.appendingPathComponent(".zlogin"), Scripts.zlogin, false),
            (binDirectory.appendingPathComponent("claude"), Scripts.claudeShim, true),
            (binDirectory.appendingPathComponent("codex"), Scripts.codexShim, true),
            (root.appendingPathComponent("claude-hook.sh"), Scripts.claudeHook, true),
            (root.appendingPathComponent("codex-notify.sh"), Scripts.codexNotify, true),
        ]
        for (url, contents, executable) in files {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        }
    }

    /// Environment additions for a session's shell.
    func environment(sessionID: UUID, base: [String: String]) -> [String: String] {
        let userZdotdir = base["ZDOTDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return [
            "ZDOTDIR": zshDirectory.path,
            "TERMINALWEAVE_USER_ZDOTDIR": userZdotdir,
            "TERMINALWEAVE_INTEGRATION_DIR": root.path,
            "TERMINALWEAVE_STATE_DIR": stateDirectory.path,
            "TERMINALWEAVE_BIN": binDirectory.path,
        ]
    }

    // MARK: State

    struct Observation: Equatable {
        /// What the running-command file says. nil = no file (nothing recorded since the shell started, so
        /// keep what was saved); `.init(command: nil)` = the shell is at its prompt.
        var runningState: RunningState?
        var conversation: AgentConversation?
        /// Claude's transcript file for `conversation`, as reported by the hook (nil for Codex/older recordings).
        var transcriptPath: String?
    }

    struct RunningState: Equatable {
        var command: RunningCommand?
    }

    /// Reads what the shell hooks last recorded for a session.
    func observe(sessionID: UUID) -> Observation {
        var result = Observation()
        let runningURL = runningDirectory.appendingPathComponent(sessionID.uuidString)
        if let text = try? String(contentsOf: runningURL, encoding: .utf8) {
            let command = text.trimmed
            result.runningState = RunningState(command: command.isEmpty ? nil
                : RunningCommand(command: command, startedAt: Self.modificationDate(runningURL)))
        }
        let agentURL = agentsDirectory.appendingPathComponent(sessionID.uuidString)
        if let text = try? String(contentsOf: agentURL, encoding: .utf8) {
            // Line 1: "<kind> <id>". Line 2 (Claude only): the transcript path.
            let lines = text.split(separator: "\n").map { String($0).trimmed }.filter { !$0.isEmpty }
            let parts = (lines.first ?? "").split(separator: " ").map(String.init)
            if parts.count == 2, let kind = AgentKind(rawValue: parts[0]), AgentInvocation.isConversationID(parts[1]) {
                result.conversation = AgentConversation(kind: kind, id: parts[1], updatedAt: Self.modificationDate(agentURL))
                if lines.count > 1, lines[1].hasPrefix("/"), lines[1].hasSuffix("/\(parts[1]).jsonl") {
                    result.transcriptPath = lines[1]
                }
            }
        }
        return result
    }

    /// Clears the "running" marker before a fresh shell starts (the old shell is gone).
    func clearRunning(sessionID: UUID) {
        try? FileManager.default.removeItem(at: runningDirectory.appendingPathComponent(sessionID.uuidString))
    }

    /// Forgets everything recorded for a session (it was closed/deleted).
    func forget(sessionID: UUID) {
        clearRunning(sessionID: sessionID)
        try? FileManager.default.removeItem(at: agentsDirectory.appendingPathComponent(sessionID.uuidString))
    }

    func prune(keeping ids: Set<UUID>) {
        for dir in [runningDirectory, agentsDirectory] {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files where UUID(uuidString: file.lastPathComponent).map({ !ids.contains($0) }) ?? false {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func modificationDate(_ url: URL) -> Date {
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
        return Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

// MARK: - Scripts

extension ShellIntegration {
    enum Scripts {
        static let header = "# Generated by TerminalWeave — rewritten at every launch. Loads your own zsh files unchanged.\n"

        /// Sources the user's copy of `file` with ZDOTDIR pointing at the user's directory meanwhile.
        static func wrapper(_ file: String) -> String {
            header + """
            _tw_integration_dir="$ZDOTDIR"
            ZDOTDIR="${TERMINALWEAVE_USER_ZDOTDIR:-$HOME}"
            [[ -r "$ZDOTDIR/\(file)" ]] && builtin source "$ZDOTDIR/\(file)"
            ZDOTDIR="$_tw_integration_dir"

            """
        }

        static let zshenv = header + """
        _tw_integration_dir="$ZDOTDIR"
        ZDOTDIR="${TERMINALWEAVE_USER_ZDOTDIR:-$HOME}"
        [[ -r "$ZDOTDIR/.zshenv" ]] && builtin source "$ZDOTDIR/.zshenv"
        # Your .zshenv may set ZDOTDIR; remember where your other files live.
        export TERMINALWEAVE_USER_ZDOTDIR="$ZDOTDIR"
        if [[ -o interactive ]]; then
          ZDOTDIR="$_tw_integration_dir"
        elif [[ "$TERMINALWEAVE_USER_ZDOTDIR" == "$HOME" ]]; then
          unset ZDOTDIR
        fi

        """

        static let zshrc = wrapper(".zshrc") + """
        # Record the command currently running so TerminalWeave can bring it back after a restart.
        if [[ -n "$TERMINALWEAVE_STATE_DIR" && -n "$TERMINALWEAVE_SESSION_ID" ]]; then
          typeset -g _tw_cmd_file="$TERMINALWEAVE_STATE_DIR/running/$TERMINALWEAVE_SESSION_ID"
          [[ -d "${_tw_cmd_file:h}" ]] || command mkdir -p "${_tw_cmd_file:h}" 2>/dev/null
          _tw_preexec() { builtin print -r -- "$1" >| "$_tw_cmd_file" 2>/dev/null }
          _tw_precmd() { [[ -s "$_tw_cmd_file" ]] && : >| "$_tw_cmd_file" 2>/dev/null }
          autoload -Uz add-zsh-hook
          add-zsh-hook preexec _tw_preexec
          add-zsh-hook precmd _tw_precmd
        fi

        """

        static let zlogin = header + """
        _tw_integration_dir="$ZDOTDIR"
        ZDOTDIR="${TERMINALWEAVE_USER_ZDOTDIR:-$HOME}"
        [[ -r "$ZDOTDIR/.zlogin" ]] && builtin source "$ZDOTDIR/.zlogin"
        # Startup is done: give ZDOTDIR back to you.
        [[ "$ZDOTDIR" == "$HOME" ]] && unset ZDOTDIR
        unset _tw_integration_dir
        # claude/codex wrappers that report conversation IDs (TerminalWeave shells only).
        [[ -n "$TERMINALWEAVE_BIN" && -d "$TERMINALWEAVE_BIN" ]] && path=("$TERMINALWEAVE_BIN" ${path:#$TERMINALWEAVE_BIN})

        """

        /// Finds the next real `name` on PATH after the wrapper directory.
        static func findReal(_ name: String) -> String {
            """
            self_dir="$(cd "$(dirname "$0")" && pwd -P)"
            real=""
            old_ifs="$IFS"; IFS=:
            for d in $PATH; do
              [ -n "$d" ] || continue
              [ "$(cd "$d" 2>/dev/null && pwd -P)" = "$self_dir" ] && continue
              if [ -x "$d/\(name)" ] && [ ! -d "$d/\(name)" ]; then real="$d/\(name)"; break; fi
            done
            IFS="$old_ifs"
            if [ -z "$real" ]; then echo "\(name): command not found" >&2; exit 127; fi

            """
        }

        static let claudeShim = """
        #!/bin/sh
        # TerminalWeave wrapper: runs the real claude with a SessionStart hook that records which
        # conversation this terminal session is in. Everything else is passed through untouched.
        \(findReal("claude"))
        case "$1" in
          mcp|config|update|upgrade|doctor|install|setup-token|migrate-installer|plugin|plugins|auth|login|logout|-v|--version|-h|--help)
            exec "$real" "$@" ;;
        esac
        for a in "$@"; do
          case "$a" in -p|--print) exec "$real" "$@" ;; esac
        done
        hook="$TERMINALWEAVE_INTEGRATION_DIR/claude-hook.sh"
        if [ -z "$TERMINALWEAVE_SESSION_ID" ] || [ -z "$TERMINALWEAVE_STATE_DIR" ] || [ ! -x "$hook" ]; then
          exec "$real" "$@"
        fi
        settings=$(printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"\\\\"%s\\\\" \\\\"%s\\\\" \\\\"%s\\\\""}]}]}}' "$hook" "$TERMINALWEAVE_STATE_DIR" "$TERMINALWEAVE_SESSION_ID")
        exec "$real" --settings "$settings" "$@"

        """

        static let claudeHook = """
        #!/bin/sh
        # Claude Code SessionStart hook (TerminalWeave): records the conversation ID and its transcript
        # path (where `/rename` titles are written). Prints nothing.
        state="$1"; sid="$2"
        input=$(cat)
        [ -n "$state" ] && [ -n "$sid" ] || exit 0
        conv=$(printf '%s' "$input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\\([A-Za-z0-9-]*\\)".*/\\1/p' | head -n 1)
        [ -n "$conv" ] || exit 0
        transcript=$(printf '%s' "$input" | sed -n 's/.*"transcript_path"[[:space:]]*:[[:space:]]*"\\([^"]*\\)".*/\\1/p' | head -n 1)
        mkdir -p "$state/agents" 2>/dev/null
        printf 'claude %s\\n%s\\n' "$conv" "$transcript" > "$state/agents/$sid" 2>/dev/null
        exit 0

        """

        static let codexShim = """
        #!/bin/sh
        # TerminalWeave wrapper: runs the real codex with a notify program that records which
        # conversation this terminal session is in. Your own `notify` setting is kept and still called.
        \(findReal("codex"))
        case "$1" in
          exec|e|login|logout|mcp|mcp-server|app-server|completion|sandbox|debug|apply|a|cloud|features|help|proto|generate-ts|-h|--help|-V|--version)
            exec "$real" "$@" ;;
        esac
        notify_script="$TERMINALWEAVE_INTEGRATION_DIR/codex-notify.sh"
        if [ -z "$TERMINALWEAVE_SESSION_ID" ] || [ -z "$TERMINALWEAVE_STATE_DIR" ] || [ ! -x "$notify_script" ]; then
          exec "$real" "$@"
        fi
        cfg="${CODEX_HOME:-$HOME/.codex}/config.toml"
        orig=""
        if [ -f "$cfg" ]; then
          # Top-level `notify = [...]` (before the first [table]); must be a one-line array to be forwarded.
          line=$(awk '/^[[:space:]]*\\[/{exit} /^[[:space:]]*notify[[:space:]]*=/{print; exit}' "$cfg")
          if [ -n "$line" ]; then
            case "$line" in
              *\\[*\\]*) orig=$(printf '%s' "$line" | sed -e 's/^[^[]*\\[//' -e 's/\\][^]]*$//') ;;
              *) exec "$real" "$@" ;;
            esac
          fi
        fi
        notify="[\\"$notify_script\\", \\"$TERMINALWEAVE_STATE_DIR\\", \\"$TERMINALWEAVE_SESSION_ID\\""
        [ -n "$(printf '%s' "$orig" | tr -d '[:space:]')" ] && notify="$notify, $orig"
        notify="$notify]"
        case "$1" in
          resume|fork) sub="$1"; shift; exec "$real" "$sub" -c "notify=$notify" "$@" ;;
          *) exec "$real" -c "notify=$notify" "$@" ;;
        esac

        """

        static let codexNotify = """
        #!/bin/sh
        # Codex notify program (TerminalWeave): records the thread ID, then forwards to your own notify program.
        state="$1"; sid="$2"; shift 2
        json=""
        for last in "$@"; do json="$last"; done
        conv=$(printf '%s' "$json" | sed -n 's/.*"thread[-_]id"[[:space:]]*:[[:space:]]*"\\([A-Za-z0-9-]*\\)".*/\\1/p' | head -n 1)
        if [ -n "$conv" ] && [ -n "$state" ] && [ -n "$sid" ]; then
          mkdir -p "$state/agents" 2>/dev/null
          printf 'codex %s\\n' "$conv" > "$state/agents/$sid" 2>/dev/null
        fi
        # Forward: "$@" is your original notify command + its args + the JSON payload.
        [ $# -gt 1 ] && exec "$@"
        exit 0

        """
    }
}
