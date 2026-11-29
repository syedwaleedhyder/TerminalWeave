import XCTest
@testable import TerminalWeave

final class AgentInvocationTests: XCTestCase {
    func testPlainAndAliasedClaude() {
        XCTAssertEqual(AgentInvocation.parse("claude")?.kind, .claude)
        let t3 = AgentInvocation.parse("claude-T3")
        XCTAssertEqual(t3?.kind, .claude)
        XCTAssertEqual(t3?.prefix, "claude-T3")
        XCTAssertEqual(t3?.resumeCommand(id: "1bdac642-a643"), "claude-T3 --resume 1bdac642-a643")
        XCTAssertEqual(t3?.fallbackResumeCommand, "claude-T3 --continue")
    }

    func testEnvPrefixAndFlagsArePreservedButFlagsDropped() {
        let inv = AgentInvocation.parse("CLAUDE_CONFIG_DIR=~/.claude-idp claude --model opus")
        XCTAssertEqual(inv?.prefix, "CLAUDE_CONFIG_DIR=~/.claude-idp claude")
        XCTAssertNil(inv?.explicitID)
    }

    func testExplicitIDs() {
        XCTAssertEqual(AgentInvocation.parse("claude --resume 0f3c9a2e-1111-2222-3333-444455556666")?.explicitID,
                       "0f3c9a2e-1111-2222-3333-444455556666")
        XCTAssertEqual(AgentInvocation.parse("claude-T3 -r abcdef12")?.explicitID, "abcdef12")
        XCTAssertEqual(AgentInvocation.parse("codex resume 019a-thread-abcdef")?.explicitID, "019a-thread-abcdef")
        XCTAssertNil(AgentInvocation.parse("codex resume --last")?.explicitID)
    }

    func testCodex() {
        let inv = AgentInvocation.parse("/opt/homebrew/bin/codex")
        XCTAssertEqual(inv?.kind, .codex)
        XCTAssertEqual(inv?.resumeCommand(id: "abcdef1234"), "/opt/homebrew/bin/codex resume abcdef1234")
        XCTAssertEqual(inv?.fallbackResumeCommand, "/opt/homebrew/bin/codex resume --last")
    }

    func testRejectsNonAgentsAndCompoundCommands() {
        XCTAssertNil(AgentInvocation.parse("npm run dev"))
        XCTAssertNil(AgentInvocation.parse("claudette"))
        XCTAssertNil(AgentInvocation.parse("cd app && claude"))
        XCTAssertNil(AgentInvocation.parse("claude | tee log"))
        XCTAssertNil(AgentInvocation.parse("FOO=1"))
        XCTAssertNil(AgentInvocation.parse(""))
    }

    func testConversationIDValidation() {
        XCTAssertTrue(AgentInvocation.isConversationID("1bdac642-a643-4069-bd0c-32815abed510"))
        XCTAssertFalse(AgentInvocation.isConversationID("abc"))
        XCTAssertFalse(AgentInvocation.isConversationID("abcdef12; rm -rf ~"))
        XCTAssertFalse(AgentInvocation.isConversationID("-abcdefgh"))
    }
}

final class ResumePlanningTests: XCTestCase {
    private let shell = AgentProfile(name: "Shell", badge: "SH")
    private let claudeProfile = AgentProfile(name: "Claude T3", badge: "T3", launchCommand: "claude-T3",
                                             resumeCommand: "claude-T3 --continue")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func conv(_ kind: AgentKind, _ id: String, after seconds: TimeInterval = 5) -> AgentConversation {
        AgentConversation(kind: kind, id: id, updatedAt: start.addingTimeInterval(seconds))
    }

