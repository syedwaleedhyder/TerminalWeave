import AppKit
import SwiftUI

extension TagColor {
    var color: Color {
        switch self {
        case .gray: return .gray
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .brown: return .brown
        }
    }
}

extension SessionStatus {
    var color: Color {
        switch self {
        case .starting: return .secondary
        case .active: return .green
        case .waiting: return .orange
        case .idle: return .gray
        case .exited: return .red.opacity(0.7)
        }
    }

    var symbol: String {
        switch self {
        case .starting: return "circle.dotted"
        case .active: return "circle.fill"
        case .waiting: return "exclamationmark.circle.fill"
        case .idle: return "circle"
        case .exited: return "xmark.circle"
        }
    }
}

struct StatusDot: View {
    let status: SessionStatus
    @State private var pulse = false

    var body: some View {
        Image(systemName: status.symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(status.color)
            .opacity(status == .active && pulse ? 0.35 : 1)
            .animation(status == .active ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true) : .default,
                       value: pulse)
            .onAppear { pulse = true }
            .help(status.label)
            .accessibilityLabel(status.label)
    }
}

struct ProfileBadge: View {
    let profile: AgentProfile
    var compact = true
    /// `.increased` on a selected (accent-filled) sidebar row, where a tinted badge would vanish.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let onAccent = prominence == .increased
        Text(compact ? profile.badge : profile.name)
            .font(.system(size: compact ? 9 : 11, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, compact ? 1 : 2)
            .background(onAccent ? Color.white.opacity(0.22) : profile.color.color.opacity(0.18), in: Capsule())
            .foregroundStyle(onAccent ? Color.white : profile.color.color)
            .help(profile.name)
    }
}

/// The small "new activity" dot; white on a selected row so it doesn't disappear into the accent fill.
struct UnreadDot: View {
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Circle()
            .fill(prominence == .increased ? Color.white : Color.accentColor)
            .frame(width: 7, height: 7)
            .help("New activity")
    }
}

struct ColorPickerRow: View {
    @Binding var selection: TagColor?
    var allowsNone = true

    var body: some View {
        HStack(spacing: 6) {
            if allowsNone {
                swatch(nil)
            }
            ForEach(TagColor.allCases) { swatch($0) }
        }
    }

    private func swatch(_ color: TagColor?) -> some View {
        Button {
            selection = color
        } label: {
            ZStack {
                Circle()
                    .fill(color?.color ?? Color.clear)
                    .overlay(Circle().strokeBorder(Color.secondary.opacity(color == nil ? 0.6 : 0), lineWidth: 1))
                    .frame(width: 16, height: 16)
                if color == nil {
                    Image(systemName: "slash.circle").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if selection == color {
                    Circle().strokeBorder(Color.primary, lineWidth: 2).frame(width: 21, height: 21)
                }
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help(color?.rawValue.capitalized ?? "None")
    }
}

/// Folder chooser used by project and session sheets.
struct DirectoryField: View {
    let title: String
    @Binding var path: String

    var body: some View {
        HStack {
            TextField(title, text: $path)
                .textFieldStyle(.roundedBorder)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.allowsMultipleSelection = false
                panel.directoryURL = URL(fileURLWithPath: path.expandingTilde)
                if panel.runModal() == .OK, let url = panel.url { path = url.path }
            }
        }
    }
}

enum ProjectIcons {
    static let all = ["folder", "server.rack", "globe", "iphone", "desktopcomputer", "shippingbox",
                      "hammer", "leaf", "flame", "bolt", "star", "briefcase", "building.2", "cpu",
                      "doc.text", "terminal"]
}
