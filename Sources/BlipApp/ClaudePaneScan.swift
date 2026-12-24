// Finds the tmux and Rex panes currently running a Claude Code CLI
// process:
//   tmux list-panes -a ...   → every pane with its TTY and cwd
//   proc_listpids + sysctl   → the processes on that TTY
// Every other TTY may belong to Rex. There the Claude process itself
// tells which pane it is in, through REX_BLOCK in its environment, which
// spares a `rex` launch on every scan.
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
    enum Role: Equatable {
        case session
        /// `claude attach <id>`: a view of one of those workers.
        case attached(worker: String)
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

    /// Returns one `Pane` per tmux or Rex pane where a Claude Code CLI is
    /// currently running. Safe to call from a detached Task — no main
    /// actor work here. The `claude agents` dashboard pane is filtered
    /// out: it's a control surface watching other sessions, not a
    /// session itself, and the bg sessions it manages already surface
    /// individually via the hook events they fire. Surfacing the
    /// dashboard as a row would just double-count.
    static func claudePanes() -> [Pane] {
        let tmux = tmuxPanes()
        let inTmux = tmux.compactMap { p -> Pane? in
            guard let info = runningClaude(onTty: p.ptyPath) else { return nil }
            if info.role == .agentView { return nil }
            return Pane(paneId: p.paneId, pid: info.pid, cwd: p.cwd, role: info.role)
        }
        return inTmux + (RexClient.isInstalled ? rexPanes(besides: Set(tmux.map(\.ptyPath))) : [])
    }

    static func rexPanes(besides tmuxTtys: Set<String>) -> [Pane] {
        let ttys = ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? [])
            .filter { $0.hasPrefix("ttys") }.map { "/dev/" + $0 }
        return ttys.compactMap { tty in
            // Without `ps` for every root-owned `login` Rex starts shells
            // with: another user's environment can't be read anyway.
            guard !tmuxTtys.contains(tty),
                  let info = runningClaude(onTty: tty, includingSudo: false), info.role != .agentView,
                  let environment = environment(of: pid_t(info.pid)),
                  let id = TerminalPane.id(in: environment), TerminalPane.isRex(id),
                  isOnTtyOfRex(pid_t(info.pid)),
                  let cwd = currentFolder(of: pid_t(info.pid)) else { return nil }
            return Pane(paneId: id, pid: info.pid, cwd: cwd, role: info.role)
        }
    }

    /// Background workers and other programs with a TTY of their own pass
    /// REX_BLOCK on. In a pane, Rex itself started the first process.
    private static func isOnTtyOfRex(_ pid: pid_t) -> Bool {
        guard let leader = processInfo(of: getsid(pid)), let parent = processInfo(of: leader.kp_eproc.e_ppid) else { return false }
        // Its name, not its path: that is gone after Rex updates itself.
        return withUnsafeBytes(of: parent.kp_proc.p_comm) { $0.prefix { $0 != 0 }.elementsEqual("rex".utf8) }
    }

    private static func currentFolder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Works for processes of other users too.
    private static func processInfo(of pid: pid_t) -> kinfo_proc? {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard pid > 0, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    /// Newest first. Not by pid: those start over at 99999.
    private static func newestFirst(_ pids: [pid_t]) -> [pid_t] {
        pids.map { pid -> (pid: pid_t, startedAt: Double) in
            let start = processInfo(of: pid)?.kp_proc.p_un.__p_starttime
            return (pid, start.map { Double($0.tv_sec) + Double($0.tv_usec) / 1e6 } ?? 0)
        }
        .sorted { ($0.startedAt, $0.pid) > ($1.startedAt, $1.pid) }
        .map(\.pid)
    }

    /// The `claude` CLI process on a `/dev/ttys…`, if any. Matches both
    /// `~/.local/bin/claude …` and bare `claude …` invocations; tags
    /// `claude agents` as `.agentView`. The newest process wins, which
    /// is also the real one when a wrapper of the same name started it.
    private static func runningClaude(onTty path: String, includingSudo: Bool = true) -> (pid: Int, role: Role)? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listpids(
            UInt32(PROC_TTY_ONLY), UInt32(bitPattern: info.st_rdev),
            &pids, Int32(pids.count * MemoryLayout<pid_t>.size)
        )
        guard bytes > 0 else { return nil }
        for pid in newestFirst(pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }) {
            // A `claude -p` or helper the session started isn't the session.
            if let arguments = arguments(of: pid), arguments.contains(where: helperFlags.contains) { continue }
            if let command = commandLine(of: pid) ?? (includingSudo ? psCommandLine(of: pid) : nil), looksLikeClaude(command: command) {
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
        arguments(of: pid)?.joined(separator: " ")
    }

    private static func arguments(of pid: pid_t) -> [String]? {
        startStrings(of: pid).map { argc, strings in
            strings.split(separator: 0, maxSplits: argc, omittingEmptySubsequences: false).prefix(argc)
                .map { String(decoding: $0, as: UTF8.self) }
        }
    }

    private static let helperFlags: Set<String> = [
        "-p", "--print", "--claude-in-chrome-mcp", "--computer-use-mcp", "--chrome-native-host",
    ]

    /// The environment the process was started with. Nil for another
    /// user's process.
    static func environment(of pid: pid_t) -> [String: String]? {
        startStrings(of: pid).map { argc, strings in
            var environment: [String: String] = [:]
            for string in strings.split(separator: 0, omittingEmptySubsequences: false).dropFirst(argc) {
                if string.isEmpty { break }
                let pair = String(decoding: string, as: UTF8.self)
                    .split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2 { environment[String(pair[0])] = String(pair[1]) }
            }
            return environment
        }
    }

    /// What the process was started with: `argc` arguments, then its
    /// environment, each ended by a NUL. An empty string ends the list.
    private static func startStrings(of pid: pid_t) -> (argc: Int, strings: ArraySlice<UInt8>)? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        // Layout: argc, executable path, NUL padding, then the strings.
        let argc = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        let rest = buffer[4..<size]
        return (argc, rest.drop { $0 != 0 }.drop { $0 == 0 })
    }

    static func looksLikeClaude(command: String) -> Bool {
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
        // Bare `claude`, or a copy of it elsewhere, such as a wrapper.
        let program = command.prefix { $0 != " " }
        return program == "claude" || program.hasSuffix("/claude")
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
        // `claude attach <id>`: a view of a background session, which has
        // a row already. Not a prompt that starts with "attach".
        let rest = tokens.dropFirst(binaryIdx + 1)
        if subcommand == "attach", rest.count == 2, let id = rest.last, id.count >= 8, id.allSatisfy({ $0 == "-" || $0.isHexDigit }) {
            return .attached(worker: id)
        }
        let next = rest.first { !$0.hasPrefix("-") }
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
