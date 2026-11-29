import Foundation

/// How a session comes back after the app relaunches (e.g. after a macOS restart).
enum RecoveryMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Re-open in the saved directory and run the Resume Command (or Launch Command).
    case autoResume
    /// Re-open in the saved directory and type the Resume Command at the prompt, without pressing Return.
    case staged
    /// Re-open in the saved directory with a plain shell; run nothing.
    case shellOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .autoResume: return "Auto-Resume"
        case .staged: return "Staged (press Return)"
        case .shellOnly: return "Shell Only"
        }
    }

    var explanation: String {
        switch self {
        case .autoResume: return "Runs the resume command automatically."
        case .staged: return "Types the resume command at the prompt so you only press Return."
        case .shellOnly: return "Opens a shell in the saved directory and runs nothing."
        }
    }
}

/// Per-session override of the global recovery mode.
enum RecoveryOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case inherit
    case autoResume
    case staged
    case shellOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inherit: return "Use Global Default"
        case .autoResume: return RecoveryMode.autoResume.title
        case .staged: return RecoveryMode.staged.title
        case .shellOnly: return RecoveryMode.shellOnly.title
        }
    }

    func resolved(global: RecoveryMode) -> RecoveryMode {
        switch self {
        case .inherit: return global
        case .autoResume: return .autoResume
        case .staged: return .staged
        case .shellOnly: return .shellOnly
        }
    }
}

/// A small palette used for project and profile color tags.
enum TagColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case gray, red, orange, yellow, green, mint, teal, blue, indigo, purple, pink, brown

    var id: String { rawValue }
}

struct EnvVar: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var key: String
    var value: String
}

/// A reusable recipe for starting an agent (or plain shell) inside a session.
struct AgentProfile: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// Short label shown in the sidebar (e.g. "ABC").
    var badge: String
    var color: TagColor = .blue
    /// Command or alias typed into the interactive shell on a fresh start (e.g. `claude-ABC`).
    var launchCommand: String = ""
    /// Command used to pick up where the agent left off (e.g. `claude-ABC --continue`).
    var resumeCommand: String = ""
    var environment: [EnvVar] = []

    static let plainShellID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    static var defaults: [AgentProfile] {
        [
            AgentProfile(id: plainShellID, name: "Plain Shell", badge: "SH", color: .gray),
            AgentProfile(name: "Claude Code", badge: "CC", color: .orange,
                         launchCommand: "claude", resumeCommand: "claude --continue"),
            AgentProfile(name: "Codex CLI", badge: "CX", color: .teal,
                         launchCommand: "codex", resumeCommand: "codex resume --last"),
        ]
    }
}

struct Session: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var profileID: UUID?
    /// Last known working directory of the session's shell.
    var workingDirectory: String
    /// One-line goal/context label, e.g. "Refactoring auth middleware".
    var note: String = ""
    var pinned: Bool = false
    var recovery: RecoveryOverride = .inherit
    var createdAt = Date.nowRounded
    /// What was running in the shell when last observed (nil = at the prompt).
    var lastRunning: RunningCommand? = nil
    /// The agent conversation this session was last in, for exact resume.
    var conversation: AgentConversation? = nil
    /// The agent's own title for the conversation (Claude `/rename`) when it was last synced into `name`.
    var agentTitle: String? = nil
}

extension Session {
    /// Adopts the agent's title as the session name, but only when that title changed since the last
    /// sync, so a name typed in TerminalWeave sticks until the conversation is renamed again.
    /// Returns whether anything changed.
    @discardableResult
    mutating func syncAgentTitle(_ title: String?) -> Bool {
        guard let title, title != agentTitle else { return false }
        agentTitle = title
        name = title
        return true
    }
}

struct Project: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var rootPath: String
    var color: TagColor? = nil
    /// SF Symbol name.
    var icon: String? = nil
    var archived: Bool = false
    var isExpanded: Bool = true
    var sessions: [Session] = []

    /// Sessions in display order: pinned first, then user order.
    var orderedSessions: [Session] {
        sessions.filter(\.pinned) + sessions.filter { !$0.pinned }
    }
}

struct WorkspaceSnapshot: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var createdAt = Date.nowRounded
    var projects: [Project]
}

struct AppSettings: Codable, Hashable, Sendable {
    var defaultRecovery: RecoveryMode = .staged
    var restoreScrollback: Bool = true
    var fontName: String = ""          // empty = system monospaced
    var fontSize: Double = 13
    var scrollbackLines: Int = 10_000
    /// Bounce/badge the Dock when a background session needs attention.
    var dockBadge: Bool = true
}

/// Everything TerminalWeave persists to disk.
struct WorkspaceState: Codable, Hashable, Sendable {
    static let currentVersion = 1

    var version: Int = WorkspaceState.currentVersion
    var projects: [Project] = []
    var profiles: [AgentProfile] = AgentProfile.defaults
    var snapshots: [WorkspaceSnapshot] = []
    var settings = AppSettings()
    var selectedSessionID: UUID?
    var lastSavedAt: Date?

    init() {}

    // Tolerant decoding so that adding fields later never wipes a user's workspace.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? WorkspaceState.currentVersion
        projects = try c.decodeIfPresent([Project].self, forKey: .projects) ?? []
        profiles = try c.decodeIfPresent([AgentProfile].self, forKey: .profiles) ?? AgentProfile.defaults
        snapshots = try c.decodeIfPresent([WorkspaceSnapshot].self, forKey: .snapshots) ?? []
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        selectedSessionID = try c.decodeIfPresent(UUID.self, forKey: .selectedSessionID)
        lastSavedAt = try c.decodeIfPresent(Date.self, forKey: .lastSavedAt)
    }
}

extension AppSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        defaultRecovery = try c.decodeIfPresent(RecoveryMode.self, forKey: .defaultRecovery) ?? d.defaultRecovery
        restoreScrollback = try c.decodeIfPresent(Bool.self, forKey: .restoreScrollback) ?? d.restoreScrollback
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? d.fontName
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        scrollbackLines = try c.decodeIfPresent(Int.self, forKey: .scrollbackLines) ?? d.scrollbackLines
        dockBadge = try c.decodeIfPresent(Bool.self, forKey: .dockBadge) ?? d.dockBadge
    }
}

extension Date {
    /// Whole-second timestamp, so values survive the JSON round trip exactly.
    static var nowRounded: Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }
}
