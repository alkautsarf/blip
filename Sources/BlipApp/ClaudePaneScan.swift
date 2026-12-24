// Finds the tmux panes currently running a Claude Code CLI process:
//   tmux list-panes -a ...   → every pane with its TTY and cwd
//   proc_listpids + sysctl   → the processes on that TTY
// Asking the kernel about those few TTYs is far cheaper than running
// `ps -e`, which reads the arguments of every process on the Mac.
// Entries seeded from this are keyed by "tmux:%<paneId>" until real
// hook events arrive with the actual session id.
import Darwin
import Foundation
import BlipCore

enum ClaudePaneScan {
    /// Distinguishes regular Claude sessions from the `claude agents`
    /// agent-view dashboard. Both run as foreground `claude` processes
    /// inside a tmux pane but the dashboard isn't a session you'd want
    /// to peek at — it's a UI watching backgrounded workers, so the
    /// overview row labels it "agents" instead of the cwd basename.
    enum Role {
        case session
        case agentView
        /// `claude rc`: serves sessions to claude.ai, isn't one itself.
        /// Reported so the sessions it serves can be told apart, but
        /// gets no row.
        case remoteControl
    }

    struct Pane {
        let paneId: String
        /// OS pid of the `claude` CLI process inside this pane. Used as
        /// liveness ground truth — when the pid vanishes, the session
        /// is definitively gone regardless of whether a Stop hook fired.
        let pid: Int
        let cwd: String
        let role: Role
    }

    /// Returns one `Pane` per tmux pane where a Claude Code CLI is
    /// currently running. Safe to call from a detached Task — no main
    /// actor work here. The `claude agents` dashboard pane is filtered
    /// out: it's a control surface watching other sessions, not a
    /// session itself, and the bg sessions it manages already surface
    /// individually via the hook events they fire. Surfacing the
    /// dashboard as a row would just double-count.
    static func claudePanes() -> [Pane] {
        tmuxPanes().compactMap { p in
            guard let info = runningClaude(onTty: p.ptyPath) else { return nil }
            if info.role == .agentView { return nil }
            return Pane(paneId: p.paneId, pid: info.pid, cwd: p.cwd, role: info.role)
        }
    }

    /// The `claude` CLI process on a `/dev/ttys…`, if any. Matches both
    /// `~/.local/bin/claude …` and bare `claude …` invocations; tags
    /// `claude agents` as `.agentView`. The newest pid wins.
    private static func runningClaude(onTty path: String) -> (pid: Int, role: Role)? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listpids(
            UInt32(PROC_TTY_ONLY), UInt32(bitPattern: info.st_rdev),
            &pids, Int32(pids.count * MemoryLayout<pid_t>.size)
        )
        guard bytes > 0 else { return nil }
        for pid in pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).sorted(by: >) where pid > 0 {
            if let command = commandLine(of: pid) ?? psCommandLine(of: pid), looksLikeClaude(command: command) {
                return (Int(pid), detectRole(command: command))
            }
        }
        return nil
    }

    /// For processes of another user (`sudo claude`), whose arguments
    /// only `ps` may read.
    private static func psCommandLine(of pid: pid_t) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-o", "command=", "-p", String(pid)]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }

    /// The process's arguments joined by spaces, as `ps` prints them.
    /// Nil for another user's process.
    static func commandLine(of pid: pid_t) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        // Layout: argc, executable path, NUL padding, then argc strings.
        let argc = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        var rest = buffer[4..<size]
        rest = rest.drop { $0 != 0 }.drop { $0 == 0 }
        let args = rest.split(separator: 0, maxSplits: argc, omittingEmptySubsequences: false).prefix(argc)
        return args.map { String(decoding: $0, as: UTF8.self) }.joined(separator: " ")
    }

    private static func looksLikeClaude(command: String) -> Bool {
        // Matches the interactive CLI binary — not SDK bun workers
        // (those have `--input-format stream-json`) or plugin children
        // (those have `--cwd .../.claude/plugins/...`), and not the
        // daemon's bg-pty-host / bg-spare wrappers (they parent the
        // actual worker process, which fires hooks via the bridge so
        // hook-driven entries cover them — surfacing the wrappers as
        // panes would just double-list).
        if command.contains("--input-format") { return false }
        if command.contains(".claude/plugins/") { return false }
        if command.contains("--bg-pty-host") { return false }
        if command.contains("--bg-spare") { return false }
        if command.contains("/.local/bin/claude") { return true }
        if command.hasPrefix("claude ") || command == "claude" { return true }
        return false
    }

    /// Inspect the cmdline's first non-flag positional after the binary
    /// path. `claude agents` has subcommand "agents"; `claude` alone or
    /// `claude --foo …` has no subcommand and represents an interactive
    /// or attached session.
    static func detectRole(command: String) -> Role {
        let tokens = command.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let binaryIdx = tokens.firstIndex(where: { $0.hasSuffix("/claude") || $0 == "claude" })
        else { return .session }
        // Only directly after the binary, so `claude --name rc` stays a
        // session.
        let subcommand = tokens.dropFirst(binaryIdx + 1).first
        if subcommand == "rc" || subcommand == "remote-control" { return .remoteControl }
        let next = tokens.dropFirst(binaryIdx + 1).first { !$0.hasPrefix("-") }
        if next == "agents" { return .agentView }
        return .session
    }

    private struct TmuxPane {
        let paneId: String
        let ptyPath: String
        let cwd: String
    }

    private static func tmuxPanes() -> [TmuxPane] {
        let out = (try? TmuxShell.run([
            "list-panes", "-a",
            "-F", "#{pane_id}|#{pane_tty}|#{pane_current_path}",
        ])) ?? ""
        var panes: [TmuxPane] = []
        for line in out.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            panes.append(TmuxPane(
                paneId: String(parts[0]),
                ptyPath: String(parts[1]),
                cwd: String(parts[2])
            ))
        }
        return panes
    }
}
