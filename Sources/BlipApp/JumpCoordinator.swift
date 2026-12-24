// Takes the user to the pane a session runs in: selects it in tmux or
// Rex, then brings the terminal app to the foreground so they can start
// typing at once, without an app-switch chord.
import AppKit
import Foundation
import BlipCore

@MainActor
final class JumpCoordinator {
    private let model: AppModel
    private var rexJump: Task<Void, Never>?
    /// Counts jumps, so a slow one notices that it was overtaken.
    private var jumps = 0

    /// Bundle IDs of terminals likely to host a tmux session, in
    /// preferred-order. The first one that's currently running gets
    /// activated after the tmux switch.
    private static let terminalBundleIds = [
        "com.mitchellh.ghostty",     // Ghostty
        "com.googlecode.iterm2",     // iTerm2
        "io.alacritty",              // Alacritty
        "net.kovidgoyal.kitty",      // kitty
        "com.apple.Terminal",        // Apple Terminal
        "dev.warp.Warp-Stable",      // Warp
    ]

    init(model: AppModel) { self.model = model }

    /// Selects the originating pane AND brings its terminal app to the
    /// foreground. Routes by the focused entry's shape, applied uniformly
    /// across `.sessions`, `.preview`, `.stack`, and the other passive
    /// surfaces. The caller closes the notch.
    ///   - entry with a pane (`tmuxPane` set): select it by its id.
    ///   - bg entry (no `tmuxPane`, id is a session UUID): open a
    ///     fresh tmux window or Rex tab running
    ///     `claude attach <short>` and switch to it. Otherwise the cwd
    ///     fallback below would match an unrelated interactive pane that
    ///     happens to share the bg session's cwd.
    ///   - cwd fallback: last resort when no entry is resolved or the
    ///     entry-based routes can't reach a usable target.
    func jumpToOriginating() {
        jumps += 1
        if let entry = model.currentJumpEntry() {
            if let paneId = entry.tmuxPane {
                if jump(toPane: paneId) { return }
            } else if !entry.id.hasPrefix("tmux:"), entry.id.contains("-") {
                if let view = model.sessions.attachView(of: entry.id), jump(toPane: view) { return }
                attachBackground(shortId: String(entry.id.prefix(8)))
                return
            }
        } else if let paneId = model.orphanedJumpPane, jump(toPane: paneId) {
            return
        }
        let cwd: String?
        switch model.state {
        case .stack:    cwd = model.focusedStackCwd ?? model.lastCwd
        case .sessions: cwd = model.focusedSessionCwd ?? model.lastCwd
        default:        cwd = model.lastCwd
        }
        guard let cwd else {
            FileHandle.standardError.write(Data("[blip] jump: no cwd recorded yet\n".utf8))
            return
        }
        do {
            let jumped = try TmuxTargeter.jump(cwd: cwd)
            if jumped {
                activateTerminal()
                model.dismiss()
            } else {
                FileHandle.standardError.write(
                    Data("[blip] jump: no tmux pane matches cwd=\(cwd)\n".utf8)
                )
            }
        } catch {
            FileHandle.standardError.write(
                Data("[blip] jump: tmux failed — \(error)\n".utf8)
            )
        }
    }

    /// False when the pane is gone from tmux, so the caller can look for
    /// the session's folder instead.
    private func jump(toPane paneId: String) -> Bool {
        if TerminalPane.isRex(paneId) {
            inRex {
                do {
                    try RexClient.live.focus(block: paneId)
                } catch {
                    // Hidden in a popup, just closed, or Rex takes no
                    // commands. It is still the right app; a tmux pane
                    // with the same folder isn't.
                    Self.log("\(error.localizedDescription)")
                }
                return true
            }
            return true
        }
        guard (try? TmuxTargeter.jump(paneId: paneId)) == true else { return false }
        activateTerminal()
        model.dismiss()
        return true
    }

    /// Opens `claude attach` in the terminal in use. When that fails there
    /// is nowhere else to go: a pane in the same folder is another session.
    private func attachBackground(shortId: String) {
        let tmuxIsOpen = TmuxShell.hasClient()
        guard RexClient.isInstalled, !tmuxIsOpen || runningRex?.isActive == true else {
            return attachInTmux(shortId: shortId)
        }
        inRex {
            do {
                if let problem = try RexClient.live.attachBackground(shortId: shortId) {
                    Self.log("opened a tab for \(shortId), but Rex didn't go to it: \(problem.localizedDescription)")
                }
                return true
            } catch {
                Self.log("attaching \(shortId) in Rex failed: \(error.localizedDescription)")
                return false
            }
        } otherwise: { [weak self] in
            if tmuxIsOpen { self?.attachInTmux(shortId: shortId) }
        }
    }

    private func attachInTmux(shortId: String) {
        // Without a client the window would open unseen.
        guard TmuxShell.hasClient() else { return Self.log("no terminal is open to attach \(shortId) in") }
        do {
            _ = try TmuxTargeter.attachBackground(shortId: shortId)
            activateTerminal()
        } catch {
            Self.log("attaching \(shortId) in tmux failed: \(error)")
        }
    }

    /// Brings Rex to the front and runs `work` off the main thread, where
    /// a stuck Rex server can't freeze the notch. A jump made in the
    /// meantime, to Rex or tmux, takes over: the user ends there.
    private func inRex(_ work: @escaping @Sendable () -> Bool, otherwise: @escaping @MainActor () -> Void = {}) {
        let jump = jumps, previous = rexJump
        // First, because an app without a window can't go to a tab. When it
        // is closed it comes last and opens on the tab chosen meanwhile.
        let wasRunning = runningRex != nil
        if wasRunning { openRex() }
        rexJump = Task { @MainActor in
            await previous?.value
            guard jump == jumps else { return }
            let arrived = await Task.detached(priority: .userInitiated, operation: work).value
            guard jump == jumps else { return }
            if !arrived { otherwise() } else if !wasRunning { openRex() }
        }
    }

    private var runningRex: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: RexClient.bundleIdentifier).first
    }

    /// Like a click in the Dock: starts the app, or brings it to the front
    /// and gives it back its window. Rex keeps its sessions running while
    /// the app is closed.
    private func openRex() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RexClient.bundleIdentifier) else {
            return Self.log("the Rex app is not installed")
        }
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }

    private nonisolated static func log(_ message: String) {
        FileHandle.standardError.write(Data("[blip] jump: \(message)\n".utf8))
    }

    /// Brings the most-recently-used running terminal app forward.
    /// `tmux switch-client` only changes which session/window/pane the
    /// tmux client points at — it doesn't change OS-level focus.
    private func activateTerminal() {
        let running = NSWorkspace.shared.runningApplications
        for bundleId in Self.terminalBundleIds {
            if let app = running.first(where: { $0.bundleIdentifier == bundleId }) {
                app.activate(options: [.activateAllWindows])
                return
            }
        }
        FileHandle.standardError.write(
            Data("[blip] jump: no known terminal running — focus stays put\n".utf8)
        )
    }
}