    func testPlainShellRunningAliasResumesExactConversation() {
        let ctx = ResumeContext(running: RunningCommand(command: "claude-T3", startedAt: start),
                                conversation: conv(.claude, "aaaaaaaa-1111"))
        let a = RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx)
        XCTAssertEqual(a, StartupAction(command: "claude-T3 --resume aaaaaaaa-1111", execute: true))
    }

    func testTenSessionsInOneFolderEachGetTheirOwnConversation() {
        let commands = (0..<10).map { i -> String? in
            let ctx = ResumeContext(running: RunningCommand(command: "claude", startedAt: start),
                                    conversation: conv(.claude, "conv\(i)-0000-1111"))
            return RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx).command
        }
        XCTAssertEqual(Set(commands.compactMap { $0 }).count, 10)
        XCTAssertEqual(commands[3], "claude --resume conv3-0000-1111")
    }

    func testStagedRecoveryTypesExactResumeWithoutRunning() {
        let ctx = ResumeContext(running: RunningCommand(command: "codex", startedAt: start),
                                conversation: conv(.codex, "thread-12345678"))
        let a = RestorePlanner.plan(reason: .restore, profile: shell, recovery: .staged, context: ctx)
        XCTAssertEqual(a.command, "codex resume thread-12345678")
        XCTAssertFalse(a.execute)
        XCTAssertNil(a.safetyNote)
    }

    func testStaleConversationFromEarlierRunIsNotUsed() {
        // Conversation reported long before this run started: belongs to an older run.
        let ctx = ResumeContext(running: RunningCommand(command: "claude", startedAt: start),
                                conversation: conv(.claude, "oldoldold-1111", after: -600))
        let a = RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx)
        XCTAssertEqual(a.command, "claude --continue")
        XCTAssertFalse(a.execute, "Ambiguous resume must never auto-run")
        XCTAssertNotNil(a.safetyNote)
    }

    func testWrongKindConversationIsNotUsed() {
        let ctx = ResumeContext(running: RunningCommand(command: "codex", startedAt: start),
                                conversation: conv(.claude, "aaaaaaaa-1111"))
        let a = RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx)
        XCTAssertEqual(a.command, "codex resume --last")
        XCTAssertFalse(a.execute)
    }

    func testExplicitIDOnCommandLineWins() {
        let ctx = ResumeContext(running: RunningCommand(command: "claude-T3 --resume bbbbbbbb-2222", startedAt: start))
        let a = RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx)
        XCTAssertEqual(a.command, "claude-T3 --resume bbbbbbbb-2222")
        XCTAssertTrue(a.execute)
    }

    func testOtherRunningCommandIsStagedWithHint() {
        let ctx = ResumeContext(running: RunningCommand(command: "npm run dev", startedAt: start))
        let a = RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx)
        XCTAssertEqual(a.command, "npm run dev")
        XCTAssertFalse(a.execute)
        XCTAssertNotNil(a.hint)
        XCTAssertNil(a.safetyNote)
    }

    func testDestructiveRunningCommandGetsSafetyNote() {
        let ctx = ResumeContext(running: RunningCommand(command: "sudo tail -f /var/log/system.log", startedAt: start))
        let a = RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx)
        XCTAssertFalse(a.execute)
        XCTAssertNotNil(a.safetyNote)
    }

    func testRunningCommandIgnoredWhenShellOnly() {
        let ctx = ResumeContext(running: RunningCommand(command: "claude", startedAt: start),
                                conversation: conv(.claude, "aaaaaaaa-1111"))
        XCTAssertEqual(RestorePlanner.plan(reason: .restore, profile: shell, recovery: .shellOnly, context: ctx), .none)
    }

    func testIdlePlainShellStillRunsNothing() {
        let ctx = ResumeContext(conversation: conv(.claude, "aaaaaaaa-1111"))
        XCTAssertEqual(RestorePlanner.plan(reason: .restore, profile: shell, recovery: .autoResume, context: ctx), .none)
    }

    func testAgentProfileUsesExactConversationInsteadOfContinue() {
        let ctx = ResumeContext(running: RunningCommand(command: "claude-T3", startedAt: start),
                                conversation: conv(.claude, "cccccccc-3333"))
        let a = RestorePlanner.plan(reason: .restore, profile: claudeProfile, recovery: .autoResume, context: ctx)
        XCTAssertEqual(a.command, "claude-T3 --resume cccccccc-3333")
        // Same when the session has a known conversation but the shell wasn't tracked (e.g. bash).
        let b = RestorePlanner.plan(reason: .restore, profile: claudeProfile, recovery: .autoResume,
                                    context: ResumeContext(conversation: conv(.claude, "dddddddd-4444")))
        XCTAssertEqual(b.command, "claude-T3 --resume dddddddd-4444")
    }

    func testAgentProfileWithoutConversationFallsBackToProfileResume() {
        let a = RestorePlanner.plan(reason: .restore, profile: claudeProfile, recovery: .autoResume)
        XCTAssertEqual(a, StartupAction(command: "claude-T3 --continue", execute: true))
    }

    func testRestartRunsLaunchCommandEvenWithConversation() {
        let ctx = ResumeContext(conversation: conv(.claude, "aaaaaaaa-1111"))
        let a = RestorePlanner.plan(reason: .restart, profile: claudeProfile, recovery: .autoResume, context: ctx)
        XCTAssertEqual(a.command, "claude-T3")
    }
}

