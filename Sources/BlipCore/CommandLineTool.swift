// Runs the terminal tools blip talks to (tmux, rex).
import Foundation

struct CommandLineTool {
    let name: String
    let candidates: [String]

    init(_ name: String, candidates: [String]) {
        self.name = name
        self.candidates = candidates
    }

    /// Full path, which saves an extra `env` launch on every scan. Looked
    /// up each time: blip runs for weeks, and the tool may come later.
    var path: String? { candidates.first { FileManager.default.isExecutableFile(atPath: $0) } }

    func run(_ args: [String]) throws -> String {
        let process = Process()
        let path = self.path
        process.executableURL = URL(fileURLWithPath: path ?? "/usr/bin/env")
        process.arguments = (path == nil ? [name] : []) + args

        // launchd spawns us with a bare PATH (/usr/bin:/bin:/usr/sbin:/sbin)
        // and the tools live under /opt/homebrew/bin (Apple Silicon) or
        // /usr/local/bin (Intel). Prepend both so `env tmux` resolves
        // regardless of whether we were started by launchctl or a shell.
        var env = ProcessInfo.processInfo.environment
        let existing = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + existing
        process.environment = env

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        // Drain stdout before waitUntilExit to avoid the pipe-buffer
        // deadlock: `tmux list-panes -a` on a heavily-populated server
        // can exceed the 64KB pipe buffer, at which point tmux blocks
        // on write and waitUntilExit never returns.
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errData = stderr.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "(no stderr)"
            throw BridgeError.sendFailed("\(name) \(args.joined(separator: " ")) failed: \(errMsg)")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
