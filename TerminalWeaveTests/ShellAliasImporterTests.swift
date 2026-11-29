import XCTest
@testable import TerminalWeave

final class ShellAliasImporterTests: XCTestCase {

    private let sample = """
    claude-T3='CLAUDE_CONFIG_DIR=~/.claude-T3 claude'
    claude-idp='CLAUDE_CONFIG_DIR=~/.claude-idp claude'
    claude-personal='CLAUDE_CONFIG_DIR=~/.claude-personal claude'
    ll='ls -la'
    claudette='echo hi'
    which-command=whence
    run-help=man
    """

    func testDetectsExampleClaudeAliases() {
        let aliases = ShellAliasImporter.parse(aliasOutput: sample)
        XCTAssertEqual(aliases.map(\.name), ["claude-T3", "claude-idp", "claude-personal"])
        XCTAssertEqual(aliases.first?.value, "CLAUDE_CONFIG_DIR=~/.claude-T3 claude")
        XCTAssertTrue(aliases.allSatisfy { $0.agent == .claude })
    }

    func testNonAgentAliasesIgnored() {
        let out = """
        ll='ls -la'
        claudette='echo hi'
        cl='claudette --x'
        notes='vim ~/claude/notes.md'
        gs=git status
        """
        XCTAssertTrue(ShellAliasImporter.parse(aliasOutput: out).isEmpty)
    }

    func testUnquotedAndQuotedValues() {
        let out = """
        cc=claude
        cx='codex --full-auto'
        alias work="CLAUDE_CONFIG_DIR=$HOME/.claude-work claude"
        """
        let aliases = ShellAliasImporter.parse(aliasOutput: out)
        XCTAssertEqual(aliases.map(\.name), ["cc", "cx", "work"])
        XCTAssertEqual(aliases[0].value, "claude")
        XCTAssertEqual(aliases[1].agent, .codex)
        XCTAssertEqual(aliases[2].value, "CLAUDE_CONFIG_DIR=$HOME/.claude-work claude")
    }

    func testSingleQuoteEscapes() {
        let out = #"claude-x='CLAUDE_CONFIG_DIR='\''/Users/me/My Claude'\'' claude --model opus'"#
        let aliases = ShellAliasImporter.parse(aliasOutput: out)
        XCTAssertEqual(aliases.count, 1)
        XCTAssertEqual(aliases[0].value, "CLAUDE_CONFIG_DIR='/Users/me/My Claude' claude --model opus")
        XCTAssertEqual(aliases[0].agent, .claude)
    }

    func testEscapedNonAgentAliasIgnored() {
        let out = #"say='echo '\''claude'\'''"#
        XCTAssertTrue(ShellAliasImporter.parse(aliasOutput: out).isEmpty)
    }

    func testCommandWordVariants() {
        XCTAssertEqual(ShellAliasImporter.agentInvoked(by: "/opt/homebrew/bin/claude --continue"), .claude)
        XCTAssertEqual(ShellAliasImporter.agentInvoked(by: "env A=1 B=2 codex"), .codex)
        XCTAssertEqual(ShellAliasImporter.agentInvoked(by: "command claude"), .claude)
        XCTAssertNil(ShellAliasImporter.agentInvoked(by: "echo claude"))
        XCTAssertNil(ShellAliasImporter.agentInvoked(by: "claudette"))
        XCTAssertNil(ShellAliasImporter.agentInvoked(by: "A=1"))
    }

    func testCodexAliases() {
        let out = """
        codex-work='CODEX_HOME=~/.codex-work codex'
        codex_personal=codex
        """
        let aliases = ShellAliasImporter.parse(aliasOutput: out)
        XCTAssertEqual(aliases.map(\.name), ["codex-work", "codex_personal"])
        XCTAssertTrue(aliases.allSatisfy { $0.agent == .codex })
    }

    func testProfileMappingClaude() {
        let aliases = ShellAliasImporter.parse(aliasOutput: sample)
        let profiles = ShellAliasImporter.profiles(for: aliases, existing: [])
        XCTAssertEqual(profiles.count, 3)
        XCTAssertEqual(profiles[0].name, "Claude · T3")
        XCTAssertEqual(profiles[0].badge, "T3")
        XCTAssertEqual(profiles[0].launchCommand, "claude-T3")
        XCTAssertEqual(profiles[0].resumeCommand, "claude-T3 --continue")
        XCTAssertTrue(profiles[0].environment.isEmpty)
        XCTAssertEqual(profiles[1].badge, "IDP")
        XCTAssertEqual(profiles[2].name, "Claude · personal")
        XCTAssertEqual(profiles[2].badge, "PERSON", "badge truncated to 6 chars")
        XCTAssertEqual(Set(profiles.map(\.color)).count, 3, "each profile gets a distinct color")
    }

    func testProfileMappingCodexAndFallbacks() {
        let codex = DetectedAlias(name: "codex-x", value: "codex", agent: .codex)
        let p = ShellAliasImporter.profile(for: codex, color: .teal)
        XCTAssertEqual(p.name, "Codex · x")
        XCTAssertEqual(p.badge, "X")
        XCTAssertEqual(p.launchCommand, "codex-x")
        XCTAssertEqual(p.resumeCommand, "codex-x resume --last")

        let bare = DetectedAlias(name: "codex2", value: "codex", agent: .codex)
        XCTAssertEqual(ShellAliasImporter.profile(for: bare, color: .teal).badge, "2")

        let other = DetectedAlias(name: "cc", value: "claude", agent: .claude)
        let q = ShellAliasImporter.profile(for: other, color: .orange)
        XCTAssertEqual(q.name, "Claude · cc")
        XCTAssertEqual(q.badge, "CC")
        XCTAssertEqual(q.resumeCommand, "cc --continue")

        let plain = DetectedAlias(name: "claude-", value: "claude", agent: .claude)
        let r = ShellAliasImporter.profile(for: plain, color: .orange)
        XCTAssertEqual(r.name, "Claude")
        XCTAssertEqual(r.badge, "CC")
    }

    func testSkipsExistingLaunchCommands() {
        let aliases = ShellAliasImporter.parse(aliasOutput: sample)
        var existing = AgentProfile.defaults
        existing.append(AgentProfile(name: "Mine", badge: "T3", color: .purple, launchCommand: "claude-T3"))
        let profiles = ShellAliasImporter.profiles(for: aliases, existing: existing)
        XCTAssertEqual(profiles.map(\.launchCommand), ["claude-idp", "claude-personal"])
        let used = Set(existing.map(\.color))
        XCTAssertTrue(profiles.allSatisfy { !used.contains($0.color) }, "avoids colors already in use")
    }

    func testDuplicateAliasLinesDeduplicated() {
        let out = "claude-a=claude\nclaude-a=claude\n"
        XCTAssertEqual(ShellAliasImporter.parse(aliasOutput: out).count, 1)
    }

    func testNonZshShellReturnsEmpty() async {
        let aliases = await ShellAliasImporter.loadAliases(shell: "/bin/bash", timeout: 1)
        XCTAssertTrue(aliases.isEmpty)
    }
}