/// Runs the generated wrapper/hook scripts against fake `claude` / `codex` binaries.
final class ShellIntegrationScriptTests: XCTestCase {
    private var root: URL!
    private var integration: ShellIntegration!
    private var fakeBin: URL!
    private let sid = "11111111-2222-3333-4444-555555555555"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tw-int-\(UUID().uuidString)")
        integration = ShellIntegration(dataDirectory: root)
        try integration.install()
        fakeBin = root.appendingPathComponent("fakebin")
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        // Fake CLIs print each argument on its own line.
        for name in ["claude", "codex"] {
            let url = fakeBin.appendingPathComponent(name)
            try "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func run(_ executable: URL, _ args: [String], stdin: String? = nil, env extra: [String: String] = [:]) throws -> String {
        let p = Process()
        p.executableURL = executable
        p.arguments = args
        var env = [
            "PATH": "\(integration.binDirectory.path):\(fakeBin.path):/usr/bin:/bin",
            "HOME": root.path,
            "TERMINALWEAVE_SESSION_ID": sid,
            "TERMINALWEAVE_STATE_DIR": integration.stateDirectory.path,
            "TERMINALWEAVE_INTEGRATION_DIR": integration.root.path,
        ]
        env.merge(extra) { _, new in new }
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        let input = Pipe()
        p.standardInput = input
        try p.run()
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private var claudeShim: URL { integration.binDirectory.appendingPathComponent("claude") }
    private var codexShim: URL { integration.binDirectory.appendingPathComponent("codex") }

    func testClaudeShimAddsSessionStartHook() throws {
        let lines = try run(claudeShim, ["--model", "opus"]).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "--settings")
        XCTAssertEqual(Array(lines.suffix(2)), ["--model", "opus"])
        let json = try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any]
        let hooks = (json?["hooks"] as? [String: Any])?["SessionStart"] as? [[String: Any]]
        let command = (hooks?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String
        XCTAssertNotNil(command)
        XCTAssertTrue(command!.contains("claude-hook.sh"))
        XCTAssertTrue(command!.contains(sid))
    }

    func testClaudeShimPassesThroughSubcommandsAndPrintMode() throws {
        XCTAssertEqual(try run(claudeShim, ["mcp", "list"]), "mcp\nlist\n")
        XCTAssertEqual(try run(claudeShim, ["-p", "hi"]), "-p\nhi\n")
    }

    func testClaudeShimPassesThroughOutsideTerminalWeave() throws {
        XCTAssertEqual(try run(claudeShim, ["x"], env: ["TERMINALWEAVE_SESSION_ID": ""]), "x\n")
    }

