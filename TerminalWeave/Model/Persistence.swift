import Foundation

/// Local-only storage under ~/Library/Application Support/TerminalWeave.
struct Persistence: Sendable {
    let directory: URL

    static let standard: Persistence = {
        // Override for development/testing: TERMINALWEAVE_DATA_DIR=/some/dir
        if let override = ProcessInfo.processInfo.environment["TERMINALWEAVE_DATA_DIR"], !override.isEmpty {
            return Persistence(directory: URL(fileURLWithPath: override.expandingTilde, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Persistence(directory: base.appendingPathComponent("TerminalWeave", isDirectory: true))
    }()

    var stateURL: URL { directory.appendingPathComponent("workspace.json") }
    var backupURL: URL { directory.appendingPathComponent("workspace.backup.json") }
    var scrollbackDirectory: URL { directory.appendingPathComponent("scrollback", isDirectory: true) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: scrollbackDirectory, withIntermediateDirectories: true)
    }

    func load() -> WorkspaceState? {
        for url in [stateURL, backupURL] {
            guard let data = try? Data(contentsOf: url) else { continue }
            if let state = try? Self.decoder.decode(WorkspaceState.self, from: data) {
                return state
            }
            NSLog("TerminalWeave: could not decode \(url.lastPathComponent); trying backup")
        }
        return nil
    }

    func save(_ state: WorkspaceState) throws {
        try ensureDirectories()
        let data = try Self.encoder.encode(state)
        let fm = FileManager.default
        // Keep the previous good file as a backup before replacing it.
        if fm.fileExists(atPath: stateURL.path) {
            try? fm.removeItem(at: backupURL)
            try? fm.copyItem(at: stateURL, to: backupURL)
        }
        try data.write(to: stateURL, options: .atomic)
    }

    // MARK: Scrollback

    func scrollbackURL(for sessionID: UUID) -> URL {
        scrollbackDirectory.appendingPathComponent("\(sessionID.uuidString).txt")
    }

    func saveScrollback(_ text: String, for sessionID: UUID) {
        do {
            try ensureDirectories()
            try text.write(to: scrollbackURL(for: sessionID), atomically: true, encoding: .utf8)
        } catch {
            NSLog("TerminalWeave: failed to save scrollback: \(error)")
        }
    }

    func loadScrollback(for sessionID: UUID) -> String? {
        try? String(contentsOf: scrollbackURL(for: sessionID), encoding: .utf8)
    }

    func deleteScrollback(for sessionID: UUID) {
        try? FileManager.default.removeItem(at: scrollbackURL(for: sessionID))
    }

    /// Removes scrollback files for sessions that no longer exist.
    func pruneScrollback(keeping ids: Set<UUID>) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: scrollbackDirectory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "txt" {
            let name = file.deletingPathExtension().lastPathComponent
            if let id = UUID(uuidString: name), !ids.contains(id) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
