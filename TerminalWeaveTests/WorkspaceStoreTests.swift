import XCTest
@testable import TerminalWeave

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-tests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testProjectAndSessionLifecycle() {
        let store = WorkspaceStore(persistence: nil)
        let p = store.addProject(name: "ABC-Backend", rootPath: "/tmp/abc")
        let profile = store.state.profiles[1]
        let s = store.addSession(to: p.id, name: "", profileID: profile.id)
        XCTAssertEqual(s?.name, profile.name, "empty name falls back to profile name")
        XCTAssertEqual(s?.workingDirectory, "/tmp/abc", "defaults to project root")

        store.updateSession(s!.id) { $0.note = "Refactoring auth middleware" }
        XCTAssertEqual(store.session(s!.id)?.note, "Refactoring auth middleware")

        store.removeSession(s!.id)
        XCTAssertNil(store.session(s!.id))
    }

    func testOrderedSessionsSkipArchivedAndPutPinnedFirst() {
        let store = WorkspaceStore(persistence: nil)
        let a = store.addProject(name: "A", rootPath: "/a")
        let b = store.addProject(name: "B", rootPath: "/b")
        let a1 = store.addSession(to: a.id, name: "a1", profileID: nil)!
        let a2 = store.addSession(to: a.id, name: "a2", profileID: nil)!
        _ = store.addSession(to: b.id, name: "b1", profileID: nil)
        store.updateSession(a2.id) { $0.pinned = true }
        store.updateProject(b.id) { $0.archived = true }

        XCTAssertEqual(store.orderedSessions.map(\.session.name), ["a2", "a1"])
        XCTAssertEqual(store.orderedSessions.first?.session.id, a2.id)
        _ = a1
    }

    func testMoveProject() {
        let store = WorkspaceStore(persistence: nil)
        let a = store.addProject(name: "A", rootPath: "/a")
        _ = store.addProject(name: "B", rootPath: "/b")
        store.moveProject(a.id, by: 1)
        XCTAssertEqual(store.activeProjects.map(\.name), ["B", "A"])
        store.moveProject(a.id, by: 1) // already last: no-op
        XCTAssertEqual(store.activeProjects.map(\.name), ["B", "A"])
    }

    func testRemovingProfileClearsSessionReferences() {
        let store = WorkspaceStore(persistence: nil)
        let p = store.addProject(name: "A", rootPath: "/a")
        let profile = store.state.profiles[1]
        let s = store.addSession(to: p.id, name: "x", profileID: profile.id)!
        store.removeProfile(profile.id)
        XCTAssertNil(store.session(s.id)?.profileID)
    }

    func testSnapshotRoundTripCreatesFreshIDs() {
        let store = WorkspaceStore(persistence: nil)
        let p = store.addProject(name: "Client ABC", rootPath: "/abc", color: .orange)
        let s = store.addSession(to: p.id, name: "Claude Agent", profileID: store.state.profiles[1].id, note: "goal")!
        let snap = store.saveSnapshot(named: "Morning Sprint")

        store.removeProject(p.id)
        XCTAssertTrue(store.activeProjects.isEmpty)

        let ids = store.applySnapshot(snap.id)
        XCTAssertEqual(ids.count, 1)
        XCTAssertNotEqual(ids.first, s.id, "restored sessions get new IDs")
        let restored = store.session(ids[0])
        XCTAssertEqual(restored?.name, "Claude Agent")
        XCTAssertEqual(restored?.note, "goal")
        XCTAssertEqual(store.activeProjects.first?.color, .orange)
        XCTAssertEqual(store.state.selectedSessionID, ids[0])
    }

    func testPersistenceRoundTrip() throws {
        let persistence = Persistence(directory: tempDir)
        let store = WorkspaceStore(persistence: persistence)
        let p = store.addProject(name: "XYZ-Frontend", rootPath: "/xyz", color: .green, icon: "globe")
        let s = store.addSession(to: p.id, name: "Codex Review", profileID: store.state.profiles[2].id,
                                 note: "Review PR", recovery: .autoResume)!
        store.state.selectedSessionID = s.id
        store.state.settings.defaultRecovery = .autoResume
        store.saveNow()

        let reloaded = WorkspaceStore(persistence: persistence)
        XCTAssertEqual(reloaded.state.projects, store.state.projects)
        XCTAssertEqual(reloaded.state.selectedSessionID, s.id)
        XCTAssertEqual(reloaded.state.settings.defaultRecovery, .autoResume)
        XCTAssertEqual(reloaded.session(s.id)?.recovery, .autoResume)
    }

    func testCorruptStateFallsBackToBackup() throws {
        let persistence = Persistence(directory: tempDir)
        let store = WorkspaceStore(persistence: persistence)
        store.addProject(name: "First", rootPath: "/1")
        store.saveNow()
        store.addProject(name: "Second", rootPath: "/2")
        store.saveNow() // previous good file becomes the backup

        try Data("{ not json".utf8).write(to: persistence.stateURL)
        let reloaded = WorkspaceStore(persistence: persistence)
        XCTAssertEqual(reloaded.state.projects.map(\.name), ["First"])
    }

    func testDecodingToleratesMissingFields() throws {
        let json = #"{"projects": [], "settings": {"fontSize": 15}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let state = try decoder.decode(WorkspaceState.self, from: Data(json.utf8))
        XCTAssertEqual(state.settings.fontSize, 15)
        XCTAssertEqual(state.settings.defaultRecovery, AppSettings().defaultRecovery)
        XCTAssertFalse(state.profiles.isEmpty, "default profiles are provided")
    }

    func testScrollbackPersistenceAndPruning() {
        let persistence = Persistence(directory: tempDir)
        let keep = UUID(), drop = UUID()
        persistence.saveScrollback("hello", for: keep)
        persistence.saveScrollback("bye", for: drop)
        persistence.pruneScrollback(keeping: [keep])
        XCTAssertEqual(persistence.loadScrollback(for: keep), "hello")
        XCTAssertNil(persistence.loadScrollback(for: drop))
    }
}

final class ShellEnvironmentTests: XCTestCase {
    func testEnvironmentSetsTerminalVariablesAndProfileOverrides() {
        let profile = AgentProfile(name: "ABC", badge: "ABC",
                                   environment: [EnvVar(key: "CLAUDE_CONFIG_DIR", value: "~/.claude-abc"),
                                                 EnvVar(key: " ", value: "ignored")])
        let id = UUID()
        let env = ShellEnvironment.build(sessionID: id, profile: profile,
                                         base: ["PATH": "/usr/bin", "XPC_SERVICE_NAME": "x", "HOME": "/Users/me"])
        XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertEqual(env["COLORTERM"], "truecolor")
        XCTAssertEqual(env["TERMINALWEAVE_SESSION_ID"], id.uuidString)
        XCTAssertEqual(env["CLAUDE_CONFIG_DIR"], NSHomeDirectory() + "/.claude-abc")
        XCTAssertNil(env["XPC_SERVICE_NAME"], "launchd/XPC variables must not leak into shells")
        XCTAssertNil(env[" "])
        XCTAssertEqual(env["PATH"], "/usr/bin")
    }

    func testLoginExecName() {
        XCTAssertEqual(ShellEnvironment.loginExecName(for: "/bin/zsh"), "-zsh")
        XCTAssertEqual(ShellEnvironment.loginExecName(for: "/opt/homebrew/bin/fish"), "-fish")
    }
}
