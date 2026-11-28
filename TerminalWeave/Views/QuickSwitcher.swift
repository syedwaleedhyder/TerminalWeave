import SwiftUI

/// ⌘K palette for jumping to any session in any project.
struct QuickSwitcher: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var fieldFocused: Bool

    private struct Entry: Identifiable {
        let id: UUID
        let session: Session
        let project: Project
        let index: Int
    }

    private var entries: [Entry] {
        let all = model.store.orderedSessions.enumerated().map {
            Entry(id: $0.element.session.id, session: $0.element.session, project: $0.element.project, index: $0.offset)
        }
        let terms = query.lowercased().split(separator: " ").map(String.init)
        guard !terms.isEmpty else {
            // Sessions needing attention first.
            return all.sorted { a, b in
                let ua = model.terminal(for: a.id)?.unread == true
                let ub = model.terminal(for: b.id)?.unread == true
                return ua != ub ? ua : a.index < b.index
            }
        }
        return all.filter { entry in
            let profile = model.store.profile(entry.session.profileID)?.name ?? ""
            let haystack = [entry.session.name, entry.project.name, entry.session.note, profile,
                            entry.session.workingDirectory].joined(separator: " ").lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    var body: some View {
        let list = entries
        ZStack(alignment: .top) {
            Color.black.opacity(0.15)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Jump to session…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($fieldFocused)
                        .onSubmit { choose(list) }
                }
                .padding(12)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { offset, entry in
                                row(entry, highlighted: offset == highlighted)
                                    .id(entry.id)
                                    .onTapGesture {
                                        highlighted = offset
                                        choose(list)
                                    }
                            }
                            if list.isEmpty {
                                Text("No matching sessions").foregroundStyle(.secondary).padding()
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 360)
                    .onChange(of: highlighted) { _, new in
                        if list.indices.contains(new) { proxy.scrollTo(list[new].id) }
                    }
                }
            }
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.25)))
            .shadow(radius: 24, y: 8)
            .padding(.top, 70)
        }
        .onAppear { fieldFocused = true; highlighted = 0 }
        .onChange(of: query) { _, _ in highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(list.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func row(_ entry: Entry, highlighted: Bool) -> some View {
        let terminal = model.terminal(for: entry.id)
        return HStack(spacing: 8) {
            StatusDot(status: terminal?.status ?? .exited(nil))
            Image(systemName: entry.project.icon ?? "folder")
                .foregroundStyle(entry.project.color?.color ?? .secondary)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(entry.session.name).fontWeight(.medium)
                    Text("· \(entry.project.name)").foregroundStyle(.secondary)
                }
                if !entry.session.note.isEmpty {
                    Text(entry.session.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if terminal?.unread == true { Circle().fill(Color.accentColor).frame(width: 7, height: 7) }
            if entry.index < 9 {
                Text("⌘\(entry.index + 1)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(highlighted ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }

    private func choose(_ list: [Entry]) {
        guard list.indices.contains(highlighted) else { return }
        model.selectedSessionID = list[highlighted].id
        close()
    }

    private func close() {
        model.showQuickSwitcher = false
        DispatchQueue.main.async { TerminalActions.focusSelected(model: model) }
    }
}
