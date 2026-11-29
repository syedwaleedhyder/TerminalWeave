import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ProfilesSettings()
                .tabItem { Label("Agent Profiles", systemImage: "person.crop.rectangle.stack") }
            AppearanceSettings()
                .tabItem { Label("Appearance", systemImage: "textformat") }
        }
        .frame(width: 680, height: 500)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        @Bindable var store = model.store
        Form {
            Section("Startup") {
                Toggle("Open TerminalWeave automatically at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            try LoginItem.setEnabled(enabled)
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = LoginItem.isEnabled
                        }
                    }
                if LoginItem.requiresApproval {
                    Text("Approve TerminalWeave in System Settings → General → Login Items.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }

            Section {
                Picker("After a restart, sessions", selection: $store.state.settings.defaultRecovery) {
                    ForEach(RecoveryMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                Text(store.state.settings.defaultRecovery.explanation + " Individual sessions can override this from their context menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Restore previous scrollback (shown dimmed)", isOn: $store.state.settings.restoreScrollback)
            } header: {
                Text("Reboot Recovery")
            } footer: {
                Text("Commands that look destructive (rm -rf, git reset --hard, sudo, …) are never auto-run; they are staged for you to review.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Attention") {
                Toggle("Show a Dock badge and bounce when a background session needs attention",
                       isOn: $store.state.settings.dockBadge)
            }

            Section("Storage") {
                LabeledContent("Workspace data") {
                    Button("Show in Finder") {
                        if let dir = store.persistence?.directory {
                            NSWorkspace.shared.activateFileViewerSelecting([dir])
                        }
                    }
                }
                Text("Everything is stored locally on this Mac. No account, no cloud.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = LoginItem.isEnabled }
    }
}

private struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model

    private var monospacedFonts: [String] {
        NSFontManager.shared.availableFontFamilies.filter { family in
            guard let font = NSFont(name: family, size: 12) else { return false }
            return font.isFixedPitch || family.localizedCaseInsensitiveContains("mono")
        }
    }

    var body: some View {
        @Bindable var store = model.store
        Form {
            Section("Terminal Font") {
                Picker("Font", selection: $store.state.settings.fontName) {
                    Text("System Monospaced (SF Mono)").tag("")
                    Divider()
                    ForEach(monospacedFonts, id: \.self) { Text($0).tag($0) }
                }
                Stepper(value: $store.state.settings.fontSize, in: 8...36, step: 1) {
                    LabeledContent("Size", value: "\(Int(store.state.settings.fontSize)) pt")
                }
                Text("The quick brown fox · claude --continue · ~/code/abc-backend")
                    .font(Font(TerminalTheme.font(name: store.state.settings.fontName,
                                                  size: store.state.settings.fontSize)))
                    .padding(.vertical, 4)
            }
            Section("Theme") {
                Text("Terminal colors follow the system Light/Dark appearance.")
                    .foregroundStyle(.secondary)
            }
            Section("Scrollback") {
                Stepper(value: $store.state.settings.scrollbackLines, in: 1_000...100_000, step: 1_000) {
                    LabeledContent("Lines kept", value: "\(store.state.settings.scrollbackLines)")
                }
                Text("Applies to new sessions.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: store.state.settings.fontName) { _, _ in model.applyFontSettings() }
        .onChange(of: store.state.settings.fontSize) { _, _ in model.applyFontSettings() }
    }
}

private struct ProfilesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    @State private var showingAliasImport = false

    var body: some View {
        let profiles = model.store.state.profiles
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(profiles) { profile in
                        HStack {
                            ProfileBadge(profile: profile)
                            Text(profile.name).lineLimit(1)
                        }
                        .tag(profile.id)
                    }
                }
                HStack(spacing: 0) {
                    Button {
                        let profile = AgentProfile(name: "New Profile", badge: "NEW", color: .purple)
                        model.store.upsertProfile(profile)
                        selection = profile.id
                    } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    Button {
                        if let id = selection {
                            model.store.removeProfile(id)
                            selection = model.store.state.profiles.first?.id
                        }
                    } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(4)
                Button("Import from Shell Aliases…") { showingAliasImport = true }
                    .controlSize(.small)
                    .help("Create profiles from claude/codex aliases in your zsh config")
                    .padding([.horizontal, .bottom], 6)
            }
            .frame(minWidth: 190, maxWidth: 230)

            Group {
                if let id = selection, profiles.contains(where: { $0.id == id }) {
                    ProfileEditor(profileID: id).id(id)
                } else {
                    ContentUnavailableView("Select a Profile", systemImage: "person.crop.rectangle",
                                           description: Text("Profiles define what a session runs: the launch alias, how to resume it, and any environment variables."))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { selection = selection ?? profiles.first?.id }
        .sheet(isPresented: $showingAliasImport) {
            AliasImportSheet { added in
                if let first = added.first { selection = first.id }
            }
        }
    }
}

/// Lists Claude/Codex aliases found in the user's zsh config and adds the selected ones as profiles.
private struct AliasImportSheet: View {
    private struct Candidate: Identifiable {
        var alias: DetectedAlias
        var profile: AgentProfile
        var id: String { alias.id }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var onAdded: ([AgentProfile]) -> Void

    @State private var isLoading = true
    @State private var candidates: [Candidate] = []
    @State private var checked: Set<String> = []
    @State private var alreadyImported = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from Shell Aliases").font(.headline)
            Text("Claude Code and Codex aliases found in your zsh configuration.")
                .font(.caption).foregroundStyle(.secondary)

            Group {
                if isLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Reading aliases…").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if candidates.isEmpty {
                    ContentUnavailableView(
                        alreadyImported > 0 ? "All Aliases Imported" : "No Aliases Found",
                        systemImage: "terminal",
                        description: Text(alreadyImported > 0
                            ? "Every claude/codex alias in your zsh config already has a profile."
                            : "No claude/codex aliases found in your zsh config"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(candidates) { item in
                        Toggle(isOn: Binding(
                            get: { checked.contains(item.id) },
                            set: { on in
                                if on { checked.insert(item.id) } else { checked.remove(item.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    ProfileBadge(profile: item.profile)
                                    Text(item.profile.name)
                                    Text(item.alias.name).font(.body.monospaced()).foregroundStyle(.secondary)
                                }
                                Text(item.alias.value)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    .listStyle(.bordered)
                }
            }
            .frame(minHeight: 180)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Profiles") {
                    let selected = candidates.filter { checked.contains($0.id) }.map(\.profile)
                    for profile in selected { model.store.upsertProfile(profile) }
                    onAdded(selected)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isLoading || checked.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460, height: 360)
        .task { await load() }
    }

    private func load() async {
        let aliases = await ShellAliasImporter.loadAliases()
        let profiles = ShellAliasImporter.profiles(for: aliases, existing: model.store.state.profiles)
        let byLaunch = Dictionary(profiles.map { ($0.launchCommand, $0) }, uniquingKeysWith: { a, _ in a })
        candidates = aliases.compactMap { alias in
            byLaunch[alias.name].map { Candidate(alias: alias, profile: $0) }
        }
        alreadyImported = aliases.count - candidates.count
        checked = Set(candidates.map(\.id))
        isLoading = false
    }
}

private struct ProfileEditor: View {
    @Environment(AppModel.self) private var model
    let profileID: UUID

    var body: some View {
        if let index = model.store.state.profiles.firstIndex(where: { $0.id == profileID }) {
            @Bindable var store = model.store
            let profile = $store.state.profiles[index]
            Form {
                Section("Identity") {
                    TextField("Name", text: profile.name, prompt: Text("Claude — ABC Company"))
                    TextField("Badge", text: profile.badge, prompt: Text("ABC"))
                        .onChange(of: profile.wrappedValue.badge) { _, new in
                            if new.count > 6 { profile.wrappedValue.badge = String(new.prefix(6)) }
                        }
                    LabeledContent("Color") {
                        ColorPickerRow(selection: Binding(
                            get: { profile.wrappedValue.color },
                            set: { profile.wrappedValue.color = $0 ?? .gray }
                        ), allowsNone: false)
                    }
                }
                Section {
                    TextField("Launch Command", text: profile.launchCommand, prompt: Text("claude-ABC"))
                        .font(.body.monospaced())
                    TextField("Resume Command", text: profile.resumeCommand, prompt: Text("claude-ABC --continue"))
                        .font(.body.monospaced())
                } header: {
                    Text("Commands")
                } footer: {
                    Text("Typed into your interactive shell, so aliases and functions from ~/.zshrc work. Leave both empty for a plain shell.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(profile.environment) { $variable in
                        HStack {
                            TextField("NAME", text: $variable.key).font(.body.monospaced())
                            Text("=").foregroundStyle(.secondary)
                            TextField("value", text: $variable.value).font(.body.monospaced())
                            Button {
                                profile.wrappedValue.environment.removeAll { $0.id == variable.id }
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Variable") {
                        profile.wrappedValue.environment.append(EnvVar(key: "", value: ""))
                    }
                } header: {
                    Text("Environment Variables")
                } footer: {
                    Text("e.g. CLAUDE_CONFIG_DIR = ~/.claude-abc. Applied to the session's shell.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
}
