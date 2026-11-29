import Foundation

/// Agent CLIs whose conversations TerminalWeave can resume exactly.
enum AgentKind: String, Codable, Hashable, Sendable {
    case claude
    case codex

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }
}

/// The command that was running in a session's shell (recorded by the zsh integration).
struct RunningCommand: Codable, Hashable, Sendable {
    /// Exactly as typed, e.g. `claude-T3` or `npm run dev`.
    var command: String
    var startedAt: Date
}

/// The agent conversation a session was last in (reported by the Claude hook / Codex notify).
struct AgentConversation: Codable, Hashable, Sendable {
    var kind: AgentKind
    var id: String
    var updatedAt: Date

    var shortID: String { String(id.prefix(8)) }
}

/// What the restore planner knows about a session beyond its profile.
struct ResumeContext: Equatable, Sendable {
    /// What was running when the app quit (nil = shell was at its prompt, or unknown).
    var running: RunningCommand?
    /// The session's last known agent conversation.
    var conversation: AgentConversation?

    init(running: RunningCommand? = nil, conversation: AgentConversation? = nil) {
        self.running = running
        self.conversation = conversation
    }

    /// The conversation, if it belongs to `kind` and (when a run start is given) was reported during that run.
    func conversation(for kind: AgentKind, runStartedAt: Date? = nil) -> AgentConversation? {
        guard let c = conversation, c.kind == kind else { return nil }
        if let start = runStartedAt, c.updatedAt < start.addingTimeInterval(-2) { return nil }
        return c
    }
}

/// A parsed agent invocation such as `claude-T3`, `CLAUDE_CONFIG_DIR=~/.x claude --model opus` or `codex resume <id>`.
struct AgentInvocation: Equatable, Sendable {
    var kind: AgentKind
    /// Env assignments + command word, e.g. `claude-T3` — reused to build the resume command so
    /// aliases (and the config dir they select) are preserved.
    var prefix: String
    /// A conversation ID named on the command line itself (`--resume <id>`, `codex resume <id>`).
    var explicitID: String?

    static func parse(_ command: String) -> AgentInvocation? {
        let text = command.trimmed
        guard !text.isEmpty else { return nil }
        // Compound commands are re-run as typed rather than rewritten.
        let operators: [String] = ["\n", ";", "&&", "||", "|", "`", "$(", ">", "<"]
        if operators.contains(where: { text.contains($0) }) { return nil }

        let tokens = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        var index = 0
        while index < tokens.count, isAssignment(tokens[index]) { index += 1 }
        guard index < tokens.count else { return nil }
        let word = tokens[index]
        let base = (word as NSString).lastPathComponent.lowercased()

        let kind: AgentKind
        if base == "claude" || base.hasPrefix("claude-") || base.hasPrefix("claude_") {
            kind = .claude
        } else if base == "codex" || base.hasPrefix("codex-") || base.hasPrefix("codex_") {
            kind = .codex
        } else {
            return nil
        }

        let prefix = tokens[...index].joined(separator: " ")
        let args = Array(tokens[(index + 1)...])
        var explicitID: String?
        switch kind {
        case .claude:
            for (i, arg) in args.enumerated() where ["--resume", "-r", "--session-id"].contains(arg) {
                if i + 1 < args.count, isConversationID(args[i + 1]) { explicitID = args[i + 1] }
            }
        case .codex:
            if args.count >= 2, args[0] == "resume", isConversationID(args[1]) { explicitID = args[1] }
        }
        return AgentInvocation(kind: kind, prefix: prefix, explicitID: explicitID)
    }

    /// Resumes exactly this conversation.
    func resumeCommand(id: String) -> String {
        switch kind {
        case .claude: return "\(prefix) --resume \(id)"
        case .codex: return "\(prefix) resume \(id)"
        }
    }

    /// "Most recent conversation" — only correct when one agent ran in this folder.
    var fallbackResumeCommand: String {
        switch kind {
        case .claude: return "\(prefix) --continue"
        case .codex: return "\(prefix) resume --last"
        }
    }

    static func isAssignment(_ token: String) -> Bool {
        token.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil
    }

    /// Conversation IDs are UUID-like; anything else is rejected so file contents can't inject shell syntax.
    static func isConversationID(_ s: String) -> Bool {
        s.count >= 8 && s.count <= 64 && s.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*$"#, options: .regularExpression) != nil
    }
}
