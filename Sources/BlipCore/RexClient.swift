// Talks to the Rex terminal through its `rex` command. Rex calls a pane a
// block and a tab a window.
import Foundation

public struct RexClient: Sendable {
    public static let bundleIdentifier = "com.superlogical.rex"
    public static let live = RexClient(run: { args in
        guard isInstalled else { throw RexError.notInstalled }
        // Looking must never start a server, and a stuck one must not
        // hold up the notch.
        return try tool.run(["--autostart=false", "--timeout", "2s"] + args)
    })

    private static let tool = CommandLineTool("rex", candidates: [
        "/opt/homebrew/bin/rex",
        "/usr/local/bin/rex",
        NSHomeDirectory() + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    ])

    public static var isInstalled: Bool { tool.path != nil }

    let run: @Sendable ([String]) throws -> String

    public func isRunning() -> Bool { (try? run(["ls"])) != nil }

    /// Shows the pane in the app. Throws what kept it from getting all the
    /// way there: the pane is gone, or hidden in a popup and so in no tab,
    /// or the app doesn't take commands (its Remote Control setting).
    public func focus(block: String) throws {
        let session = try inspect(block: block)
        guard let (window, layer) = session.place(of: block) else { throw RexError.notInATab(block) }
        if layer.state == "minimized", let id = layer.layer_id {
            _ = try run([
                "api", "call", "-s", session.session_id, "session.set_layer_state",
                #"{"session_id":"\#(session.session_id)","layer_id":"\#(id)","state":"normal"}"#,
            ])
        }
        // The app doesn't follow a tab chosen on the server, so tell it.
        // If it refuses, leave the server's active tab alone: it has to
        // stay the one on screen, or `isFocused` would be wrong.
        do {
            try show(window: window.window_id, session: session.session_id)
        } catch RexError.noApp {
            // Closed. It opens on the server's active tab.
        }
        // Then the pane, in case the tab is split.
        _ = try run(["focus", "-s", block, block])
    }

    /// Whether the pane is the focused one of the tab the app shows. Rex
    /// doesn't tell which of several sessions is on screen, so then the
    /// answer is no: better one notch too many than a missed reply.
    public func isFocused(block: String) -> Bool {
        guard let session = try? inspect(block: block), session.hasFocus(on: block),
              let apps = try? appsOnThisMac(), !apps.isEmpty else { return false }
        return apps.allSatisfy { $0.session_ids == [session.session_id] }
    }

    /// Opens a tab running `claude attach` in the session the app shows.
    /// Returns why the app didn't go to the tab, if it didn't: the tab is
    /// there all the same.
    public func attachBackground(shortId: String) throws -> Error? {
        struct Created: Decodable { let window_id: String }
        struct Sessions: Decodable {
            struct Session: Decodable { let session_id: String }
            let sessions: [Session]
        }
        // With the app closed, any session: it opens on the active tab.
        let shown = try appsOnThisMac().lazy.compactMap(\.session_ids?.first).first
        guard let session = try shown ?? (decode(["ls", "--json"]) as Sessions).sessions.first?.session_id else {
            throw RexError.noSession
        }
        // Longer than the usual limit: giving up on a tab that opens after
        // all would leave the session open twice.
        let created: Created = try decode([
            "window", "new", "claude", "-s", session, "--focus=\(shown == nil)", "--json", "--timeout", "15s",
            "--", ClaudeBinary.resolved(), "attach", shortId,
        ])
        guard shown != nil else { return nil }
        do { try show(window: created.window_id, session: session) } catch { return error }
        return nil
    }

    // MARK: -

    private func show(window: String, session: String) throws {
        let apps = try appsOnThisMac()
        guard let app = apps.first(where: { $0.session_ids?.contains(session) == true }) ?? apps.first else { throw RexError.noApp }
        let select = ["-C", app.client_id, "do", "session.select", "session_id=\(session)", "window_id=\(window)"]
        do {
            _ = try run(select)
        } catch {
            // An app that is just reopening its window needs a moment.
            usleep(500_000)
            _ = try run(select)
        }
    }

    /// Rex on an iPhone or another Mac is connected too, over the network.
    private func appsOnThisMac() throws -> [App] {
        struct List: Decodable { let clients: [App] }
        let list: List = try decode(["client", "ls", "--json"])
        return list.clients.filter { $0.info?.kind == "app" && $0.principal?.transport == "unix" }
    }

    /// A client in `rex client ls --json`.
    private struct App: Decodable {
        struct Info: Decodable { let kind: String? }
        struct Principal: Decodable { let transport: String? }
        let client_id: String
        let info: Info?
        let principal: Principal?
        /// The sessions it is attached to, on screen or not.
        let session_ids: [String]?
    }

    /// A block id also names the session that holds it.
    private func inspect(block: String) throws -> RexSession {
        try decode(["session", "inspect", block, "--json"])
    }

    private func decode<T: Decodable>(_ args: [String]) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(try run(args).utf8))
    }
}

/// The parts of `rex session inspect --json` blip needs.
struct RexSession: Decodable {
    struct Window: Decodable {
        struct Layer: Decodable {
            struct Block: Decodable { let block_id: String }
            let layer_id: String?
            /// "minimized" for a floating pane put away.
            let state: String?
            let blocks: [Block]?
        }
        let window_id: String
        let focused_block_id: String?
        let layers: [Layer]?
    }
    let session_id: String
    let active_window_id: String?
    let windows: [Window]

    func hasFocus(on block: String) -> Bool {
        windows.contains { $0.window_id == active_window_id && $0.focused_block_id == block }
    }

    func place(of block: String) -> (Window, Window.Layer)? {
        for window in windows {
            for layer in window.layers ?? [] where layer.blocks?.contains(where: { $0.block_id == block }) == true {
                return (window, layer)
            }
        }
        return nil
    }
}

enum RexError: Error, LocalizedError {
    case notInstalled, noApp, noSession, notInATab(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:          return "rex is not installed"
        case .noApp:                 return "the Rex app is not connected"
        case .noSession:             return "Rex has no session"
        case .notInATab(let block):  return "\(block) is in no tab (a hidden popup)"
        }
    }
}
