import Darwin
import Foundation

/// Low-level process queries used for status badges and working-directory tracking.
enum ProcessInspector {
    /// Current working directory of a process.
    static func workingDirectory(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let result = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard result == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw -> String in
            let buffer = raw.bindMemory(to: CChar.self)
            return String(cString: buffer.baseAddress!)
        }
        return path.isEmpty ? nil : path
    }

    static func name(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 1024)
        let len = proc_name(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The foreground job of the terminal, if it is something other than the shell itself.
    /// Returns nil when the shell is sitting at its prompt.
    static func foregroundJob(ptyFD: Int32, shellPid: pid_t) -> (pid: pid_t, name: String)? {
        guard shellPid > 0 else { return nil }
        if ptyFD >= 0 {
            let pgrp = tcgetpgrp(ptyFD)
            if pgrp > 0 {
                if pgrp == shellPid || pgrp == getpgid(shellPid) { return nil }
                return (pgrp, name(of: pgrp) ?? "process")
            }
        }
        // Fallback: any child of the shell counts as a running job.
        var pids = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(shellPid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return nil }
        let first = pids[0]
        guard first > 0 else { return nil }
        return (first, name(of: first) ?? "process")
    }

    /// The user's login shell from the directory services database.
    static var loginShell: String {
        if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        if let env = ProcessInfo.processInfo.environment["SHELL"], FileManager.default.isExecutableFile(atPath: env) {
            return env
        }
        return "/bin/zsh"
    }
}
