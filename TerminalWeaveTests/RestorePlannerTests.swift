import XCTest
@testable import TerminalWeave

final class RestorePlannerTests: XCTestCase {
    private let claude = AgentProfile(name: "Claude — ABC", badge: "ABC", launchCommand: "claude-ABC",
                                      resumeCommand: "claude-ABC --continue")
    private let launchOnly = AgentProfile(name: "Codex", badge: "CX", launchCommand: "codex")
    private let shell = AgentProfile(name: "Shell", badge: "SH")

    func testNewSessionRunsLaunchCommand() {
        let a = RestorePlanner.plan(reason: .new, profile: claude, recovery: .staged)
        XCTAssertEqual(a, StartupAction(command: "claude-ABC", execute: true, safetyNote: nil))
    }

    func testRestoreAutoResumeRunsResumeCommand() {
        let a = RestorePlanner.plan(reason: .restore, profile: claude, recovery: .autoResume)
        XCTAssertEqual(a.command, "claude-ABC --continue")
        XCTAssertTrue(a.execute)
    }

    func testRestoreStagedTypesWithoutExecuting() {
        let a = RestorePlanner.plan(reason: .restore, profile: claude, recovery: .staged)
        XCTAssertEqual(a.command, "claude-ABC --continue")
        XCTAssertFalse(a.execute)
        XCTAssertTrue(a.isStaged)
    }

    func testRestoreFallsBackToLaunchWhenNoResume() {
        let a = RestorePlanner.plan(reason: .restore, profile: launchOnly, recovery: .autoResume)
        XCTAssertEqual(a.command, "codex")
        XCTAssertTrue(a.execute)
    }

    func testShellOnlyRunsNothing() {
        XCTAssertEqual(RestorePlanner.plan(reason: .restore, profile: claude, recovery: .shellOnly), .none)
    }

    func testPlainShellProfileRunsNothing() {
        XCTAssertEqual(RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume), .none)
        XCTAssertEqual(RestorePlanner.plan(reason: .new, profile: nil, recovery: .autoResume), .none)
    }

    func testExplicitResumeAlwaysExecutes() {
        let a = RestorePlanner.plan(reason: .resume, profile: claude, recovery: .shellOnly)
        XCTAssertEqual(a.command, "claude-ABC --continue")
        XCTAssertTrue(a.execute)
    }

    func testDestructiveCommandIsNeverAutoRunOnRestore() {
        let risky = AgentProfile(name: "Risky", badge: "R", launchCommand: "x",
                                 resumeCommand: "git reset --hard && claude")
        let a = RestorePlanner.plan(reason: .restore, profile: risky, recovery: .autoResume)
        XCTAssertEqual(a.command, "git reset --hard && claude")
        XCTAssertFalse(a.execute, "destructive restore commands must be staged, not executed")
        XCTAssertNotNil(a.safetyNote)
    }

    func testRecoveryOverrideResolution() {
        XCTAssertEqual(RecoveryOverride.inherit.resolved(global: .autoResume), .autoResume)
        XCTAssertEqual(RecoveryOverride.staged.resolved(global: .autoResume), .staged)
        XCTAssertEqual(RecoveryOverride.shellOnly.resolved(global: .staged), .shellOnly)
    }
}

final class CommandSafetyTests: XCTestCase {
    func testFlagsDestructiveCommands() {
        let risky = ["rm -rf build", "sudo make install", "git reset --hard HEAD~1", "git clean -fdx",
                     "git push --force origin main", "git push -f", "dd if=/dev/zero of=/dev/disk2",
                     "cd x && rm -r y", "claude --dangerously-skip-permissions", "chmod -R 777 .",
                     "psql -c 'DROP TABLE users'", "killall -9 node"]
        for cmd in risky {
            XCTAssertNotNil(CommandSafety.destructiveMatch(in: cmd), "expected \(cmd) to be flagged")
        }
    }

    func testAllowsOrdinaryAgentCommands() {
        let safe = ["claude-ABC --continue", "codex resume --last", "claude", "npm run dev",
                    "git status", "git push origin main", "ls -la", "firm rm-tool", "echo removed"]
        for cmd in safe {
            XCTAssertNil(CommandSafety.destructiveMatch(in: cmd), "did not expect \(cmd) to be flagged")
        }
    }
}

@MainActor
final class ScrollbackCleanupTests: XCTestCase {
    func testDropsOldMarkersAndTrailingPrompt() {
        let saved = """
        me@mac proj % npm test
        all good
        me@mac proj %
        ──── restored from previous session · Nov 28, 2026 at 5:28 PM ────
        me@mac proj %
        ──── restored from previous session · Nov 28, 2026 at 5:31 PM ────
        me@mac proj %
        """
        XCTAssertEqual(TerminalSession.cleanedForRestore(saved),
                       ["me@mac proj % npm test", "all good"])
    }

    func testCollapsesRepeatedStagedCommandLines() {
        let saved = "me@mac tmp % claude --continue\nme@mac tmp % claude --continue\n──── restored from previous session ·x\nme@mac tmp % claude --continue"
        XCTAssertEqual(TerminalSession.cleanedForRestore(saved), ["me@mac tmp % claude --continue"])
    }

    func testKeepsAgentOutput() {
        XCTAssertEqual(TerminalSession.cleanedForRestore("line one\nline two"), ["line one", "line two"])
    }
}
