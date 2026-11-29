import AppKit
import Observation
import SwiftUI

/// Top-level coordinator: the persisted workspace plus the live terminals for each session.
@MainActor
@Observable
final class AppModel {
    let store: WorkspaceStore
    private(set) var terminals: [UUID: TerminalSession] = [:]

    // UI state
    var showQuickSwitcher = false
    var newSessionProjectID: UUID?
    var editingProject: ProjectDraft?
    var renamingSessionID: UUID?
    var showSaveSnapshot = false
    var pendingSnapshotRestore: WorkspaceSnapshot?
    var pendingCloseSessionID: UUID?
    var restoreSummary: RestoreSummary?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var scrollbackTimer: Timer?
    /// `/rename` titles read from Claude transcripts.
    @ObservationIgnored private let claudeTitles = ClaudeTitleCache()
    @ObservationIgnored private var didBoot = false
    /// zsh integration that records running commands and agent conversation IDs (nil = unsupported shell).
    @ObservationIgnored private(set) var integration: ShellIntegration?
    @ObservationIgnored private var tickCount = 0

    init(store: WorkspaceStore) {
        self.store = store
    }

    var selectedSessionID: UUID? {
        get { store.state.selectedSessionID }
        set {
            guard store.state.selectedSessionID != newValue else { return }
            store.state.selectedSessionID = newValue
            if let id = newValue { terminals[id]?.unread = false }
            updateDockBadge()
        }
    }

    var selectedSession: Session? { selectedSessionID.flatMap(store.session) }

    func terminal(for id: UUID) -> TerminalSession? { terminals[id] }

    // MARK: Boot / restore

