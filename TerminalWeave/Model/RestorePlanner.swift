import Foundation

/// Why a session's shell is being started.
enum StartReason: Sendable, Equatable {
    /// A brand-new session the user just created.
    case new
    /// Coming back after an app relaunch / macOS restart.
    case restore
    /// The user explicitly restarted the session.
    case restart
    /// The user explicitly asked to resume the agent.
    case resume
    /// A session created from a workspace snapshot.
    case snapshot
}

/// What to do in a freshly started shell.
struct StartupAction: Equatable, Sendable {
    /// Text to type into the shell, if any.
    var command: String?
    /// Whether to press Return after typing it.
    var execute: Bool
    /// Set when an auto-run was downgraded to staged for safety.
    var safetyNote: String?

    static let none = StartupAction(command: nil, execute: false, safetyNote: nil)

    var isStaged: Bool { command != nil && !execute }
}

enum RestorePlanner {
    static func plan(reason: StartReason,
                     profile: AgentProfile?,
                     recovery: RecoveryMode) -> StartupAction {
        let launch = profile?.launchCommand.trimmed ?? ""
        let resume = profile?.resumeCommand.trimmed ?? ""
        let resumeOrLaunch = resume.isEmpty ? launch : resume

        let candidate: (String, Bool)
        switch reason {
        case .new, .restart:
            candidate = (launch, true)
        case .resume:
            candidate = (resumeOrLaunch, true)
        case .restore, .snapshot:
            switch recovery {
            case .shellOnly: return .none
            case .staged: candidate = (resumeOrLaunch, false)
            case .autoResume: candidate = (resumeOrLaunch, true)
            }
        }

        let (command, execute) = candidate
        guard !command.isEmpty else { return .none }

        // Never auto-run something that looks destructive on an unattended restore.
        if execute, reason == .restore || reason == .snapshot,
           let hit = CommandSafety.destructiveMatch(in: command) {
            return StartupAction(command: command, execute: false,
                                 safetyNote: "Not auto-run: looks destructive (\(hit)). Review, then press Return.")
        }
        return StartupAction(command: command, execute: execute, safetyNote: nil)
    }
}

/// Heuristic guard against automatically executing destructive commands.
enum CommandSafety {
    private static let patterns: [(String, String)] = [
        (#"(^|[\s;&|(])rm\s+(-[a-zA-Z]*[rRf][a-zA-Z]*\s*)+"#, "rm -r/-f"),
        (#"(^|[\s;&|(])sudo(\s|$)"#, "sudo"),
        (#"git\s+reset\s+--hard"#, "git reset --hard"),
        (#"git\s+clean\s+-[a-zA-Z]*f"#, "git clean -f"),
        (#"git\s+push\s+.*(--force|-f(\s|$))"#, "git push --force"),
        (#"git\s+checkout\s+--\s"#, "git checkout --"),
        (#"git\s+branch\s+-D"#, "git branch -D"),
        (#"(^|[\s;&|(])mkfs"#, "mkfs"),
        (#"(^|[\s;&|(])dd\s+.*of="#, "dd of="),
        (#"(^|[\s;&|(])(shutdown|reboot|halt)(\s|$)"#, "shutdown/reboot"),
        (#">\s*/dev/(disk|sd|rdisk)"#, "write to raw disk"),
        (#":\(\)\s*\{"#, "fork bomb"),
        (#"(^|[\s;&|(])(chmod|chown)\s+-R"#, "recursive chmod/chown"),
        (#"(^|[\s;&|(])kill(all)?\s+-9"#, "kill -9"),
        (#"(?i)drop\s+(table|database)"#, "DROP TABLE/DATABASE"),
        (#"--dangerously-skip-permissions"#, "skips agent permission prompts"),
    ]

    private static let compiled: [(NSRegularExpression, String)] = patterns.compactMap { pattern, label in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, label) }
    }

    /// Returns a human-readable label for the first destructive pattern found, or nil.
    static func destructiveMatch(in command: String) -> String? {
        let range = NSRange(command.startIndex..., in: command)
        for (regex, label) in compiled where regex.firstMatch(in: command, range: range) != nil {
            return label
        }
        return nil
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Expands a leading `~` to the user's home directory.
    var expandingTilde: String { (self as NSString).expandingTildeInPath }

    /// Replaces the home directory prefix with `~` for display.
    var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
