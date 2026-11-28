import Foundation
import Observation

/// Owns the persisted workspace and saves it (debounced) whenever it changes.
@MainActor
@Observable
final class WorkspaceStore {
    var state: WorkspaceState {
        didSet { if state != oldValue { scheduleSave() } }
    }

    @ObservationIgnored let persistence: Persistence?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var saveDelay: Duration = .milliseconds(400)

    /// - Parameter persistence: nil keeps everything in memory (used by tests and previews).
    init(persistence: Persistence?, initial: WorkspaceState? = nil) {
        self.persistence = persistence
        self.state = initial ?? persistence?.load() ?? WorkspaceState()
    }

    // MARK: Saving

    private func scheduleSave() {
        guard persistence != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard let persistence else { return }
        saveTask?.cancel()
        var snapshot = state
        snapshot.lastSavedAt = Date()
        do {
            try persistence.save(snapshot)
        } catch {
            NSLog("TerminalWeave: failed to save workspace: \(error)")
        }
    }

    // MARK: Lookup

    var activeProjects: [Project] { state.projects.filter { !$0.archived } }
    var archivedProjects: [Project] { state.projects.filter(\.archived) }

    /// All sessions in active projects, in sidebar order (used for Cmd+1…9 and the quick switcher).
    var orderedSessions: [(project: Project, session: Session)] {
        activeProjects.flatMap { p in p.orderedSessions.map { (p, $0) } }
    }

    var allSessionIDs: Set<UUID> {
        Set(state.projects.flatMap { $0.sessions.map(\.id) })
    }

    func project(_ id: UUID) -> Project? { state.projects.first { $0.id == id } }

    func session(_ id: UUID) -> Session? {
        for p in state.projects { if let s = p.sessions.first(where: { $0.id == id }) { return s } }
        return nil
    }

    func projectContaining(session id: UUID) -> Project? {
        state.projects.first { $0.sessions.contains { $0.id == id } }
    }

    func profile(_ id: UUID?) -> AgentProfile? {
        guard let id else { return nil }
        return state.profiles.first { $0.id == id }
    }

    func recoveryMode(for session: Session) -> RecoveryMode {
        session.recovery.resolved(global: state.settings.defaultRecovery)
    }

    // MARK: Projects

    @discardableResult
    func addProject(name: String, rootPath: String, color: TagColor? = nil, icon: String? = nil) -> Project {
        let project = Project(name: name.trimmed.isEmpty ? "Untitled" : name.trimmed,
                              rootPath: rootPath, color: color, icon: icon)
        state.projects.append(project)
        return project
    }

    func updateProject(_ id: UUID, _ change: (inout Project) -> Void) {
        guard let i = state.projects.firstIndex(where: { $0.id == id }) else { return }
        change(&state.projects[i])
    }

    func removeProject(_ id: UUID) {
        state.projects.removeAll { $0.id == id }
    }

    /// Moves a project up (-1) or down (+1) among the non-archived projects.
    func moveProject(_ id: UUID, by offset: Int) {
        let active = state.projects.indices.filter { !state.projects[$0].archived }
        guard let pos = active.firstIndex(where: { state.projects[$0].id == id }) else { return }
        let target = pos + offset
        guard active.indices.contains(target) else { return }
        state.projects.swapAt(active[pos], active[target])
    }

    func moveProjects(from source: IndexSet, to destination: Int) {
        var active = activeProjects
        active.move(fromOffsets: source, toOffset: destination)
        state.projects = active + archivedProjects
    }

    // MARK: Sessions

    @discardableResult
    func addSession(to projectID: UUID, name: String, profileID: UUID?, workingDirectory: String? = nil,
                    note: String = "", recovery: RecoveryOverride = .inherit) -> Session? {
        guard let i = state.projects.firstIndex(where: { $0.id == projectID }) else { return nil }
        let dir = (workingDirectory?.trimmed).flatMap { $0.isEmpty ? nil : $0 } ?? state.projects[i].rootPath
        let fallbackName = profile(profileID)?.name ?? "Shell"
        let session = Session(name: name.trimmed.isEmpty ? fallbackName : name.trimmed,
                              profileID: profileID, workingDirectory: dir,
                              note: note.trimmed, recovery: recovery)
        state.projects[i].sessions.append(session)
        state.projects[i].isExpanded = true
        return session
    }

    func updateSession(_ id: UUID, _ change: (inout Session) -> Void) {
        for p in state.projects.indices {
            if let s = state.projects[p].sessions.firstIndex(where: { $0.id == id }) {
                var copy = state.projects[p].sessions[s]
                change(&copy)
                if copy != state.projects[p].sessions[s] { state.projects[p].sessions[s] = copy }
                return
            }
        }
    }

    func removeSession(_ id: UUID) {
        for p in state.projects.indices {
            state.projects[p].sessions.removeAll { $0.id == id }
        }
        if state.selectedSessionID == id { state.selectedSessionID = orderedSessions.first?.session.id }
    }

    func moveSessions(in projectID: UUID, from source: IndexSet, to destination: Int) {
        guard let i = state.projects.firstIndex(where: { $0.id == projectID }) else { return }
        // Moves operate on the displayed order (pinned first); persist that order.
        var ordered = state.projects[i].orderedSessions
        ordered.move(fromOffsets: source, toOffset: destination)
        state.projects[i].sessions = ordered
    }

    // MARK: Profiles

    func upsertProfile(_ profile: AgentProfile) {
        if let i = state.profiles.firstIndex(where: { $0.id == profile.id }) {
            state.profiles[i] = profile
        } else {
            state.profiles.append(profile)
        }
    }

    func removeProfile(_ id: UUID) {
        state.profiles.removeAll { $0.id == id }
        for p in state.projects.indices {
            for s in state.projects[p].sessions.indices where state.projects[p].sessions[s].profileID == id {
                state.projects[p].sessions[s].profileID = nil
            }
        }
    }

    // MARK: Snapshots

    @discardableResult
    func saveSnapshot(named name: String) -> WorkspaceSnapshot {
        let snap = WorkspaceSnapshot(name: name.trimmed.isEmpty ? "Snapshot" : name.trimmed,
                                     projects: activeProjects)
        state.snapshots.append(snap)
        return snap
    }

    func deleteSnapshot(_ id: UUID) {
        state.snapshots.removeAll { $0.id == id }
    }

    /// Replaces the active projects with fresh copies of the snapshot's projects (new IDs, so
    /// restored sessions never collide with old scrollback). Archived projects are kept.
    /// Returns the new session IDs.
    @discardableResult
    func applySnapshot(_ id: UUID) -> [UUID] {
        guard let snap = state.snapshots.first(where: { $0.id == id }) else { return [] }
        var newIDs: [UUID] = []
        let fresh: [Project] = snap.projects.map { original in
            var p = original
            p.id = UUID()
            p.archived = false
            p.sessions = original.sessions.map { s in
                var copy = s
                copy.id = UUID()
                copy.createdAt = .nowRounded
                newIDs.append(copy.id)
                return copy
            }
            return p
        }
        state.projects = fresh + archivedProjects
        state.selectedSessionID = orderedSessions.first?.session.id
        return newIDs
    }
}
