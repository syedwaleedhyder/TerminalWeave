import AppKit
import SwiftUI

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") { newSession() }
                .keyboardShortcut("t", modifiers: .command)
            Button("New Project…") { model.editingProject = ProjectDraft() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Close Session…") {
                if let id = model.selectedSessionID { model.pendingCloseSessionID = id }
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(model.selectedSessionID == nil)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find in Scrollback…") { TerminalActions.showFind(model: model) }
                .keyboardShortcut("f", modifiers: .command)
            Button("Find Next") { TerminalActions.find(model: model, tag: .next) }
                .keyboardShortcut("g", modifiers: .command)
            Button("Find Previous") { TerminalActions.find(model: model, tag: .previous) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }

        CommandGroup(after: .toolbar) {
            Button("Bigger Text") { model.adjustFontSize(1) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Smaller Text") { model.adjustFontSize(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { model.adjustFontSize(0) }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
        }

        CommandMenu("Session") {
            Button("Quick Switch…") { model.showQuickSwitcher = true }
                .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("Next Session") { model.selectAdjacentSession(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Session") { model.selectAdjacentSession(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Divider()
            ForEach(1..<10) { n in
                Button("Session \(n)") { model.selectSession(atIndex: n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
            }
            Divider()
            Button("Rename Session…") { model.renamingSessionID = model.selectedSessionID }
                .disabled(model.selectedSessionID == nil)
            Button("Resume Agent") {
                if let id = model.selectedSessionID { model.restartSession(id, resume: true) }
            }
            .disabled(model.selectedSessionID == nil)
            Button("Restart Session") {
                if let id = model.selectedSessionID { model.restartSession(id) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.selectedSessionID == nil)
        }

        CommandMenu("Workspace") {
            Button("Save Snapshot…") { model.showSaveSnapshot = true }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Menu("Restore Snapshot") {
                if model.store.state.snapshots.isEmpty {
                    Text("No snapshots yet")
                }
                ForEach(model.store.state.snapshots) { snap in
                    Button(snap.name) { model.pendingSnapshotRestore = snap }
                }
            }
            Menu("Delete Snapshot") {
                ForEach(model.store.state.snapshots) { snap in
                    Button(snap.name) { model.store.deleteSnapshot(snap.id) }
                }
            }
            .disabled(model.store.state.snapshots.isEmpty)
        }
    }

    private func newSession() {
        let projectID = model.selectedSessionID.flatMap { model.store.projectContaining(session: $0)?.id }
            ?? model.store.activeProjects.first?.id
        if let projectID {
            model.newSessionProjectID = projectID
        } else {
            model.editingProject = ProjectDraft()
        }
    }
}

@MainActor
enum TerminalActions {
    static func focusSelected(model: AppModel) {
        guard let id = model.selectedSessionID, let view = model.terminal(for: id)?.view else { return }
        view.window?.makeFirstResponder(view)
    }

    static func showFind(model: AppModel) {
        find(model: model, tag: .showFindPanel)
    }

    static func find(model: AppModel, tag: NSFindPanelAction) {
        guard let id = model.selectedSessionID, let view = model.terminal(for: id)?.view else { return }
        view.window?.makeFirstResponder(view)
        let item = NSMenuItem()
        item.tag = Int(tag.rawValue)
        view.performFindPanelAction(item)
    }
}
