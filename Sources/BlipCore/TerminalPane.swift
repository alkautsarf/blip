// Which terminal pane a Claude session runs in. blip carries the id
// around as a plain string: "%42" is a tmux pane, "block:…" a Rex pane.
// Neither ever changes while the pane lives.
import Foundation

public enum TerminalPane {
    /// Reads the environment of a hook or of a Claude process. Each
    /// terminal leaks its variables to what is started from it, so go by
    /// TERM_PROGRAM, which the innermost terminal sets.
    public static func id(in environment: [String: String]) -> String? {
        if environment["TERM_PROGRAM"] == "rex", let block = environment["REX_BLOCK"], isRex(block) { return block }
        guard let pane = environment["TMUX_PANE"], !pane.isEmpty else { return nil }
        return pane
    }

    public static func isRex(_ id: String) -> Bool { id.hasPrefix("block:") }

    /// What the session list calls the terminal.
    public static func terminalName(of id: String) -> String { isRex(id) ? "rex" : "tmux" }
}
