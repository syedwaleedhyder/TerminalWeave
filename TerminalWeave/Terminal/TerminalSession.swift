import AppKit
import Observation
import SwiftTerm

enum SessionStatus: Equatable {
    case starting
    /// The agent/process is actively producing output.
    case active
    /// A program is running but output has paused — usually waiting for input or approval.
    case waiting
    /// The shell is at its prompt.
    case idle
    case exited(Int32?)

    var label: String {
        switch self {
        case .starting: return "Starting"
        case .active: return "Generating"
        case .waiting: return "Waiting for input"
        case .idle: return "Idle"
        case .exited(let code): return code.map { "Exited (\($0))" } ?? "Exited"
        }
    }

    var isExited: Bool { if case .exited = self { return true } else { return false } }
}

/// Thread-safe timestamps written from SwiftTerm's IO thread.
final class ActivityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _lastOutput: TimeInterval = 0
    private var _firstOutput: TimeInterval = 0

    func markOutput() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if _firstOutput == 0 { _firstOutput = now }
        _lastOutput = now
        lock.unlock()
    }

    var lastOutput: TimeInterval { lock.lock(); defer { lock.unlock() }; return _lastOutput }
    var firstOutput: TimeInterval { lock.lock(); defer { lock.unlock() }; return _firstOutput }

    func reset() { lock.lock(); _lastOutput = 0; _firstOutput = 0; lock.unlock() }
}

/// Terminal view that reports user input (via `installInputMonitor`) and follows the system appearance.
final class WeaveTerminalView: LocalProcessTerminalView {
    var onUserInput: (() -> Void)?

    /// SwiftTerm's keyDown is not overridable, so observe key events app-wide instead.
    static func installInputMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let view = event.window?.firstResponder as? WeaveTerminalView { view.onUserInput?() }
            return event
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        TerminalTheme.apply(to: self, appearance: effectiveAppearance)
    }
}

/// Runtime half of a session: the live terminal, its process and its status.
/// (The persisted half is `Session` in the workspace store.)
@MainActor
@Observable
final class TerminalSession: LocalProcessTerminalViewDelegate {
    let id: UUID
    @ObservationIgnored let view: WeaveTerminalView
    @ObservationIgnored let clock = ActivityClock()

    private(set) var status: SessionStatus = .starting
    /// Background activity the user has not looked at yet.
    var unread = false
    private(set) var foregroundName: String?
    private(set) var title: String = ""
    /// A command typed at the prompt that the user still needs to confirm with Return.
    private(set) var stagedCommand: String?
    private(set) var safetyNote: String?
    /// Neutral explanation for a staged command (e.g. "this was running when TerminalWeave quit").
    private(set) var hint: String?
    private(set) var startedAt = Date()

    @ObservationIgnored private var lastInput: TimeInterval = 0
    @ObservationIgnored private var activeSince: TimeInterval?
    @ObservationIgnored private var pendingAction: StartupAction?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var lastReportedDirectory: String?

    /// Called when the shell's working directory changes.
    @ObservationIgnored var onDirectoryChange: ((String) -> Void)?
    /// Called when the session wants the user's attention (bell, finished task) while in the background.
    @ObservationIgnored var onAttention: (() -> Void)?

    init(id: UUID, fontName: String, fontSize: Double, scrollback: Int) {
        self.id = id
        var options = TerminalOptions.default
        options.scrollback = scrollback
        let view = WeaveTerminalView(frame: NSRect(x: 0, y: 0, width: 960, height: 640),
                                     font: TerminalTheme.font(name: fontName, size: fontSize),
                                     options: options)
        self.view = view
        view.wantsLayer = true
        view.optionAsMetaKey = true
        view.processDelegate = self
        TerminalTheme.apply(to: view, appearance: NSApp.effectiveAppearance)
        let clock = self.clock
        view.setProcessOutputHandler { clock.markOutput() }
        view.onUserInput = { [weak self] in self?.userTyped() }
    }

    // MARK: Lifecycle

