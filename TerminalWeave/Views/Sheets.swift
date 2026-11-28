import SwiftUI

struct ProjectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ProjectDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.id == nil ? "New Project" : "Edit Project").font(.title3.bold())
            Form {
                TextField("Name", text: $draft.name, prompt: Text("ABC-Backend"))
                LabeledContent("Root Folder") {
                    DirectoryField(title: "Path", path: $draft.rootPath)
                }
                LabeledContent("Color") {
                    ColorPickerRow(selection: $draft.color)
                }
                LabeledContent("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 4), count: 8), spacing: 4) {
                        ForEach(ProjectIcons.all, id: \.self) { icon in
                            Button { draft.icon = icon } label: {
                                Image(systemName: icon)
                                    .frame(width: 24, height: 22)
                                    .background(draft.icon == icon ? Color.accentColor.opacity(0.25) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.id == nil ? "Create" : "Save") {
                    if draft.name.trimmed.isEmpty {
                        draft.name = (draft.rootPath as NSString).lastPathComponent
                    }
                    model.createProject(from: draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.rootPath.trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct NewSessionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let projectID: UUID

    @State private var name = ""
    @State private var profileID: UUID?
    @State private var directory = ""
    @State private var note = ""
    @State private var recovery: RecoveryOverride = .inherit
    @State private var nameEdited = false

    var body: some View {
        let profiles = model.store.state.profiles
        let project = model.store.project(projectID)

        VStack(alignment: .leading, spacing: 16) {
            Text("New Session in \(project?.name ?? "Project")").font(.title3.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("Agent Profile").font(.headline)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                        ForEach(profiles) { profile in
                            ProfileCard(profile: profile, selected: profileID == profile.id)
                                .onTapGesture { select(profile) }
                                .onTapGesture(count: 2) { select(profile); create() }
                        }
                    }
                }
                .frame(maxHeight: 180)
            }

            Form {
                TextField("Session Name", text: $name, prompt: Text("Claude Agent"))
                    .onChange(of: name) { _, _ in nameEdited = true }
                LabeledContent("Directory") {
                    DirectoryField(title: "Working directory", path: $directory)
                }
                TextField("Note", text: $note, prompt: Text("Refactoring auth middleware"))
                Picker("After Restart", selection: $recovery) {
                    ForEach(RecoveryOverride.allCases) { Text($0.title).tag($0) }
                }
            }
            .formStyle(.columns)

            HStack {
                Text("Opens your normal login shell, so all of your aliases work.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Session") { create() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            directory = project?.rootPath ?? NSHomeDirectory()
            if let first = profiles.first(where: { $0.id != AgentProfile.plainShellID }) ?? profiles.first {
                select(first)
            }
            nameEdited = false
        }
    }

    private func select(_ profile: AgentProfile) {
        profileID = profile.id
        if !nameEdited || name.isEmpty {
            name = profile.name
            DispatchQueue.main.async { nameEdited = false }
        }
    }

    private func create() {
        model.createSession(in: projectID, name: name, profileID: profileID, directory: directory,
                            note: note, recovery: recovery)
        dismiss()
    }
}

private struct ProfileCard: View {
    let profile: AgentProfile
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ProfileBadge(profile: profile)
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
            }
            Text(profile.name).font(.callout.weight(.medium)).lineLimit(1)
            Text(profile.launchCommand.isEmpty ? "Plain shell" : profile.launchCommand)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(selected ? 0.16 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
    }
}

struct RenameSessionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let sessionID: UUID
    @State private var name = ""
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Session").font(.title3.bold())
            Form {
                TextField("Name", text: $name)
                TextField("Note", text: $note, prompt: Text("What is this session working on?"))
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.store.updateSession(sessionID) { s in
                        if !name.trimmed.isEmpty { s.name = name.trimmed }
                        s.note = note.trimmed
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            let s = model.store.session(sessionID)
            name = s?.name ?? ""
            note = s?.note ?? ""
        }
    }
}

struct SaveSnapshotSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        let sessionCount = model.store.orderedSessions.count
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Workspace Snapshot").font(.title3.bold())
            Text("Saves \(model.store.activeProjects.count) project(s) and \(sessionCount) session(s) — names, directories, profiles and notes — so you can bring this layout back with one click.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Snapshot name", text: $name, prompt: Text("Morning Sprint"))
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.store.saveSnapshot(named: name)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(sessionCount == 0)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
