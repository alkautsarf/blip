// Single source of truth for the notch UI. SwiftUI views observe this
// and re-render on @Published changes. Hook events update this through
// `apply(stop:)` / `present(question:)`; hotkeys mutate via the
// `advance` / `dismiss` family.
import AppKit
import Combine
import SwiftUI
import BlipCore

@MainActor
final class AppModel: ObservableObject {
    // MARK: - Published UI state

    @Published var state: ShapeState = .idle {
        didSet { handlePassiveDismiss(oldState: oldValue, newState: state) }
    }
    @Published var hovering: Bool = false
    @Published var focusedOption: Int = 0
    @Published var focusedStackEntry: Int = 0
    @Published var previewScrollAnchor: Int = 0
    /// Measured natural height of the preview/expand body content, used
    /// to size the panel surface exactly so there's no gap below the
    /// footer. 0 = not yet measured (estimator fallback runs).
    @Published var measuredPreviewHeight: CGFloat = 0
    @Published var displayTarget: DisplayTarget = .main
    @Published var notchSize: CGSize = .init(width: 224, height: 38)
    @Published var hasHardwareNotch: Bool = false
    @Published var screen: NSScreen? = nil

    /// Live count of working sessions. Drives the right-side badge.
    var liveSessionCount: Int { max(1, sessions.count(working: true)) }

    /// True whenever any registered session is still generating — lets
    /// the pet stay in "typing" regardless of which UI state the notch
    /// is in (e.g. the user jumped to idle while Claude keeps working).
    /// Backed by `sessions.activeIds`, which the periodic reconciler
    /// computes from transcript mtime + pid liveness (not the fragile
    /// hook state alone).
    var anySessionWorking: Bool { !sessions.activeIds.isEmpty }

    /// The session registry — used for stack rendering and cross-session
    /// jump-to-tmux when multiple sessions are pinging concurrently.
    let sessions = SessionRegistry()

    /// Forward SessionRegistry publishes (entries / activeIds changes)
    /// up to AppModel so SwiftUI views observing only AppModel still
    /// re-render when the registry changes — without making callers
    /// observe both.
    private var sessionsSubscription: AnyCancellable?

    // MARK: - Pet

    let pet = PetActor()
    /// When the most recent prompt was sent, and by which session.
    private var lastPrompt: (sessionId: String, at: Date)?
    /// The most recent turn that ended in an API error.
    private var lastFailure: (sessionId: String, at: Date)?