    /// Starts an interactive login shell in `directory` and then performs `action`.
    func start(directory: String, profile: AgentProfile?, action: StartupAction, restoredScrollback: String?,
               integration: ShellIntegration? = nil) {
        commandTask?.cancel()
        clock.reset()
        status = .starting
        startedAt = Date()
        stagedCommand = nil
        safetyNote = action.safetyNote
        hint = action.execute ? nil : action.hint
        foregroundName = nil
        activeSince = nil
        pendingAction = action.command == nil ? nil : action

        if let restoredScrollback, !restoredScrollback.isEmpty {
            feedRestored(scrollback: restoredScrollback)
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        let expanded = directory.expandingTilde
        let cwd = fm.fileExists(atPath: expanded, isDirectory: &isDir) && isDir.boolValue ? expanded : NSHomeDirectory()
        if cwd != expanded {
            view.feed(text: "\u{1b}[33mTerminalWeave: \(directory) no longer exists; starting in your home folder.\u{1b}[0m\r\n")
        }
        lastReportedDirectory = cwd

        let shell = ProcessInspector.loginShell
        let env = ShellEnvironment.build(sessionID: id, profile: profile, integration: integration)
        view.startProcess(executable: shell,
                          args: [],
                          environment: ShellEnvironment.asArray(env),
                          execName: ShellEnvironment.loginExecName(for: shell),
                          currentDirectory: cwd)
        if pendingAction != nil { scheduleStartupCommand() }
    }

    func terminate() {
        commandTask?.cancel()
        if view.process?.running == true { view.terminate() }
    }

    /// Clears the screen state and starts again.
    func restart(directory: String, profile: AgentProfile?, action: StartupAction, integration: ShellIntegration? = nil) {
        terminate()
        view.feed(text: "\r\n\u{1b}[2m──── restarted \(Self.timeFormatter.string(from: Date())) ────\u{1b}[0m\r\n")
        start(directory: directory, profile: profile, action: action, restoredScrollback: nil, integration: integration)
    }

    /// Types text into the session (optionally pressing Return).
    func type(_ text: String, execute: Bool) {
        var bytes = Array(text.utf8)
        if execute { bytes.append(13) }
        view.send(data: bytes[...])
        stagedCommand = execute ? nil : text
        if execute { safetyNote = nil; hint = nil }
    }

    private func scheduleStartupCommand() {
        commandTask = Task { [weak self] in
            // Wait for the shell to finish initialising: first output, then a short quiet period.
            let began = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let first = self.clock.firstOutput
                let quiet = now - self.clock.lastOutput
                if (first > 0 && quiet > 0.35) || now - began > 6 { break }
            }
            guard let self, !Task.isCancelled, let action = self.pendingAction, let command = action.command else { return }
            self.pendingAction = nil
            guard !self.status.isExited else { return }
            self.type(command, execute: action.execute)
        }
    }

    static let restoredMarker = "──── restored from previous session"

    /// Cleans saved scrollback before replaying it: drops markers from earlier restores and
    /// the trailing bare prompt (the new shell prints its own), so restarts don't pile up noise.
    nonisolated static func cleanedForRestore(_ scrollback: String) -> [String] {
        var lines = scrollback.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines.removeAll { $0.hasPrefix(restoredMarker) }
        // Collapse consecutive identical bare prompts left behind by earlier restores.
        lines = lines.enumerated().filter { i, line in
            !(i > 0 && line == lines[i - 1] && (isBarePrompt(line) || looksLikePromptLine(line)))
        }.map(\.element)
        if let last = lines.last, isBarePrompt(last) { lines.removeLast() }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines
    }

