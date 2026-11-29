import SwiftUI

struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let terminal: TerminalSession

    @State private var noteDraft = ""
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if terminal.stagedCommand != nil || terminal.safetyNote != nil {
                stagedBar
            }
            TerminalContainer(terminal: terminal)
                .background(Color(nsColor: terminal.view.nativeBackgroundColor))
            if terminal.status.isExited {
                exitedBar
            }
        }
        .onAppear { noteDraft = session.note }
        .onChange(of: session.note) { _, new in if !noteFocused { noteDraft = new } }
        .navigationTitle(session.name)
        .navigationSubtitle(model.store.projectContaining(session: session.id)?.name ?? "")
    }

    private var header: some View {
        // One 12pt line: status and conversation are secondary facts, the note is the user's own
        // text, and the path is reference-only (tertiary). Monospace only for the literal ID and path.
        HStack(spacing: 10) {
            StatusDot(status: terminal.status)
            Text(terminal.status.label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize()
            if let profile = model.store.profile(session.profileID) {
                ProfileBadge(profile: profile, compact: false)
            }
            if let conversation = session.conversation {
                HStack(spacing: 4) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                    Text(conversation.kind.displayName)
                    Text(conversation.shortID).font(.system(size: 11, design: .monospaced))
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize()
                .help("Conversation \(conversation.id) — TerminalWeave resumes exactly this one after a restart.")
            }
            TextField("", text: $noteDraft, prompt: Text("Add a note or goal…").foregroundStyle(.tertiary))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($noteFocused)
                .onSubmit { commitNote(); TerminalActions.focusSelected(model: model) }
                .onChange(of: noteFocused) { _, focused in if !focused { commitNote() } }
            Spacer(minLength: 8)
            Text(session.workingDirectory.abbreviatingHome)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(session.workingDirectory)
            Menu {
                SessionMenu(session: session)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var stagedBar: some View {
        HStack(spacing: 8) {
            Image(systemName: terminal.safetyNote != nil ? "exclamationmark.shield.fill" : "return")
                .foregroundStyle(terminal.safetyNote != nil ? .orange : Color.accentColor)
            if let note = terminal.safetyNote {
                Text(note).font(.callout)
            } else if let hint = terminal.hint {
                Text(hint).font(.callout)
            } else {
                Text("Resume command is ready at the prompt — press Return to continue.")
                    .font(.callout)
            }
            Spacer()
            if terminal.stagedCommand != nil {
                Button("Run Now") {
                    terminal.type("", execute: true)
                    TerminalActions.focusSelected(model: model)
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((terminal.safetyNote != nil ? Color.orange : Color.accentColor).opacity(0.1))
    }

    private var exitedBar: some View {
        HStack {
            Image(systemName: "xmark.octagon").foregroundStyle(.secondary)
            Text("Shell exited.").font(.callout)
            Spacer()
            Button("Restart Shell") { model.restartSession(session.id) }
            if let profile = model.store.profile(session.profileID), !profile.resumeCommand.isEmpty || !profile.launchCommand.isEmpty {
                Button("Resume Agent") { model.restartSession(session.id, resume: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private func commitNote() {
        let value = noteDraft.trimmed
        if value != session.note { model.store.updateSession(session.id) { $0.note = value } }
    }
}
