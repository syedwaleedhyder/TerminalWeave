import Foundation

/// A shell alias that launches an AI agent CLI (Claude Code or Codex).
struct DetectedAlias: Hashable, Identifiable, Sendable {
    enum Agent: String, Hashable, Sendable {
        case claude
        case codex

        var displayName: String {
            switch self {
            case .claude: return "Claude"
            case .codex: return "Codex"
            }
        }

        var fallbackBadge: String {
            switch self {
            case .claude: return "CC"
            case .codex: return "CX"
            }
        }
    }

    var name: String
    var value: String
    var agent: Agent

    var id: String { name }
}

/// Detects Claude/Codex aliases in the user's zsh configuration and turns them into Agent Profiles.
enum ShellAliasImporter {

    // MARK: - Parsing

    /// Parses the output of zsh's `alias` builtin (`name='value'`, `name=value`, `'\''` escapes)
    /// and keeps only aliases whose command word is `claude` or `codex`.
    static func parse(aliasOutput: String) -> [DetectedAlias] {
        var result: [DetectedAlias] = []
        var seen = Set<String>()
        for rawLine in aliasOutput.split(whereSeparator: \.isNewline) {
            var line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("alias ") { line = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            guard let (name, value) = splitAssignment(line), isValidAliasName(name) else { continue }
            guard let agent = agentInvoked(by: value), !seen.contains(name) else { continue }
            seen.insert(name)
            result.append(DetectedAlias(name: name, value: value, agent: agent))
        }
        return result
    }

    /// Splits `name=value` at the first unquoted `=` and shell-decodes both halves.
    static func splitAssignment(_ line: String) -> (String, String)? {
        var inSingle = false, inDouble = false, escaped = false
        for idx in line.indices {
            let ch = line[idx]
            if escaped { escaped = false; continue }
            if ch == "\\" && !inSingle { escaped = true; continue }
            if ch == "'" && !inDouble { inSingle.toggle(); continue }
            if ch == "\"" && !inSingle { inDouble.toggle(); continue }
            if ch == "=" && !inSingle && !inDouble {
                guard let name = decodeWord(String(line[..<idx])),
                      let value = decodeWord(String(line[line.index(after: idx)...])) else { return nil }
                return (name, value)
            }
        }
        return nil
    }

    /// Removes shell quoting from a single word (single quotes, double quotes, backslash escapes).
    /// Returns nil for unterminated quotes.
    static func decodeWord(_ word: String) -> String? {
        var out = ""
        var inSingle = false, inDouble = false, escaped = false
        for ch in word {
            if escaped {
                if inDouble && !"\"\\$`".contains(ch) { out.append("\\") }
                out.append(ch)
                escaped = false
            } else if inSingle {
                if ch == "'" { inSingle = false } else { out.append(ch) }
            } else if ch == "\\" {
                escaped = true
            } else if inDouble {
                if ch == "\"" { inDouble = false } else { out.append(ch) }
            } else if ch == "'" {
                inSingle = true
            } else if ch == "\"" {
                inDouble = true
            } else {
                out.append(ch)
            }
        }
        if inSingle || inDouble { return nil }
        if escaped { out.append("\\") }
        return out
    }

    private static func isValidAliasName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains(where: { $0.isWhitespace })
    }

    /// Splits a command line into shell words (quote-aware, no expansion).
    static func tokenize(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var hasToken = false
        var inSingle = false, inDouble = false, escaped = false
        for ch in command {
            if escaped { current.append(ch); escaped = false; hasToken = true; continue }
            if inSingle {
                if ch == "'" { inSingle = false } else { current.append(ch) }
                continue
            }
            if ch == "\\" { escaped = true; hasToken = true; continue }
            if inDouble {
                if ch == "\"" { inDouble = false } else { current.append(ch) }
                continue
            }
            switch ch {
            case "'": inSingle = true; hasToken = true
            case "\"": inDouble = true; hasToken = true
            case " ", "\t":
                if hasToken { tokens.append(current); current = ""; hasToken = false }
            case ";", "|", "&":
                // Only the first simple command matters.
                if hasToken { tokens.append(current) }
                return tokens
            default:
                current.append(ch); hasToken = true
            }
        }
        if hasToken { tokens.append(current) }
        return tokens
    }

    /// True for `NAME=value` shell assignments.
    static func isEnvAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
        let name = token[..<eq]
        guard let first = name.first, first == "_" || (first.isASCII && first.isLetter) else { return false }
        return name.allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    private static let precommandWords: Set<String> = ["env", "command", "exec", "noglob", "nocorrect", "builtin"]

