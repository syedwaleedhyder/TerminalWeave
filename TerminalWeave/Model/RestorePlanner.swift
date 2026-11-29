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
    /// Warning shown when the command needs review (destructive, or may resume the wrong conversation).
    var safetyNote: String?
    /// Neutral explanation shown with a staged command.
    var hint: String? = nil

    static let none = StartupAction(command: nil, execute: false, safetyNote: nil)

    var isStaged: Bool { command != nil && !execute }
}

enum RestorePlanner {
    static func plan(reason: StartReason,
                     profile: AgentProfile?,
                     recovery: RecoveryMode,
                     context: ResumeContext = ResumeContext()) -> StartupAction {
        let launch = profile?.launchCommand.trimmed ?? ""
        let resume = profile?.resumeCommand.trimmed ?? ""
        let resumeOrLaunch = resume.isEmpty ? launch : resume

        let action: StartupAction
        switch reason {
        case .new, .restart:
            action = StartupAction(command: launch, execute: true)
        case .resume:
            action = resumeAction(launch: launch, resumeOrLaunch: resumeOrLaunch, context: context, auto: true)
        case .restore, .snapshot:
            if recovery == .shellOnly { return .none }
            action = resumeAction(launch: launch, resumeOrLaunch: resumeOrLaunch, context: context,
                                  auto: recovery == .autoResume)
        }
        guard let command = action.command, !command.trimmed.isEmpty else { return .none }

        // Never auto-run something that looks destructive on an unattended restore.
        if reason == .restore || reason == .snapshot, let hit = CommandSafety.destructiveMatch(in: command) {
            return StartupAction(command: command, execute: false,
                                 safetyNote: "Not auto-run: looks destructive (\(hit)). Review, then press Return.")
        }
        return action
    }

    /// Decides how to bring a session back: exact agent conversation > what was running > profile.
    private static func resumeAction(launch: String, resumeOrLaunch: String,
                                     context: ResumeContext, auto: Bool) -> StartupAction {
        if let running = context.running {
            if let invocation = AgentInvocation.parse(running.command) {
                if let id = invocation.explicitID
                    ?? context.conversation(for: invocation.kind, runStartedAt: running.startedAt)?.id {
                    return StartupAction(command: invocation.resumeCommand(id: id), execute: auto)
                }
                return StartupAction(command: invocation.fallbackResumeCommand, execute: false,
                                     safetyNote: ambiguousNote(invocation.kind))
            }
            let command = running.command.trimmed
            if command == launch || command == resumeOrLaunch {
                // The profile's own command was running: resume it the profile's way.
                return StartupAction(command: resumeOrLaunch, execute: auto)
            }
            return StartupAction(command: command, execute: false,
                                 hint: "This was running when TerminalWeave quit — press Return to run it again.")
        }

        // Nothing was running: fall back to the session's profile.
        guard !launch.isEmpty else { return .none }
        if let invocation = AgentInvocation.parse(launch),
           let conversation = context.conversation(for: invocation.kind) {
            return StartupAction(command: invocation.resumeCommand(id: conversation.id), execute: auto)
        }
        return StartupAction(command: resumeOrLaunch, execute: auto)
    }

    private static func ambiguousNote(_ kind: AgentKind) -> String {
        "Couldn't tell which \(kind.displayName) conversation this session was in, so this resumes the most recent one — it may belong to another session. Check, then press Return."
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
