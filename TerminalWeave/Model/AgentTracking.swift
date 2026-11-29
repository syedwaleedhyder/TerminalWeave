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

/// Claude Code's transcript for a conversation (`<config dir>/projects/<folder>/<id>.jsonl`). `/rename`
/// appends `{"type":"custom-title","customTitle":"…"}` lines to it.
enum ClaudeTranscript {
    /// The newest `/rename` title in a transcript, or nil if it was never renamed.
    static func customTitle(in data: Data) -> String? {
        let marker = Data(#""custom-title""#.utf8)
        var upper = data.endIndex
        while let hit = data.range(of: marker, options: .backwards, in: data.startIndex..<upper) {
            let lineStart = data[..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[hit.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
            if let object = try? JSONSerialization.jsonObject(with: Data(data[lineStart..<lineEnd])) as? [String: Any],
               object["type"] as? String == "custom-title",
               let title = (object["customTitle"] as? String)?.trimmed, !title.isEmpty {
                return title
            }
            upper = lineStart // e.g. a message that merely mentions "custom-title"
        }
        return nil
    }

    /// Finds a conversation's transcript: the path the hook reported, else a search of `~/.claude*`
    /// config dirs (covers aliases like `CLAUDE_CONFIG_DIR=~/.claude-work claude` recorded before the
    /// hook reported paths).
    static func locate(conversationID id: String, hint: String?, home: URL) -> URL? {
        let fm = FileManager.default
        if let hint, hint.hasSuffix("/\(id).jsonl"), fm.fileExists(atPath: hint) { return URL(fileURLWithPath: hint) }
        guard AgentInvocation.isConversationID(id),
              let configDirs = try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil) else { return nil }
        for dir in configDirs where dir.lastPathComponent.hasPrefix(".claude") {
            guard let folders = try? fm.contentsOfDirectory(at: dir.appendingPathComponent("projects"),
                                                            includingPropertiesForKeys: nil) else { continue }
            for folder in folders {
                let file = folder.appendingPathComponent("\(id).jsonl")
                if fm.fileExists(atPath: file.path) { return file }
            }
        }
        return nil
    }
}

/// Reads `/rename` titles, re-reading a transcript only when it changes and searching for a missing
/// one at most once a minute.
final class ClaudeTitleCache {
    private let home: URL
    private var located: [String: URL] = [:]
    private var lastMiss: [String: Date] = [:]
    private var titles: [URL: (size: Int, modified: Date, title: String?)] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    func title(conversationID id: String, hint: String?, now: Date = Date()) -> String? {
        guard let url = transcript(for: id, hint: hint, now: now),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let modified = attributes[.modificationDate] as? Date ?? .distantPast
        if let cached = titles[url], cached.size == size, cached.modified == modified { return cached.title }
        let title = (try? Data(contentsOf: url, options: .alwaysMapped)).flatMap(ClaudeTranscript.customTitle(in:))
        titles[url] = (size, modified, title)
        return title
    }

    private func transcript(for id: String, hint: String?, now: Date) -> URL? {
        let fm = FileManager.default
        // The hook's path is checked directly (Claude creates the file only after the first message).
        if let hint, hint.hasSuffix("/\(id).jsonl"), fm.fileExists(atPath: hint) {
            let url = URL(fileURLWithPath: hint)
            located[id] = url
            return url
        }
        if let url = located[id], fm.fileExists(atPath: url.path) { return url }
        if let miss = lastMiss[id], now.timeIntervalSince(miss) < 60 { return nil }
        guard let url = ClaudeTranscript.locate(conversationID: id, hint: nil, home: home) else {
            lastMiss[id] = now
            return nil
        }
        located[id] = url
        lastMiss[id] = nil
        return url
    }
}