    /// Returns the agent whose CLI is the command word of `value`, skipping leading
    /// `VAR=value` assignments and precommand modifiers such as `env` or `command`.
    static func agentInvoked(by value: String) -> DetectedAlias.Agent? {
        for token in tokenize(value) {
            if isEnvAssignment(token) { continue }
            if precommandWords.contains(token) { continue }
            if token.hasPrefix("-") { continue } // e.g. `env -i`, `exec -a name` flags are rare; tolerate
            let base = (token as NSString).lastPathComponent
            return DetectedAlias.Agent(rawValue: base)
        }
        return nil
    }

    // MARK: - Profile mapping

    /// The part of the alias name that identifies the account, e.g. `claude-T3` → `T3`.
    static func suffix(for alias: DetectedAlias) -> String {
        let name = alias.name
        let prefix = alias.agent.rawValue
        if name.lowercased().hasPrefix(prefix) {
            let rest = name.dropFirst(prefix.count)
            return rest.trimmingCharacters(in: CharacterSet(charactersIn: "-_.:@"))
        }
        return name
    }

    private static let colorOrder: [TagColor] = [
        .orange, .purple, .blue, .green, .pink, .indigo, .teal, .mint, .red, .yellow, .brown, .gray,
    ]

    /// Maps detected aliases to new profiles, skipping aliases already used as a launch command.
    static func profiles(for aliases: [DetectedAlias], existing: [AgentProfile]) -> [AgentProfile] {
        let existingLaunch = Set(existing.map { $0.launchCommand.trimmingCharacters(in: .whitespaces) })
        var usedColors = Set(existing.map(\.color))
        var seen = Set<String>()
        var result: [AgentProfile] = []
        for alias in aliases where !existingLaunch.contains(alias.name) && !seen.contains(alias.name) {
            seen.insert(alias.name)
            let color = colorOrder.first { !usedColors.contains($0) }
                ?? colorOrder[result.count % colorOrder.count]
            usedColors.insert(color)
            result.append(profile(for: alias, color: color))
        }
        return result
    }

    static func profile(for alias: DetectedAlias, color: TagColor) -> AgentProfile {
        let suffix = suffix(for: alias)
        let name = suffix.isEmpty ? alias.agent.displayName : "\(alias.agent.displayName) · \(suffix)"
        let badge = suffix.isEmpty ? alias.agent.fallbackBadge : String(suffix.uppercased().prefix(6))
        let resume: String
        switch alias.agent {
        case .claude: resume = "\(alias.name) --continue"
        case .codex: resume = "\(alias.name) resume --last"
        }
        return AgentProfile(name: name, badge: badge, color: color,
                            launchCommand: alias.name, resumeCommand: resume, environment: [])
    }

    // MARK: - Loading

    /// Lists aliases from the user's interactive zsh configuration. Returns [] for non-zsh shells,
    /// on failure, or if the shell does not finish within `timeout` seconds.
    static func loadAliases(shell: String = ProcessInspector.loginShell,
                            timeout: TimeInterval = 5) async -> [DetectedAlias] {
        guard (shell as NSString).lastPathComponent == "zsh" else { return [] }
        let output = await runShell(shell, arguments: ["-l", "-i", "-c", "alias"], timeout: timeout)
        return parse(aliasOutput: output)
    }

    /// Runs a process off the main thread, returning whatever stdout it produced before exiting
    /// (or before being killed at the deadline).
    static func runShell(_ path: String, arguments: [String], timeout: TimeInterval) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runShellBlocking(path, arguments: arguments, timeout: timeout))
            }
        }
    }

    private static func runShellBlocking(_ path: String, arguments: [String], timeout: TimeInterval) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"
        env["POWERLEVEL9K_INSTANT_PROMPT"] = "off"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe

        let buffer = LockedData()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { buffer.append(chunk) }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return ""
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        // Drain anything left without blocking on descendants that might still hold the pipe.
        let flags = fcntl(pipe.fileHandleForReading.fileDescriptor, F_GETFL)
        _ = fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFL, flags | O_NONBLOCK)
        var tmp = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(pipe.fileHandleForReading.fileDescriptor, &tmp, tmp.count)
            if n <= 0 { break }
            buffer.append(Data(tmp[0..<n]))
        }
        return String(decoding: buffer.data, as: UTF8.self)
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ chunk: Data) {
        lock.lock(); storage.append(chunk); lock.unlock()
    }

    var data: Data {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}