    func testClaudeHookRecordsConversation() throws {
        let hook = integration.root.appendingPathComponent("claude-hook.sh")
        let out = try run(hook, [integration.stateDirectory.path, sid],
                          stdin: #"{"session_id":"1bdac642-a643-4069-bd0c-32815abed510","hook_event_name":"SessionStart","source":"startup"}"#)
        XCTAssertEqual(out, "", "SessionStart output becomes model context; must stay silent")
        let seen = integration.observe(sessionID: UUID(uuidString: sid)!)
        XCTAssertEqual(seen.conversation?.kind, .claude)
        XCTAssertEqual(seen.conversation?.id, "1bdac642-a643-4069-bd0c-32815abed510")
    }

    func testClaudeHookRecordsTranscriptPath() throws {
        let hook = integration.root.appendingPathComponent("claude-hook.sh")
        let id = "1bdac642-a643-4069-bd0c-32815abed510"
        let path = "/Users/me/.claude-work/projects/-Users-me-My Project/\(id).jsonl"
        try run(hook, [integration.stateDirectory.path, sid],
                stdin: #"{"session_id":"\#(id)","transcript_path":"\#(path)","cwd":"/x","hook_event_name":"SessionStart"}"#)
        let seen = integration.observe(sessionID: UUID(uuidString: sid)!)
        XCTAssertEqual(seen.conversation?.id, id)
        XCTAssertEqual(seen.transcriptPath, path)
    }

    func testObserveIgnoresTranscriptPathForAnotherConversation() throws {
        let file = integration.agentsDirectory.appendingPathComponent(sid)
        try "claude 1bdac642-a643-4069-bd0c-32815abed510\n/tmp/other-conversation.jsonl\n".write(to: file, atomically: true, encoding: .utf8)
        let seen = integration.observe(sessionID: UUID(uuidString: sid)!)
        XCTAssertNotNil(seen.conversation)
        XCTAssertNil(seen.transcriptPath)
    }

    func testObserveReadsOneLineRecordings() throws {
        let file = integration.agentsDirectory.appendingPathComponent(sid)
        try "claude 1bdac642-a643-4069-bd0c-32815abed510\n".write(to: file, atomically: true, encoding: .utf8)
        let seen = integration.observe(sessionID: UUID(uuidString: sid)!)
        XCTAssertEqual(seen.conversation?.id, "1bdac642-a643-4069-bd0c-32815abed510")
        XCTAssertNil(seen.transcriptPath)
    }

    func testCodexShimInjectsNotifyAndKeepsUsersNotify() throws {
        let codexHome = root.appendingPathComponent("codexhome")
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        try """
        model = "gpt-5"
        notify = ["/Applications/My Notifier.app/notify", "turn-ended"]

        [profiles.x]
        notify = ["nope"]
        """.write(to: codexHome.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let lines = try run(codexShim, [], env: ["CODEX_HOME": codexHome.path]).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, "-c")
        let value = lines[1]
        XCTAssertTrue(value.hasPrefix("notify=["))
        XCTAssertTrue(value.contains("codex-notify.sh"))
        XCTAssertTrue(value.hasSuffix(#""/Applications/My Notifier.app/notify", "turn-ended"]"#), value)
        XCTAssertFalse(value.contains("nope"))

        let resume = try run(codexShim, ["resume", "abc"], env: ["CODEX_HOME": codexHome.path]).split(separator: "\n").map(String.init)
        XCTAssertEqual(resume.first, "resume")
        XCTAssertEqual(resume[1], "-c")
        XCTAssertEqual(resume.last, "abc")
    }

    func testCodexShimWithoutUserNotify() throws {
        let lines = try run(codexShim, ["hello"]).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[1].hasSuffix(#"", "\#(sid)"]"#), lines[1])
        XCTAssertEqual(lines[2], "hello")
    }

    func testCodexShimPassesThroughExec() throws {
        XCTAssertEqual(try run(codexShim, ["exec", "do it"]), "exec\ndo it\n")
    }

    func testCodexNotifyRecordsThreadAndForwards() throws {
        let notify = integration.root.appendingPathComponent("codex-notify.sh")
        let forwarded = fakeBin.appendingPathComponent("claude") // any arg-echoing program
        let payload = #"{"type":"agent-turn-complete","thread-id":"019a1b2c-3d4e-5f60-7182-93a4b5c6d7e8","turn-id":"1"}"#
        let out = try run(notify, [integration.stateDirectory.path, sid, forwarded.path, "turn-ended", payload])
        XCTAssertEqual(out, "turn-ended\n\(payload)\n")
        let seen = integration.observe(sessionID: UUID(uuidString: sid)!)
        XCTAssertEqual(seen.conversation, AgentConversation(kind: .codex, id: "019a1b2c-3d4e-5f60-7182-93a4b5c6d7e8",
                                                             updatedAt: seen.conversation!.updatedAt))
        // Without a user notify program it just records.
        XCTAssertEqual(try run(notify, [integration.stateDirectory.path, sid, payload]), "")
    }

    func testZshHooksRecordRunningCommand() throws {
        let zdot = root.appendingPathComponent("userzdot")
        try FileManager.default.createDirectory(at: zdot, withIntermediateDirectories: true)
        try "alias hello='echo hi'\ntypeset -g USER_RC_LOADED=1\n".write(to: zdot.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        // Interactive zsh reading commands from stdin: preexec/precmd fire per command.
        let script = """
        print -r -- "rc=$USER_RC_LOADED zdot=$ZDOTDIR"
        cat "$TERMINALWEAVE_STATE_DIR/running/$TERMINALWEAVE_SESSION_ID"
        hello
        exit

        """
        let out = try run(URL(fileURLWithPath: "/bin/zsh"), ["-i"], stdin: script,
                          env: ["ZDOTDIR": integration.zshDirectory.path, "TERMINALWEAVE_USER_ZDOTDIR": zdot.path])
        XCTAssertTrue(out.contains("rc=1"), out)
        XCTAssertTrue(out.contains(#"cat "$TERMINALWEAVE_STATE_DIR/running/$TERMINALWEAVE_SESSION_ID""#), out)
        XCTAssertTrue(out.contains("hi"), out)
        let seen = integration.observe(sessionID: UUID(uuidString: sid)!)
        // After `exit` no precmd runs, so the file holds the last command; at a prompt it would be empty.
        XCTAssertNotNil(seen.runningState)
    }
}

@MainActor
final class ActivityNameTests: XCTestCase {
    func testVersionLikeProcessNames() {
        XCTAssertTrue(AppModel.isVersionLike("2.1.332"))
        XCTAssertTrue(AppModel.isVersionLike("v1.0"))
        XCTAssertFalse(AppModel.isVersionLike("claude"))
        XCTAssertFalse(AppModel.isVersionLike("node"))
        XCTAssertFalse(AppModel.isVersionLike("42"))
    }
}

final class ClaudeTitleTests: XCTestCase {
    private let id = "d020b30a-08bc-48df-8e6b-c761173d49df"

    private func transcript(_ lines: [String]) -> Data { Data((lines.joined(separator: "\n") + "\n").utf8) }

    func testNewestCustomTitleWins() {
        let data = transcript([
            #"{"type":"user","message":{"content":"hello"}}"#,
            #"{"type":"custom-title","customTitle":"First name","sessionId":"x"}"#,
            #"{"type":"ai-title","aiTitle":"Auto title"}"#,
            #"{"type":"custom-title","customTitle":"Giles inbound call funnel & KPIs (Nov 17–25)","sessionId":"x"}"#,
            #"{"type":"assistant","message":{"content":"done"}}"#,
        ])
        XCTAssertEqual(ClaudeTranscript.customTitle(in: data), "Giles inbound call funnel & KPIs (Nov 17–25)")
    }

    func testMentionsOfCustomTitleInMessagesAreSkipped() {
        let data = transcript([
            #"{"type":"custom-title","customTitle":"Real \"quoted\" title"}"#,
            #"{"type":"user","message":{"content":"what does \"custom-title\" mean?"}}"#,
        ])
        XCTAssertEqual(ClaudeTranscript.customTitle(in: data), #"Real "quoted" title"#)
    }

    func testNoTitle() {
        XCTAssertNil(ClaudeTranscript.customTitle(in: transcript([#"{"type":"ai-title","aiTitle":"Auto"}"#])))
        XCTAssertNil(ClaudeTranscript.customTitle(in: transcript([#"{"type":"custom-title","customTitle":"  "}"#])))
        XCTAssertNil(ClaudeTranscript.customTitle(in: Data()))
    }

    func testFindsTranscriptInAnyClaudeConfigDirAndRereadsOnChange() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("tw-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent(".claude-idp/projects/-Users-me-idp-stack")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(id).jsonl")
        try transcript([#"{"type":"user"}"#]).write(to: file)

        let cache = ClaudeTitleCache(home: home)
        XCTAssertNil(cache.title(conversationID: id, hint: nil))
        try transcript([#"{"type":"user"}"#, #"{"type":"custom-title","customTitle":"Renamed"}"#]).write(to: file)
        XCTAssertEqual(cache.title(conversationID: id, hint: nil), "Renamed")
        XCTAssertNil(cache.title(conversationID: "aaaaaaaa-0000-0000-0000-000000000000", hint: nil))
    }

    func testHintedPathIsUsedDirectly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(id).jsonl")
        try transcript([#"{"type":"custom-title","customTitle":"From hint"}"#]).write(to: file)
        let cache = ClaudeTitleCache(home: URL(fileURLWithPath: "/nonexistent"))
        XCTAssertEqual(cache.title(conversationID: id, hint: file.path), "From hint")
    }

    func testSessionAdoptsTitleOnlyWhenItChanges() {
        var session = Session(name: "Claude · idp", workingDirectory: "/tmp")
        XCTAssertFalse(session.syncAgentTitle(nil))
        XCTAssertTrue(session.syncAgentTitle("Giles call funnel"))
        XCTAssertEqual(session.name, "Giles call funnel")
        session.name = "My own name"            // renamed in TerminalWeave
        XCTAssertFalse(session.syncAgentTitle("Giles call funnel"))
        XCTAssertEqual(session.name, "My own name")
        XCTAssertTrue(session.syncAgentTitle("Giles KPIs"))  // renamed again in Claude
        XCTAssertEqual(session.name, "Giles KPIs")
    }
}
