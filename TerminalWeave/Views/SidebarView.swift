import AppKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var showArchived = false

    var body: some View {
        @Bindable var model = model
        let store = model.store

        List(selection: $model.selectedSessionID) {
            ForEach(store.activeProjects) { project in
                ProjectSection(project: project)
            }
            .onMove { model.store.moveProjects(from: $0, to: $1) }

            if !store.archivedProjects.isEmpty {
                Section(isExpanded: $showArchived) {
                    ForEach(store.archivedProjects) { project in
                        HStack {
                            ProjectLabel(project: project)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Restore") { model.archiveProject(project.id, archived: false) }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                        }
                        .contextMenu {
                            Button("Unarchive") { model.archiveProject(project.id, archived: false) }
                            Divider()
                            Button("Delete Project", role: .destructive) { model.deleteProject(project.id) }
                        }
                        .selectionDisabled()
                    }
                } header: {
                    Text("Archived (\(store.archivedProjects.count))")
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if store.activeProjects.isEmpty {
                ContentUnavailableView {
                    Label("No Projects", systemImage: "square.stack.3d.up")
                } description: {
                    Text("Create a project to group your agent sessions.")
                } actions: {
                    Button("New Project…") { model.editingProject = ProjectDraft() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            SidebarFooter()
        }
    }
}

private struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.editingProject = ProjectDraft()
            } label: {
                Label("New Project", systemImage: "folder.badge.plus")
            }
            .help("New Project (⇧⌘N)")

            Spacer()

            Menu {
                Button("Save Snapshot…") { model.showSaveSnapshot = true }
                if !model.store.state.snapshots.isEmpty {
                    Divider()
                    Section("Restore") {
                        ForEach(model.store.state.snapshots) { snap in
                            Button(snap.name) { model.pendingSnapshotRestore = snap }
                        }
                    }
                }
            } label: {
                Label("Snapshots", systemImage: "camera.on.rectangle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Workspace snapshots")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

struct ProjectLabel: View {
    let project: Project

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: project.icon ?? "folder")
                .foregroundStyle(project.color?.color ?? .secondary)
                .frame(width: 16)
            Text(project.name)
                .lineLimit(1)
        }
    }
}

private struct ProjectSection: View {
    @Environment(AppModel.self) private var model
    let project: Project

    @State private var hovering = false

    var body: some View {
        // A plain Section (no isExpanded binding) so macOS doesn't add its own hover-only chevron
        // on the right; the header below draws a Finder-style disclosure arrow on the left instead.
        Section {
            if project.isExpanded {
                ForEach(project.orderedSessions) { session in
                    SessionRow(session: session)
                        .tag(session.id)
                }
                .onMove { model.store.moveSessions(in: project.id, from: $0, to: $1) }

                if project.sessions.isEmpty {
                    Button {
                        model.newSessionProjectID = project.id
                    } label: {
                        Label("New Session", systemImage: "plus")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .selectionDisabled()
                }
            }
        } header: {
            HStack(spacing: 6) {
                Button(action: toggle) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(project.isExpanded ? 90 : 0))
                            .frame(width: 10)
                        ProjectLabel(project: project)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(project.isExpanded ? "Collapse \(project.name)" : "Expand \(project.name)")

                let attention = project.sessions.filter { model.terminal(for: $0.id)?.unread == true }.count
                if attention > 0 && !project.isExpanded {
                    Text("\(attention)")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.accentColor, in: Capsule())
                        .foregroundStyle(.white)
                }
                Button {
                    model.newSessionProjectID = project.id
                } label: {
                    Label("Session", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.primary.opacity(hovering ? 0.12 : 0.06), in: Capsule())
                        .foregroundStyle(hovering ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .help("New session in \(project.name)")
            }
            .onHover { hovering = $0 }
            .contextMenu { ProjectMenu(project: project) }
        }
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.15)) {
            model.store.updateProject(project.id) { $0.isExpanded.toggle() }
        }
    }
}

struct ProjectMenu: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        Button("New Session…") { model.newSessionProjectID = project.id }
        Button("Edit Project…") { model.editingProject = ProjectDraft(project: project) }
        Button("Reveal in Finder") {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.rootPath.expandingTilde)
        }
        Divider()
        Button("Move Up") { model.store.moveProject(project.id, by: -1) }
        Button("Move Down") { model.store.moveProject(project.id, by: 1) }
        Divider()
        Button("Archive Project") { model.archiveProject(project.id, archived: true) }
    }
}

private struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        let terminal = model.terminal(for: session.id)
        let profile = model.store.profile(session.profileID)
        let status = terminal?.status ?? .exited(nil)

        HStack(alignment: .top, spacing: 7) {
            StatusDot(status: status)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if session.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                    }
                    Text(session.name)
                        .lineLimit(1)
                        .fontWeight(terminal?.unread == true ? .semibold : .regular)
                    if let profile, profile.id != AgentProfile.plainShellID {
                        ProfileBadge(profile: profile)
                    }
                }
                if !session.note.isEmpty {
                    Text(session.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if status == .waiting || status == .active, let name = terminal?.foregroundName {
                    Text("\(name) · \(status.label.lowercased())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if terminal?.unread == true {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .padding(.top, 5)
                    .help("New activity")
            }
        }
        .padding(.vertical, 1)
        .contextMenu { SessionMenu(session: session) }
    }
}

struct SessionMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        Button("Rename…") { model.renamingSessionID = session.id }
        Button(session.pinned ? "Unpin" : "Pin to Top") {
            model.store.updateSession(session.id) { $0.pinned.toggle() }
        }
        Divider()
        Button("Resume Agent") { model.restartSession(session.id, resume: true) }
        Button("Restart Session") { model.restartSession(session.id) }
        Button("Duplicate Session") { model.duplicateSession(session.id) }
        Divider()
        Picker("After Restart", selection: Binding(
            get: { session.recovery },
            set: { value in model.store.updateSession(session.id) { $0.recovery = value } }
        )) {
            ForEach(RecoveryOverride.allCases) { Text($0.title).tag($0) }
        }
        Menu("Agent Profile") {
            ForEach(model.store.state.profiles) { profile in
                Button {
                    model.store.updateSession(session.id) { $0.profileID = profile.id }
                } label: {
                    if session.profileID == profile.id { Label(profile.name, systemImage: "checkmark") }
                    else { Text(profile.name) }
                }
            }
        }
        Divider()
        Button("Close Session…", role: .destructive) { model.pendingCloseSessionID = session.id }
    }
}
