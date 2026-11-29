import Foundation

/// Builds the environment for a session's shell.
///
/// The shell is started as an interactive *login* shell (argv[0] = "-zsh"), exactly like
/// Terminal.app and iTerm2 do, so ~/.zprofile, ~/.zshrc and every alias you already use
/// (claude-ABC, claude-XYZ, …) behave identically.
enum ShellEnvironment {
    /// Variables inherited from the app's own launch environment that must not leak into shells.
    private static let droppedPrefixes = ["XPC_", "__CF", "DYLD_", "MallocNanoZone", "OS_ACTIVITY",
                                          "ITERM_", "TERM_SESSION_ID", "__XCODE", "NSUnbufferedIO",
                                          "CA_DEBUG", "CA_ASSERT", "APP_SANDBOX", "SWIFTUI_"]

    static func build(sessionID: UUID, profile: AgentProfile?, integration: ShellIntegration? = nil,
                      base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base.filter { key, _ in !droppedPrefixes.contains { key.hasPrefix($0) } }

        let home = NSHomeDirectory()
        env["HOME"] = env["HOME"] ?? home
        env["USER"] = env["USER"] ?? NSUserName()
        env["LOGNAME"] = env["LOGNAME"] ?? NSUserName()
        env["SHELL"] = ProcessInspector.loginShell
        env["PATH"] = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if env["LANG"] == nil && env["LC_ALL"] == nil { env["LANG"] = "en_US.UTF-8" }

        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "TerminalWeave"
        env["TERM_PROGRAM_VERSION"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        env["TERMINALWEAVE_SESSION_ID"] = sessionID.uuidString

        for variable in profile?.environment ?? [] {
            let key = variable.key.trimmed
            guard !key.isEmpty else { continue }
            env[key] = variable.value.hasPrefix("~") ? variable.value.expandingTilde : variable.value
        }

        if let integration, ShellIntegration.supports(shell: env["SHELL"] ?? "") {
            var userEnv = env
            // Started from a TerminalWeave shell (development): don't wrap the wrapper.
            if env["ZDOTDIR"] == integration.zshDirectory.path {
                userEnv["ZDOTDIR"] = env["TERMINALWEAVE_USER_ZDOTDIR"]
            }
            env.merge(integration.environment(sessionID: sessionID, base: userEnv)) { _, new in new }
        }
        return env
    }

    static func asArray(_ env: [String: String]) -> [String] {
        env.map { "\($0.key)=\($0.value)" }.sorted()
    }

    /// argv[0] with a leading dash makes the shell a login shell.
    static func loginExecName(for shellPath: String) -> String {
        "-" + (shellPath as NSString).lastPathComponent
    }
}