    /// Recreates every session from the saved workspace (called once at launch).
    func bootIfNeeded() {
        guard !didBoot else { return }
        didBoot = true
        WeaveTerminalView.installInputMonitor()

        let existing = store.allSessionIDs
        store.persistence?.pruneScrollback(keeping: existing)
        setUpIntegration(keeping: existing)

        var summary = RestoreSummary()
        for (_, session) in store.orderedSessions {
            let action = startTerminal(for: session, reason: .restore)
            summary.record(action)
        }
        if summary.total > 0 { restoreSummary = summary }

        if selectedSessionID.map({ store.session($0) == nil }) ?? true {
            selectedSessionID = store.orderedSessions.first?.session.id
        }

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Periodic scrollback save so a forced restart or crash loses little.
        scrollbackTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveAllScrollback() }
        }
    }

    @discardableResult
    private func startTerminal(for session: Session, reason: StartReason) -> StartupAction {
        let settings = store.state.settings
        let terminal = terminals[session.id] ?? makeTerminal(id: session.id)
        let profile = store.profile(session.profileID)
        let action = RestorePlanner.plan(reason: reason, profile: profile, recovery: store.recoveryMode(for: session),
                                         context: resumeContext(for: session))
        var scrollback: String?
        if reason == .restore, settings.restoreScrollback {
            scrollback = store.persistence?.loadScrollback(for: session.id)
        }
        integration?.clearRunning(sessionID: session.id)
        terminal.start(directory: session.workingDirectory, profile: profile, action: action,
                       restoredScrollback: scrollback, integration: integration)
        return action
    }

    private func makeTerminal(id: UUID) -> TerminalSession {
        let s = store.state.settings
        let terminal = TerminalSession(id: id, fontName: s.fontName, fontSize: s.fontSize, scrollback: s.scrollbackLines)
        terminal.onDirectoryChange = { [weak self] dir in
            self?.store.updateSession(id) { $0.workingDirectory = dir }
        }
        terminal.onAttention = { [weak self] in
            guard let self else { return }
            if self.selectedSessionID == id && NSApp.isActive {
                self.terminals[id]?.unread = false
            }
            self.updateDockBadge()
            if self.store.state.settings.dockBadge && !NSApp.isActive {
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
        terminals[id] = terminal
        return terminal
    }

    private func tick() {
        let selected = selectedSessionID
        let appActive = NSApp.isActive
        for (id, terminal) in terminals {
            terminal.tick(isSelected: id == selected && appActive)
        }
        updateDockBadge()
        tickCount += 1
        if tickCount % 4 == 0 { syncAgentState() }
    }

    var unreadCount: Int { terminals.values.filter(\.unread).count }

    private func updateDockBadge() {
        let count = store.state.settings.dockBadge ? unreadCount : 0
        let label = count > 0 ? "\(count)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    // MARK: Projects

    func createProject(from draft: ProjectDraft) {
        if let id = draft.id {
            store.updateProject(id) { p in
                p.name = draft.name.trimmed.isEmpty ? p.name : draft.name.trimmed
                p.rootPath = draft.rootPath
                p.color = draft.color
                p.icon = draft.icon
            }
        } else {
            let project = store.addProject(name: draft.name, rootPath: draft.rootPath, color: draft.color, icon: draft.icon)
            newSessionProjectID = project.id
        }
    }

    func archiveProject(_ id: UUID, archived: Bool) {
        if archived, let project = store.project(id) {
            for s in project.sessions { closeTerminal(s.id, keepScrollback: true) }
        }
        store.updateProject(id) { $0.archived = archived }
        if archived, let sel = selectedSessionID, store.project(id)?.sessions.contains(where: { $0.id == sel }) == true {
            selectedSessionID = store.orderedSessions.first?.session.id
        }
        if !archived, let project = store.project(id) {
            for s in project.orderedSessions { startTerminal(for: s, reason: .restore) }
        }
    }

    func deleteProject(_ id: UUID) {
        guard let project = store.project(id) else { return }
        for s in project.sessions { closeTerminal(s.id, keepScrollback: false) }
        store.removeProject(id)
        if let sel = selectedSessionID, store.session(sel) == nil {
            selectedSessionID = store.orderedSessions.first?.session.id
        }
    }

    // MARK: Sessions

    func createSession(in projectID: UUID, name: String, profileID: UUID?, directory: String?,
                       note: String, recovery: RecoveryOverride) {
        guard let session = store.addSession(to: projectID, name: name, profileID: profileID,
                                             workingDirectory: directory, note: note, recovery: recovery) else { return }
        startTerminal(for: session, reason: .new)
        selectedSessionID = session.id
    }

    func duplicateSession(_ id: UUID) {
        guard let s = store.session(id), let project = store.projectContaining(session: id) else { return }
        createSession(in: project.id, name: s.name + " copy", profileID: s.profileID,
                      directory: s.workingDirectory, note: s.note, recovery: s.recovery)
    }

    func restartSession(_ id: UUID, resume: Bool = false) {
        syncAgentState()
        guard let session = store.session(id) else { return }
        let profile = store.profile(session.profileID)
        let action = RestorePlanner.plan(reason: resume ? .resume : .restart, profile: profile,
                                         recovery: store.recoveryMode(for: session), context: resumeContext(for: session))
        if let terminal = terminals[id] {
            integration?.clearRunning(sessionID: id)
            terminal.restart(directory: session.workingDirectory, profile: profile, action: action, integration: integration)
        } else {
            startTerminal(for: session, reason: resume ? .resume : .restart)
        }
    }

    func closeSession(_ id: UUID) {
        closeTerminal(id, keepScrollback: false)
        integration?.forget(sessionID: id)
        store.removeSession(id)
    }

    private func closeTerminal(_ id: UUID, keepScrollback: Bool) {
        if let terminal = terminals[id] {
            if keepScrollback { store.persistence?.saveScrollback(terminal.scrollbackText(), for: id) }
            terminal.terminate()
            terminal.view.removeFromSuperview()
        }
        terminals[id] = nil
        if !keepScrollback { store.persistence?.deleteScrollback(for: id) }
    }

    /// Whether closing the session would kill a running program.
    func sessionHasRunningJob(_ id: UUID) -> Bool {
        guard let t = terminals[id] else { return false }
        return t.foregroundName != nil && !t.status.isExited
    }

    func selectSession(atIndex index: Int) {
        let all = store.orderedSessions
        guard all.indices.contains(index) else { return }
        selectedSessionID = all[index].session.id
    }

    func selectAdjacentSession(_ offset: Int) {
        let all = store.orderedSessions.map(\.session.id)
        guard !all.isEmpty else { return }
        let current = selectedSessionID.flatMap { all.firstIndex(of: $0) } ?? 0
        selectedSessionID = all[(current + offset + all.count) % all.count]
    }

    // MARK: Agent tracking

    private func setUpIntegration(keeping ids: Set<UUID>) {
        guard let dir = store.persistence?.directory, ShellIntegration.supports(shell: ProcessInspector.loginShell) else { return }
        let integration = ShellIntegration(dataDirectory: dir)
        do {
            try integration.install()
        } catch {
            NSLog("TerminalWeave: shell integration unavailable: \(error)")
            return
        }
        self.integration = integration
        // Pick up conversation IDs reported after the last save (e.g. the app crashed). Running-command
        // files are ignored here: shells being hung up at quit may have cleared them after the final save.
        syncAgentState(includeRunning: false)
        integration.prune(keeping: ids)
    }

    /// Copies what the shell hooks recorded into the saved sessions.
    func syncAgentState(includeRunning: Bool = true) {
        guard let integration else { return }
        for id in store.allSessionIDs {
            guard let session = store.session(id) else { continue }
            let seen = integration.observe(sessionID: id)
            var running = session.lastRunning
            if includeRunning, let state = seen.runningState { running = state.command }
            let conversation = seen.conversation ?? session.conversation
            var titled = session
            if let conversation, conversation.kind == .claude {
                titled.syncAgentTitle(claudeTitles.title(conversationID: conversation.id, hint: seen.transcriptPath))
            }
            if running != session.lastRunning || conversation != session.conversation || titled.name != session.name
                || titled.agentTitle != session.agentTitle {
                store.updateSession(id) {
                    $0.lastRunning = running
                    $0.conversation = conversation
                    $0.name = titled.name
                    $0.agentTitle = titled.agentTitle
                }
            }
        }
    }

    /// A readable name for what's running in a session. Claude retitles its process to its version
    /// ("2.1.332"), so a bare version number is replaced by the agent's name.
    func activityName(for session: Session) -> String? {
        guard let name = terminal(for: session.id)?.foregroundName else { return nil }
        guard Self.isVersionLike(name) else { return name }
        if let command = session.lastRunning?.command, let kind = AgentInvocation.parse(command)?.kind {
            return kind.displayName
        }
        if let kind = session.conversation?.kind { return kind.displayName }
        if let profile = store.profile(session.profileID), profile.id != AgentProfile.plainShellID { return profile.name }
        return name
    }

    static func isVersionLike(_ name: String) -> Bool {
        name.range(of: #"^v?\d+(\.\d+)+$"#, options: .regularExpression) != nil
    }

    private func resumeContext(for session: Session) -> ResumeContext {
        ResumeContext(running: session.lastRunning, conversation: session.conversation)
    }

    // MARK: Snapshots

    func restoreSnapshot(_ snapshot: WorkspaceSnapshot) {
        saveAllScrollback()
        for id in Array(terminals.keys) {
            let archived = store.projectContaining(session: id)?.archived ?? false
            if !archived { closeTerminal(id, keepScrollback: false) }
        }
        let newIDs = store.applySnapshot(snapshot.id)
        var summary = RestoreSummary()
        for id in newIDs {
            if let s = store.session(id) { summary.record(startTerminal(for: s, reason: .snapshot)) }
        }
        summary.snapshotName = snapshot.name
        restoreSummary = summary
    }

    // MARK: Settings

    func applyFontSettings() {
        let s = store.state.settings
        let font = TerminalTheme.font(name: s.fontName, size: s.fontSize)
        for t in terminals.values { t.view.font = font }
    }

    func adjustFontSize(_ delta: Double) {
        if delta == 0 {
            store.state.settings.fontSize = AppSettings().fontSize
        } else {
            store.state.settings.fontSize = min(max(store.state.settings.fontSize + delta, 8), 36)
        }
        applyFontSettings()
    }

    // MARK: Termination

    func saveAllScrollback() {
        guard let persistence = store.persistence else { return }
        for (id, terminal) in terminals {
            let text = terminal.scrollbackText()
            if !text.isEmpty { persistence.saveScrollback(text, for: id) }
        }
    }

    func prepareForTermination() {
        timer?.invalidate()
        scrollbackTimer?.invalidate()
        syncAgentState()
        saveAllScrollback()
        store.saveNow()
        for t in terminals.values { t.terminate() }
    }
}

/// Editable copy of a project used by the project sheet.
struct ProjectDraft: Identifiable {
    var id: UUID?
    var name: String = ""
    var rootPath: String = NSHomeDirectory()
    var color: TagColor? = .blue
    var icon: String? = "folder"

    init() {}

    init(project: Project) {
        id = project.id
        name = project.name
        rootPath = project.rootPath
        color = project.color
        icon = project.icon
    }
}

/// What happened when sessions were restored, shown as a dismissible banner.
struct RestoreSummary: Equatable {
    var autoRun = 0
    var staged = 0
    var shellOnly = 0
    var safetyHeld = 0
    var snapshotName: String?

    var total: Int { autoRun + staged + shellOnly }

    mutating func record(_ action: StartupAction) {
        if action.command == nil { shellOnly += 1 }
        else if action.execute { autoRun += 1 }
        else { staged += 1 }
        if action.safetyNote != nil { safetyHeld += 1 }
    }

    var message: String {
        var parts: [String] = []
        if autoRun > 0 { parts.append("\(autoRun) auto-resumed") }
        if staged > 0 { parts.append("\(staged) staged — press Return to resume") }
        if shellOnly > 0 { parts.append("\(shellOnly) plain shell\(shellOnly == 1 ? "" : "s")") }
        let head = snapshotName.map { "Restored snapshot “\($0)”: " } ?? "Restored \(total) session\(total == 1 ? "" : "s"): "
        var text = head + parts.joined(separator: ", ")
        if safetyHeld > 0 { text += ". \(safetyHeld) need\(safetyHeld == 1 ? "s" : "") a look before running — see the note in \(safetyHeld == 1 ? "that session" : "those sessions")." }
        return text
    }
}