    /// "user@host dir % command" — a prompt with typed input (repeats are leftovers of staged commands).
    nonisolated static func looksLikePromptLine(_ line: String) -> Bool {
        line.range(of: #"^\S+@\S+ .*[%$#] \S"#, options: .regularExpression) != nil
    }

    nonisolated static func isBarePrompt(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let lastChar = t.last else { return false }
        return t.count < 120 && "%$#❯>➜".contains(lastChar)
    }

    private func feedRestored(scrollback: String) {
        let lines = Self.cleanedForRestore(scrollback)
        guard !lines.isEmpty else { return }
        var text = "\u{1b}[2m"
        text += lines.joined(separator: "\r\n")
        text += "\u{1b}[0m\r\n\u{1b}[2m\(Self.restoredMarker) ·\(Self.timeFormatter.string(from: Date())) ────\u{1b}[0m\r\n"
        view.feed(text: text)
    }

    private func userTyped() {
        lastInput = ProcessInfo.processInfo.systemUptime
        if stagedCommand != nil { stagedCommand = nil }
        if safetyNote != nil { safetyNote = nil }
        if hint != nil { hint = nil }
    }

    // MARK: Scrollback

    /// Plain-text copy of the main screen + scrollback, trimmed for storage.
    func scrollbackText(maxLines: Int = 3000) -> String {
        let data = view.getBufferAsData(kind: .normal)
        guard var text = String(data: data, encoding: .utf8) else { return "" }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            String($0).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        // A staged command that was never run is re-staged on the next restore; don't keep it in history too.
        if let staged = stagedCommand?.trimmed, !staged.isEmpty, let last = lines.last, last.hasSuffix(staged) {
            lines.removeLast()
        }
        if lines.count > maxLines { lines = Array(lines.suffix(maxLines)) }
        text = lines.joined(separator: "\n")
        return text
    }

    // MARK: Status

    /// Re-evaluates status. Called periodically by the registry.
    func tick(isSelected: Bool) {
        if isSelected && unread { unread = false }
        guard !status.isExited else { return }

        let process = view.process
        let shellPid = process?.shellPid ?? 0
        guard process?.running == true, shellPid > 0 else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let lastOutput = clock.lastOutput
        let isEcho = lastOutput - lastInput < 0.35 && lastOutput >= lastInput
        let producing = lastOutput > 0 && now - lastOutput < 1.25 && !isEcho

        let job = ProcessInspector.foregroundJob(ptyFD: process?.childfd ?? -1, shellPid: shellPid)
        if foregroundName != job?.name { foregroundName = job?.name }

        let newStatus: SessionStatus = producing ? .active : (job != nil ? .waiting : .idle)
        transition(to: newStatus, isSelected: isSelected, now: now)

        if let cwd = ProcessInspector.workingDirectory(of: shellPid), cwd != lastReportedDirectory {
            lastReportedDirectory = cwd
            onDirectoryChange?(cwd)
        }
    }

    private func transition(to newStatus: SessionStatus, isSelected: Bool, now: TimeInterval) {
        guard newStatus != status else { return }
        if newStatus == .active {
            activeSince = activeSince ?? now
        } else {
            // A background session that worked for a while and then stopped needs a look.
            if let since = activeSince, now - since > 2.5, !isSelected, status == .active {
                flagAttention()
            }
            activeSince = nil
        }
        if Self.debugLogging { NSLog("TerminalWeave[%@]: %@ -> %@", id.uuidString.prefix(8) as CVarArg, status.label, newStatus.label) }
        status = newStatus
    }

    private static let debugLogging = ProcessInfo.processInfo.environment["TERMINALWEAVE_DEBUG"] == "1"

    private func flagAttention() {
        if Self.debugLogging { NSLog("TerminalWeave[%@]: needs attention", id.uuidString.prefix(8) as CVarArg) }
        unread = true
        onAttention?()
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        self.title = title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard var dir = directory, !dir.isEmpty else { return }
        if let url = URL(string: dir), url.isFileURL { dir = url.path }
        guard dir != lastReportedDirectory else { return }
        lastReportedDirectory = dir
        onDirectoryChange?(dir)
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        commandTask?.cancel()
        stagedCommand = nil
        foregroundName = nil
        let wasSelected = view.window?.firstResponder === view
        status = .exited(exitCode)
        if !wasSelected { flagAttention() }
        view.feed(text: "\r\n\u{1b}[2m[process exited\(exitCode.map { " with code \($0)" } ?? "")]\u{1b}[0m\r\n")
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        status = .exited(nil)
        view.feed(text: "\u{1b}[31mTerminalWeave: could not start shell: \(error)\u{1b}[0m\r\n")
    }

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        let focused = source.window?.isKeyWindow == true && source.window?.firstResponder === source
        if focused {
            if style.playsSound { source.playDefaultBell() }
        } else {
            flagAttention()
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}
