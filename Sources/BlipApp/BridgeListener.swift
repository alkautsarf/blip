// Owns the BridgeServer for the app's lifetime. Dispatches incoming
// envelopes onto AppModel:
//   - .event   → fire-and-forget hook events (Stop, Notification, etc.)
//   - .command → blocking AskUserQuestion picker requests
import Foundation
import BlipCore

@MainActor
final class BridgeListener {
    private let model: AppModel
    private var server: BridgeServer?
    private let tokenCounter = TokenCounter()

    init(model: AppModel) { self.model = model }

    func start() throws {
        let socket = SocketPath.resolved()
        let server = BridgeServer(
            path: socket,
            handlerQueue: .main,
            eventHandler: { [weak self] envelope in
                MainActor.assumeIsolated { self?.dispatchEvent(envelope) }
            },
            commandHandler: { [weak self] envelope, respond in
                MainActor.assumeIsolated { self?.dispatchCommand(envelope, respond: respond) }
            }
        )
        try server.start()
        self.server = server
        FileHandle.standardError.write(
            Data("[blip] bridge listening at \(socket.path)\n".utf8)
        )
    }

    func stop() { server?.stop(); server = nil }

    // MARK: - Event dispatch

    private func dispatchEvent(_ envelope: BridgeEnvelope) {
        guard envelope.kind == .event, let payload = envelope.payload else { return }
        let tag: String
        switch payload {
        case .stop:              tag = "stop"
        case .stopFailure:       tag = "stopFailure"
        case .userPromptSubmit:  tag = "userPromptSubmit"
        case .sessionStart:      tag = "sessionStart"
        case .notification:      tag = "notification"
        case .heartbeat:         tag = "heartbeat"
        case .askUserQuestion:   tag = "askUserQuestion"
        case .askUserQuestionResponse: tag = "askUserQuestionResponse"
        }
        // Skip heartbeat logging — fires every few seconds during work
        // and would drown out everything else.
        if tag != "heartbeat" { log("recv \(tag)") }
        switch payload {
        case .stop(let event):              handleStop(event)
        case .stopFailure(let event):       model.apply(failure: event)
        case .userPromptSubmit(let event):  model.apply(prompt: event)
        case .sessionStart(let event):      model.apply(sessionStart: event)
        case .notification(var event):
            event.tmuxPane = model.sessions.ownPane(event.tmuxPane, of: event.sessionId)
            model.apply(notification: event)
        case .heartbeat(let event):         model.apply(heartbeat: event)
        case .askUserQuestion:              break
        case .askUserQuestionResponse:      break
        }
    }

    private static let isoFormatter: ISO8601DateFormatter = ISO8601DateFormatter()

    private func log(_ message: String) {
        let line = "[\(Self.isoFormatter.string(from: Date()))] [BridgeListener] \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    // MARK: - Command dispatch (blocking pickers)

    private func dispatchCommand(_ envelope: BridgeEnvelope, respond: @escaping (BridgeEnvelope) -> Void) {
        guard envelope.kind == .command, let payload = envelope.payload else {
            respond(BridgeEnvelope(kind: .response))
            return
        }
        switch payload {
        case .askUserQuestion(let request):
            // Surface the picker. When the user picks / dismisses,
            // model invokes the closure with the answer; we wrap it
            // into a response envelope and write it back to the same
            // socket connection.
            model.present(question: request) { answer in
                respond(.response(.askUserQuestionResponse(answer)))
            }
        default:
            respond(BridgeEnvelope(kind: .response))
        }
    }

    // MARK: - Handlers

    private func handleStop(_ hookEvent: StopHookEvent) {
        let model = self.model
        // Looking at a background worker's inherited pane isn't looking
        // at the worker.
        var ownEvent = hookEvent
        ownEvent.tmuxPane = model.sessions.ownPane(hookEvent.tmuxPane, of: hookEvent.sessionId)
        let event = ownEvent
        let tokenCounter = self.tokenCounter
        Task.detached(priority: .userInitiated) {
            // Prefer Claude's authoritative `last_assistant_message` — no
            // race with transcript flush. Fall back to tail-read for
            // older Claude Code versions that don't send the field.
            let payloadText = event.lastAssistantMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
            let usePayload = (payloadText?.isEmpty == false)
            let t0 = Date()
            let tailText = usePayload ? nil : (try? TranscriptReader.lastAssistantText(at: event.transcriptPath))
            let textMs = Int(Date().timeIntervalSince(t0) * 1000)
            let lastText = usePayload ? payloadText : tailText
            FileHandle.standardError.write(Data(
                "[BridgeListener] stop: source=\(usePayload ? "payload" : "tail") text=\(textMs)ms\n".utf8
            ))

            // Focus-aware suppression: if the user is already looking
            // at this session's tmux pane, skip the notch surface.
            // Registry still records for pet state tracking.
            let suppressed = await TerminalFocusDetector.shouldSuppress(paneId: event.tmuxPane)

            await MainActor.run {
                model.apply(stop: event, lastText: lastText, outputTokens: 0, suppressed: suppressed)
            }

            // Phase 2: token count for the milestone celebration.
            // Doesn't gate the UI update.
            let t2 = Date()
            let outputTokens = (try? await tokenCounter.total(at: event.transcriptPath)) ?? 0
            let tokensMs = Int(Date().timeIntervalSince(t2) * 1000)
            FileHandle.standardError.write(Data(
                "[BridgeListener] cumulative tokens: \(tokensMs)ms\n".utf8
            ))
            if outputTokens > 0 {
                await MainActor.run {
                    model.applyTokenCount(sessionId: event.sessionId, cumulativeOutputTokens: outputTokens)
                }
            }
        }
    }
}
