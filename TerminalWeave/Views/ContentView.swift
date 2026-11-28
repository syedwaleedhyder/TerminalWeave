import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 400)
        } detail: {
            VStack(spacing: 0) {
                if let summary = model.restoreSummary {
                    RestoreBanner(summary: summary) { model.restoreSummary = nil }
                }
                if let id = model.selectedSessionID, let session = model.store.session(id),
                   let terminal = model.terminal(for: id) {
                    SessionDetailView(session: session, terminal: terminal)
                        .id(id)
                } else {
                    EmptyDetail()
                }
            }
        }
        .overlay {
            if model.showQuickSwitcher {
                QuickSwitcher()
            }
        }
        .sheet(item: $model.editingProject) { draft in
            ProjectSheet(draft: draft)
        }
        .sheet(item: Binding(
            get: { model.newSessionProjectID.map(IdentifiedID.init) },
            set: { model.newSessionProjectID = $0?.id }
        )) { item in
            NewSessionSheet(projectID: item.id)
        }
        .sheet(item: Binding(
            get: { model.renamingSessionID.map(IdentifiedID.init) },
            set: { model.renamingSessionID = $0?.id }
        )) { item in
            RenameSessionSheet(sessionID: item.id)
        }
        .sheet(isPresented: $model.showSaveSnapshot) {
            SaveSnapshotSheet()
        }
        .alert("Restore “\(model.pendingSnapshotRestore?.name ?? "")”?",
               isPresented: Binding(get: { model.pendingSnapshotRestore != nil },
                                    set: { if !$0 { model.pendingSnapshotRestore = nil } })) {
            Button("Restore", role: .destructive) {
                if let snap = model.pendingSnapshotRestore { model.restoreSnapshot(snap) }
                model.pendingSnapshotRestore = nil
            }
            Button("Cancel", role: .cancel) { model.pendingSnapshotRestore = nil }
        } message: {
            Text("Your current projects and sessions are replaced by the snapshot. Running sessions are closed. Archived projects are kept.")
        }
        .alert(closeTitle,
               isPresented: Binding(get: { model.pendingCloseSessionID != nil },
                                    set: { if !$0 { model.pendingCloseSessionID = nil } })) {
            Button("Close Session", role: .destructive) {
                if let id = model.pendingCloseSessionID { model.closeSession(id) }
                model.pendingCloseSessionID = nil
            }
            Button("Cancel", role: .cancel) { model.pendingCloseSessionID = nil }
        } message: {
            if let id = model.pendingCloseSessionID, model.sessionHasRunningJob(id) {
                Text("“\(model.terminal(for: id)?.foregroundName ?? "A program")” is still running and will be terminated.")
            } else {
                Text("The shell is closed and the session is removed from the project.")
            }
        }
    }

    private var closeTitle: String {
        let name = model.pendingCloseSessionID.flatMap(model.store.session)?.name ?? "session"
        return "Close “\(name)”?"
    }
}

struct IdentifiedID: Identifiable {
    let id: UUID
}

private struct EmptyDetail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("TerminalWeave", systemImage: "terminal")
        } description: {
            if model.store.activeProjects.isEmpty {
                Text("Create a project, then add sessions running your agents — they come back automatically after a restart.")
            } else {
                Text("Select a session in the sidebar, or press ⌘K to switch.")
            }
        } actions: {
            if model.store.activeProjects.isEmpty {
                Button("New Project…") { model.editingProject = ProjectDraft() }
                    .buttonStyle(.borderedProminent)
            } else if let first = model.store.activeProjects.first {
                Button("New Session…") { model.newSessionProjectID = first.id }
            }
        }
    }
}

private struct RestoreBanner: View {
    let summary: RestoreSummary
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text(summary.message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button("Dismiss", action: dismiss)
                .buttonStyle(.borderless)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
        .task {
            try? await Task.sleep(for: .seconds(20))
            dismiss()
        }
    }
}
