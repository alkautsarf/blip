// Reads the per-process session files Claude Code maintains at
// `<config dir>/sessions/<pid>.json`. They carry the session's display
// name (`--name`, `/rename`), which hooks and tmux don't expose.
//
// The format is internal to Claude Code and may change, so every miss
// here (absent dir, absent field, unknown value) yields "no name" and
// callers fall back to the repo name.
import Foundation

public struct SessionFile: Equatable, Sendable {
    public let pid: Int
    public let sessionId: String
    /// The name the user gave the session. Nil when Claude Code made
    /// the name up itself (e.g. "pr-4-builtin-high-1-3e").
    public let chosenName: String?
    /// Whether Claude is mid-turn, per Claude Code itself. Nil for a
    /// status we don't know, so callers use their own detection.
    public let isBusy: Bool?
    public let startedAt: Date
    /// When the user last did something with the session in this process:
    /// opened it (later than its start after `/resume` or `/clear`) or
    /// sent a prompt.
    public let lastUsedAt: Date
    /// The config dir the session runs with; its transcripts live here.
    public let configDir: String

    public init(
        pid: Int,
        sessionId: String,
        chosenName: String?,
        isBusy: Bool? = nil,
        startedAt: Date = .distantPast,
        lastUsedAt: Date? = nil,
        configDir: String = NSHomeDirectory() + "/.claude"
    ) {
        self.pid = pid
        self.sessionId = sessionId
        self.chosenName = chosenName
        self.isBusy = isBusy
        self.startedAt = startedAt
        self.lastUsedAt = lastUsedAt ?? startedAt
        self.configDir = configDir
    }

    /// `nameSource` is "user" for `--name` and `/rename`. Anything else
    /// ("derived", or a value we don't know) is treated as automatic.
    public static func parse(_ data: Data, configDir: String) -> SessionFile? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = json["pid"] as? Int,
              let sessionId = json["sessionId"] as? String else { return nil }
        var chosenName: String?
        if json["nameSource"] as? String == "user", let raw = json["name"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { chosenName = trimmed }
        }
        let isBusy: Bool?
        switch json["status"] as? String {
        case "busy":          isBusy = true
        // "shell": the turn is over, a background shell still runs.
        case "idle", "shell": isBusy = false
        default:              isBusy = nil
        }
        func date(_ key: String) -> Date? { (json[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } }
        return SessionFile(
            pid: pid,
            sessionId: sessionId,
            chosenName: chosenName,
            isBusy: isBusy,
            startedAt: date("startedAt") ?? .distantPast,
            lastUsedAt: [date("startedAt"), date("sessionSince"), date("promptedAt")].compactMap { $0 }.max(),
            configDir: configDir
        )
    }

    /// Session files from every Claude config dir in `home` (`.claude`,
    /// plus siblings like `.claude-work` used via `CLAUDE_CONFIG_DIR`),
    /// oldest first, so the newest wins when a stale file left by a
    /// crashed process shares its pid with a live one.
    public static func loadAll(home: String = NSHomeDirectory()) -> [SessionFile] {
        let fm = FileManager.default
        let configDirs = ((try? fm.contentsOfDirectory(atPath: home)) ?? [])
            .filter { $0 == ".claude" || $0.hasPrefix(".claude-") }
        var files: [SessionFile] = []
        for dir in configDirs {
            let configDir = "\(home)/\(dir)"
            let sessions = "\(configDir)/sessions"
            for name in (try? fm.contentsOfDirectory(atPath: sessions)) ?? [] where name.hasSuffix(".json") {
                if let data = fm.contents(atPath: "\(sessions)/\(name)"), let file = parse(data, configDir: configDir) {
                    files.append(file)
                }
            }
        }
        return files.sorted { $0.startedAt < $1.startedAt }
    }
}