    init() {
        // Every tool call in every session touches `entries`, and only
        // the open list shows them. `activeIds` drives the pet and badge.
        sessionsSubscription = Publishers.Merge(
            sessions.$activeIds.map { _ in true },
            sessions.$entries.map { [weak self] _ in self?.state == .sessions }
        )
        .filter { $0 }
        .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // MARK: - Last-event bookkeeping

    @Published private(set) var lastTurnText: String = "Claude finished. Preview of last assistant turn would render here."
    @Published private(set) var sessionTag: String = "main"
    @Published private(set) var lastCwd: String? = nil
    @Published private(set) var lastSessionId: String? = nil
    @Published private(set) var lastTranscriptPath: String? = nil
    @Published private(set) var notificationMessage: String? = nil
    /// Originating tmux pane for whatever passive surface is currently
    /// displayed (peek/preview/stack). Drives the focus-aware dismiss —
    /// when the user switches to this pane, the notch clears itself.
    @Published private(set) var lastTmuxPane: String? = nil
    /// 12-second safety-net timeout that dismisses passive surfaces
    /// (peek/preview/stack) so abandoned content doesn't squat on
    /// the notch forever. Cancelled on every state transition.
    private var passiveDismissTask: Task<Void, Never>? = nil
    /// Polls every 3s while a passive surface is displayed; clears it
    /// the moment the originating tmux pane gets focus. Runs in
    /// parallel with the 12s timeout task — whichever fires first wins.
    private var passiveFocusTask: Task<Void, Never>? = nil

    /// Frozen snapshot of the session entries at the moment `.stack`
    /// was entered. Keeps the view stable while the user navigates —
    /// otherwise the 5s concurrent-window filter would age entries out
    /// mid-navigation and cards would vanish.
    @Published private(set) var stackSnapshot: [SessionRegistry.Entry] = []

    /// Expand toggle for the focused carousel card — Space in `.stack`
    /// flips this to render the focused session's full reply.
    @Published var stackExpanded: Bool = false

    // MARK: - Active question (set by AskUserQuestion command)

    @Published private(set) var currentQuestion: PendingQuestion? = nil

    /// Active picker — captures the question(s) plus the callback that
    /// will fire when the user picks (sending the answer back through
    /// the bridge).
    struct PendingQuestion {
        let request: AskUserQuestionRequest
        let respond: (AskUserQuestionResponse) -> Void
    }

    // MARK: - Display fallbacks (used when no real question is active)

    var displayedOptions: [String] {
        guard let q = currentQuestion?.request.input.questions.first else {
            return Self.demoOptions
        }
        return q.options.map(\.label)
    }

    var displayedQuestionHeader: String {
        currentQuestion?.request.input.questions.first?.header ??
            currentQuestion?.request.input.questions.first?.questionText ??
            "pick"
    }

    private static let demoOptions = ["ship it", "one more pass", "roll back"]

    // MARK: - Derived

    var isOpened: Bool {
        switch state {
        case .preview, .expand, .question, .stack, .peek, .sessions: return true
        default: return false
        }
    }

    /// All tracked sessions, working ones first, for
    /// rendering the `.sessions` overview. Unlike the stack state,
    /// nothing is filtered — includes finished sessions and working
    /// sessions with no completed turn yet.
    var sessionsOverview: [SessionRegistry.Entry] {
        SessionRegistry.overviewOrder(sessions.entries, activeIds: sessions.activeIds, rank: sessionsRank)
    }

    /// Row order by recency, frozen when the overview opens. Tool calls
    /// refresh `lastPing` constantly, so a live recency sort would keep
    /// shuffling rows under the user; this way a row only moves when
    /// its session starts or stops working.
    private var sessionsRank: [String: Int] = [:]

    /// The focused row, by `rowKey` so the focus stays on its session
    /// when the order changes.
    @Published private var focusedSessionKey: String?
    /// The session behind that row, to find it again in another pane.
    private var focusedSessionId: String?
    private var focusedSessionPosition: Int = 0

    func focusedSessionIndex(in list: [SessionRegistry.Entry]) -> Int {
        list.firstIndex { $0.id == focusedSessionId } ?? list.firstIndex { $0.rowKey == focusedSessionKey } ?? 0
    }

    private func focusSession(_ entry: SessionRegistry.Entry, at position: Int) {
        focusedSessionKey = entry.rowKey
        focusedSessionId = entry.id
        focusedSessionPosition = position
    }

    /// Call after a reconcile: if the focused session is gone, focus
    /// its neighbour instead of whichever row is on top.
    func refreshSessionFocus() {
        guard state == .sessions else { return }
        let list = sessionsOverview
        guard !list.isEmpty else { return }
        let known = list.contains { $0.id == focusedSessionId || $0.rowKey == focusedSessionKey }
        let idx = known ? focusedSessionIndex(in: list) : min(focusedSessionPosition, list.count - 1)
        focusSession(list[idx], at: idx)
    }
    var hidesClosedSurfaceChrome: Bool { state == .dormant }
    var hasClosedPresence: Bool { !hidesClosedSurfaceChrome }
    var requiresAttention: Bool { state == .question }
    var scoutTint: Color { ScoutTint.forState(state) }

    /// First paragraph of the last turn, hard-capped at 280 chars + "…".
    /// Short replies render whole; long ones truncate to a glanceable
    /// snippet. The notch renders this by default — expand reveals the
    /// rest.
    var previewSnippet: String {
        Self.snippet(from: lastTurnText, maxChars: Self.snippetCharCap)
    }

    /// True when the snippet truncates the full reply — i.e. expand
    /// actually reveals something new. Used to gate the ⌃⌥ Space
    /// toggle + the "expand" footer hint.
    var canExpand: Bool { previewSnippet != lastTurnText }

    static let snippetCharCap: Int = 280

    static func snippet(from full: String, maxChars: Int) -> String {
        guard !full.isEmpty else { return full }
        let firstParagraph = full.components(separatedBy: "\n\n").first ?? full
        if firstParagraph.count <= maxChars { return firstParagraph }
        // Word-boundary truncation so we don't slice mid-word.
        let cutoff = firstParagraph.index(firstParagraph.startIndex, offsetBy: maxChars)
        var truncated = String(firstParagraph[..<cutoff])
        if let lastSpace = truncated.lastIndex(of: " ") {
            truncated = String(truncated[..<lastSpace])
        }
        return truncated + "…"
    }

    // MARK: - State mutations

    func dismiss() {
        // If a question is pending, treat dismiss as user opting out.
        if let q = currentQuestion {
            q.respond(AskUserQuestionResponse(answers: [], dismissed: true))
            currentQuestion = nil
        }
        transitionAfterPickerResolved(orFallback: .idle)
    }

    /// Unconditional close — for user actions that explicitly clear the
    /// notch (like jump-to-tmux). Skips the picker-recovery logic that
    /// would otherwise re-open a preview for any session that pinged in
    /// the concurrent window.
    func hardDismiss() {
        if let q = currentQuestion {
            q.respond(AskUserQuestionResponse(answers: [], dismissed: true))
            currentQuestion = nil
        }
        stackSnapshot = []
        stackExpanded = false
        state = .idle
    }

    /// Used after a jump from preview/expand — closes the notch and
    /// removes the session from the registry so a subsequent event
    /// doesn't re-stack it. Working sessions are NOT removed so the pet
    /// can keep typing while Claude finishes generating in the
    /// jumped-to terminal — the only way to get rid of that entry is
    /// the session actually completing (Stop), which updates it in
    /// place and keeps the re-surface behavior intact.
    func jumpDismiss() {
        if let sid = lastSessionId,
           let entry = sessions.entry(forId: sid),
           !entry.working {
            sessions.remove(sessionId: sid)
        }
        hardDismiss()
    }

    /// Toggles the focused stack card between snippet and full reply.
    /// Resets measurement so the panel re-sizes to the new body.
    func toggleStackExpand() {
        stackExpanded.toggle()
        measuredPreviewHeight = 0
    }

    /// Called after ⌃⌥ Enter in the stack: jump already happened, now
    /// drop the focused card and keep the rest visible. Also removes
    /// the jumped-to entry from the session registry so a subsequent
    /// event can't re-stack it.
    func collapseFocusedFromStack() {
        guard state == .stack else {
            hardDismiss()
            return
        }
        let entries = stackEntries
        guard !entries.isEmpty else {
            hardDismiss()
            return
        }
        let idx = min(focusedStackEntry, entries.count - 1)
        let jumpedTo = entries[idx]
        sessions.remove(sessionId: jumpedTo.id)

        var remaining = entries
        remaining.remove(at: idx)

        stackExpanded = false
        measuredPreviewHeight = 0

        if remaining.count >= 2 {
            stackSnapshot = remaining
            focusedStackEntry = min(idx, remaining.count - 1)
            // state stays .stack
        } else if remaining.count == 1 {
            let only = remaining[0]
            stackSnapshot = []
            lastSessionId = only.id
            lastCwd = only.cwd
            lastTmuxPane = only.tmuxPane
            lastTranscriptPath = only.transcriptPath
            lastTurnText = only.lastTurnText
            sessionTag = only.sessionTag
            resetPreviewScroll()
            state = .preview
        } else {
            hardDismiss()
        }
    }

    /// What the pet should be doing now. Asked on every tick, so moods
    /// that wear off need no timer.
    func petScene(now: Date = Date()) -> PetScene {
        PetScene(mood: petMood(now: now), lane: petLane, isOpen: isOpened)
    }

    private func petMood(now: Date) -> PetMood {
        if state == .question || state == .peek { return .wait }
        switch state {
        case .preview, .expand, .stack: return .read
        default: break
        }
        if let lastFailure, now.timeIntervalSince(lastFailure.at) < 30 { return .error }
        if sessions.activeIds.count > 1 { return .many }
        guard anySessionWorking || state == .working else { return .idle }
        // One round of the thinking animation, then to the laptop.
        if let lastPrompt, now.timeIntervalSince(lastPrompt.at) < 6 { return .think }
        return .type
    }

    /// The closed pill is the pet's to walk through while nothing works.
    /// On a notched Mac it passes behind the cutout and comes out on the
    /// other side.
    var petLane: CGFloat {
        guard state == .idle, !anySessionWorking else { return 0 }
        return max(40, NotchView.closedWidth(for: self) - 2 * NotchView.petInset - PetArt.bodyWidth)
    }

    func moveFocus(_ delta: Int) {
        switch state {
        case .stack:
            let n = stackEntries.count
            guard n > 0 else { return }
            focusedStackEntry = ((focusedStackEntry + delta) % n + n) % n
            // New card = fresh expand state + fresh measurement.
            stackExpanded = false
            measuredPreviewHeight = 0
        case .preview, .expand:
            // J/K scroll the preview body. The view clamps the value
            // when binding to ScrollViewReader, so we don't need to
            // know paragraph counts here.
            previewScrollAnchor = max(0, previewScrollAnchor + delta)
        case .sessions:
            let list = sessionsOverview
            let n = list.count
            guard n > 0 else { return }
            let next = ((focusedSessionIndex(in: list) + delta) % n + n) % n
            focusSession(list[next], at: next)
        default:
            let n = displayedOptions.count
            guard n > 0 else { return }
            focusedOption = ((focusedOption + delta) % n + n) % n
        }
    }

    /// Toggle the sessions overview open/closed. When opening, focus is
    /// reset to the top (most recent session).
    func toggleSessionsOverview() {
        if state == .sessions {
            hardDismiss()
            return
        }
        sessionsRank = [:]
        let list = sessionsOverview
        guard !list.isEmpty else { return }
        let byRecency = SessionRegistry.overviewOrder(list, activeIds: [], rank: [:])
        for (rank, entry) in byRecency.enumerated() {
            sessionsRank[entry.rowKey] = rank
            sessionsRank[entry.id] = rank
        }
        focusSession(list[0], at: 0)
        measuredPreviewHeight = 0
        state = .sessions
    }

    /// The currently-focused entry in `.sessions` state, used by the
    /// jump hotkey to decide which routing strategy applies (paneId for
    /// tmux-anchored rows, `claude attach` for bg rows, cwd matching
    /// as last-ditch fallback).
    func focusedSessionEntry() -> SessionRegistry.Entry? {
        let list = sessionsOverview
        guard !list.isEmpty else { return nil }
        return list[focusedSessionIndex(in: list)]
    }

    /// The entry the jump hotkey should target given the current UI
    /// surface. `.sessions` uses the focused overview row; `.stack`
    /// uses the focused carousel card; passive surfaces
    /// (`.preview`/`.expand`/`.peek`) resolve via `lastSessionId` so
    /// auto-surfaced rows route the same way as overview picks.
    func currentJumpEntry() -> SessionRegistry.Entry? {
        switch state {
        case .sessions:
            return focusedSessionEntry()
        case .stack:
            let entries = stackEntries
            guard !entries.isEmpty else { return nil }
            return entries[min(focusedStackEntry, entries.count - 1)]
        case .preview, .expand, .peek, .question:
            guard let id = lastSessionId else { return nil }
            return sessions.entry(forId: id)
        default:
            return nil
        }
    }

    /// Pane to jump to without an entry: the surfaced session has already
    /// left the registry (a finished `claude -p` child, or one replaced by
    /// /clear), or the notch is closed and the last session is meant. A
    /// cwd can't tell apart sessions sharing a repo.
    var orphanedJumpPane: String? {
        switch state {
        case .preview, .expand, .peek: return currentJumpEntry() == nil ? lastTmuxPane : nil
        case .idle, .working:          return lastSessionId.flatMap { sessions.entry(forId: $0)?.tmuxPane }
        default:                       return nil
        }
    }

    var focusedSessionCwd: String? { focusedSessionEntry()?.cwd }

    var focusedSessionPaneId: String? { focusedSessionEntry()?.tmuxPane }

    /// Reset scroll anchor + measured height when a new preview lands.
    /// Without this we inherit the previous reply's scroll position
    /// AND its measured panel height (causing a frame of bad sizing).
    func resetPreviewScroll() {
        previewScrollAnchor = 0
        measuredPreviewHeight = 0
    }

    /// Sessions that pinged within the concurrent window — most recent first.
    /// Once in `.stack`, we render the frozen snapshot so navigation
    /// doesn't cause cards to drop out when the 5s window elapses.
    var stackEntries: [SessionRegistry.Entry] {
        state == .stack ? stackSnapshot : sessions.recentEntries()
    }

    /// The currently-focused stack entry, used by jump-to-tmux when in
    /// `.stack` state to override the per-event lastCwd.
    var focusedStackCwd: String? {
        let entries = stackEntries
        guard !entries.isEmpty else { return nil }
        return entries[min(focusedStackEntry, entries.count - 1)].cwd
    }

    /// Picks option at `index` (0-based) and resolves the active picker
    /// if there is one. No-op if index is out of range.
    func pickOption(at index: Int) {
        let options = displayedOptions
        guard index >= 0, index < options.count else { return }
        focusedOption = index
        confirmPick()
    }

    /// Confirms the currently-focused option for the active picker.
    func confirmPick() {
        guard let q = currentQuestion else { return }
        let options = displayedOptions
        guard focusedOption < options.count else { return }
        q.respond(AskUserQuestionResponse(answers: [[options[focusedOption]]]))
        currentQuestion = nil
        transitionAfterPickerResolved(orFallback: .idle)
    }

    /// After a picker resolves, if events stacked up while we were
    /// holding the picker, surface them. Otherwise drop to fallback.
    private func transitionAfterPickerResolved(orFallback fallback: ShapeState) {
        let recent = sessions.recentEntries()
        guard let latest = recent.first else {
            state = fallback
            return
        }
        // Restore preview/stack context from the most recent session.
        lastSessionId = latest.id
        lastCwd = latest.cwd
        lastTmuxPane = latest.tmuxPane
        lastTranscriptPath = latest.transcriptPath
        lastTurnText = latest.lastTurnText
        sessionTag = latest.sessionTag
        resetPreviewScroll()
        if recent.count >= 2 {
            stackSnapshot = recent
            focusedStackEntry = 0
            state = .stack
        } else if !latest.lastTurnText.isEmpty {
            stackSnapshot = []
            state = .preview
        } else {
            stackSnapshot = []
            state = fallback
        }
    }

    // MARK: - Event ingress (called from BridgeListener)

    func apply(stop event: StopHookEvent, lastText: String?, outputTokens: Int, suppressed: Bool = false) {
        recovered(event.sessionId)
        let resolvedText = lastText ?? "(no assistant text in transcript yet)"

        // Token count arrives via applyTokenCount() later (slow on huge
        // transcripts — don't gate the UI update on it).
        let milestoneCrossed = sessions.recordStop(
            sessionId: event.sessionId,
            cwd: event.cwd,
            transcriptPath: event.transcriptPath,
            lastTurnText: resolvedText,
            tmuxPane: event.tmuxPane,
            cumulativeOutputTokens: outputTokens
        )
        sessions.recomputeActivity()
        if milestoneCrossed { pet.celebrate(.milestone) }

        // ── Picker priority ───────────────────────────────────────────
        // If the user is currently answering an AskUserQuestion (or
        // approving a plan), don't override the picker. The event is
        // still recorded in the registry, so when the user resolves
        // the picker we can surface whatever stacked up.
        guard state != .question else { return }
        // While others keep working, only a turn the notch shows counts.
        if !suppressed || !anySessionWorking { pet.celebrate(.done) }

        // ── Focus suppression ─────────────────────────────────────────
        // The user is already looking at this session's tmux pane on
        // the active terminal — skip the notch surface so we don't
        // interrupt work they're already watching. Registry still
        // tracks the completion for future concurrent detection, and
        // state flips back to idle so the pet doesn't stay in
        // .working (UserPromptSubmit bumped it there, and we never
        // reached the .preview transition below to clear it).
        if suppressed {
            FileHandle.standardError.write(Data(
                "[AppModel] apply(stop) SUPPRESSED — pane=\(event.tmuxPane ?? "?") focused\n".utf8
            ))
            if state == .working { state = .idle }
            return
        }

        lastSessionId = event.sessionId
        lastCwd = event.cwd
        lastTmuxPane = event.tmuxPane
        lastTranscriptPath = event.transcriptPath
        lastTurnText = resolvedText
        sessionTag = sessions.displayTag(sessionId: event.sessionId, cwd: event.cwd)

        resetPreviewScroll()
        // If a previous session pinged within the concurrent window, go
        // to .stack instead of .preview so the user sees both at once.
        let recent = sessions.recentEntries()
        let tags = recent.map(\.sessionTag).joined(separator: ",")
        FileHandle.standardError.write(Data(
            "[AppModel] apply(stop) session=\(sessionTag) recent=\(recent.count) [\(tags)]\n".utf8
        ))
        if recent.count >= 2 {
            stackSnapshot = recent
            focusedStackEntry = 0
            state = .stack
        } else {
            stackSnapshot = []
            state = .preview
        }
    }

    /// Surfaces a Notification event (e.g. Claude waiting on permission)
    /// as a brief `.peek` with the message. Notifications mean
    /// "Claude is waiting on the human" — NOT "Claude is working" —
    /// so we don't flip the working flag. Just ensures the session
    /// is in the registry so it's visible in the overview.
    func apply(notification event: NotificationEvent) {
        sessions.recordSessionStart(
            sessionId: event.sessionId,
            cwd: event.cwd,
            tmuxPane: event.tmuxPane
        )
        notificationMessage = event.message
        lastSessionId = event.sessionId
        lastCwd = event.cwd
        sessionTag = sessions.displayTag(sessionId: event.sessionId, cwd: event.cwd)

        // Don't displace picker/preview/expand/stack — they're more
        // important. Just keep the message in state; peek shows it next
        // time we're idle.
        switch state {
        case .question, .preview, .expand, .stack:
            break
        default:
            state = .peek
        }

        lastTmuxPane = event.tmuxPane
    }

    /// Arms a 12s timeout + focus-poll pair when entering a passive
    /// surface (peek / preview / stack). Expand, question, sessions,
    /// working, idle skip auto-dismiss — they're either actively-read,
    /// user-driven, or already closed.
    private func handlePassiveDismiss(oldState: ShapeState, newState: ShapeState) {
        passiveDismissTask?.cancel()
        passiveFocusTask?.cancel()
        passiveDismissTask = nil
        passiveFocusTask = nil

        let surfaces: Set<ShapeState> = [.peek, .preview, .stack]
        guard surfaces.contains(newState) else { return }

        let armedState = newState
        let armedPane = lastTmuxPane
        FileHandle.standardError.write(Data(
            "[AppModel] passive-dismiss armed — state=\(armedState) pane=\(armedPane ?? "nil")\n".utf8
        ))
        passiveDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            FileHandle.standardError.write(Data(
                "[AppModel] passive-dismiss timeout — state=\(state)\n".utf8
            ))
            clearPassive(armedFor: armedState)
        }
        if let armedPane, !armedPane.isEmpty {
            passiveFocusTask = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { return }
                    // Same two-layer (terminal frontmost + pane active)
                    // check BridgeListener uses to suppress Stop surfaces.
                    if await TerminalFocusDetector.shouldSuppress(paneId: armedPane) {
                        FileHandle.standardError.write(Data(
                            "[AppModel] passive-dismiss focus-match — state=\(self.state)\n".utf8
                        ))
                        clearPassive(armedFor: armedState)
                        return
                    }
                }
            }
        }
    }

    /// Shared exit for passive-surface dismiss. Only clears if the
    /// current state is still the one we armed for — avoids clobbering
    /// a newer surface that appeared while the timer was pending.
    private func clearPassive(armedFor armedState: ShapeState) {
        guard state == armedState else { return }
        if state == .peek { notificationMessage = nil }
        state = .idle
    }

    /// Second-phase update after the (potentially slow) cumulative token
    /// scan completes on the detached task. Fires celebration if the
    /// session crossed a 50K token milestone since the last Stop.
    func applyTokenCount(sessionId: String, cumulativeOutputTokens: Int) {
        if sessions.updateTokenCount(sessionId: sessionId, cumulativeOutputTokens: cumulativeOutputTokens) {
            pet.celebrate(.milestone)
        }
    }

    /// PreToolUse-derived liveness ping. Keeps the session's lastPing
    /// fresh without touching any UI state — pet continues typing for
    /// as long as Claude keeps using tools, regardless of timeout.
    func apply(heartbeat event: SessionHeartbeatEvent) {
        recovered(event.sessionId)
        sessions.touch(
            sessionId: event.sessionId,
            cwd: event.cwd,
            tmuxPane: event.tmuxPane
        )
        sessions.recomputeActivity()
    }

    /// SessionStart fires when a new Claude Code session opens. We
    /// record an idle entry so the sessions overview surfaces it
    /// before the user has prompted anything — otherwise a freshly-
    /// opened pane doesn't appear until the first UserPromptSubmit.
    /// No UI surface: `state` is untouched, only the pet says hi.
    func apply(sessionStart event: SessionStartEvent) {
        sessions.recordSessionStart(
            sessionId: event.sessionId,
            cwd: event.cwd,
            tmuxPane: event.tmuxPane
        )
        if event.source == "startup" || event.source == "resume" { pet.celebrate(.hello) }
    }

    /// StopFailure fires instead of Stop when an API error ends the turn.
    /// The notch stays closed: the pet shows it, and the session stops
    /// counting as working.
    func apply(failure event: StopFailureEvent) {
        sessions.recordFailure(sessionId: event.sessionId, cwd: event.cwd, tmuxPane: event.tmuxPane)
        sessions.recomputeActivity()
        lastFailure = (event.sessionId, Date())
        if state == .working { state = .idle }
    }

    /// The session is running again, so its error is old news.
    private func recovered(_ sessionId: String) {
        if lastFailure?.sessionId == sessionId { lastFailure = nil }
    }

    func apply(prompt: UserPromptSubmitEvent) {
        lastPrompt = (prompt.sessionId, Date())
        recovered(prompt.sessionId)
        sessions.recordPromptSubmit(
            sessionId: prompt.sessionId,
            cwd: prompt.cwd,
            tmuxPane: prompt.tmuxPane
        )
        // Immediate refresh so activeIds includes this session before
        // the next periodic tick — otherwise the pet would briefly
        // drop to idle when the user opens sessions overview between
        // prompt and the first transcript write.
        sessions.recomputeActivity()

        // Don't disturb an active picker. The other session can still
        // be "working" in the background — its registry entry tracks it.
        guard state != .question else { return }

        lastSessionId = prompt.sessionId
        lastCwd = prompt.cwd
        sessionTag = sessions.displayTag(sessionId: prompt.sessionId, cwd: prompt.cwd)
        // Pet should look busy while Claude is generating.
        state = .working
    }


    /// Surfaces an AskUserQuestion picker. The respond callback fires
    /// when the user picks (success) or dismisses (empty answers).
    func present(
        question request: AskUserQuestionRequest,
        respond: @escaping (AskUserQuestionResponse) -> Void
    ) {
        // If another question is already pending, dismiss it first
        // (treat as user opted out — Claude will see no answer).
        if let existing = currentQuestion {
            existing.respond(AskUserQuestionResponse(answers: [], dismissed: true))
        }
        lastSessionId = request.sessionId
        lastCwd = request.cwd
        sessionTag = sessions.displayTag(sessionId: request.sessionId, cwd: request.cwd)
        focusedOption = 0
        currentQuestion = PendingQuestion(request: request, respond: respond)
        state = .question
    }
}
