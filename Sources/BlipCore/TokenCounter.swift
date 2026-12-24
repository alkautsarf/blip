// Counts the output tokens each session writes to its transcript, for
// the pet's celebration every 50K tokens.
//
// Transcripts of long-running sessions reach hundreds of MB, so each
// call reads only what was appended since the previous one.
import Foundation

public actor TokenCounter {
    private struct Progress {
        var offset: UInt64
        var total: Int
    }

    private var progress: [String: Progress] = [:]

    /// How far back to look the first time a transcript is seen. Enough
    /// for the turn that just ended; older history isn't counted.
    private let firstLook: UInt64

    public init(firstLook: UInt64 = 1 << 20) {
        self.firstLook = firstLook
    }

    /// Output tokens written since this counter first saw the file.
    public func total(at path: String) throws -> Int {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        let size = try handle.seekToEnd()

        var state = progress[path] ?? Progress(offset: size > firstLook ? size - firstLook : 0, total: 0)
        // Rewritten shorter: go on from its new end, or history that was
        // already counted would count twice.
        if state.offset > size { state.offset = size }
        try handle.seek(toOffset: state.offset)

        var pending = Data()
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            pending.append(chunk)
            // Leave a line still being written for the next call.
            guard let end = pending.lastIndex(of: 0x0A) else { return true }
            for line in pending[...end].split(separator: 0x0A) {
                state.total += Self.outputTokens(in: line)
            }
            state.offset += UInt64(end - pending.startIndex + 1)
            pending = Data(pending[(end + 1)...])
            return true
        }) {}
        progress[path] = state
        return state.total
    }

    private static let marker = Data("\"output_tokens\"".utf8)

    private static func outputTokens(in line: Data) -> Int {
        guard line.range(of: marker) != nil,
              let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              entry["type"] as? String == "assistant",
              let message = entry["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any]
        else { return 0 }
        return usage["output_tokens"] as? Int ?? 0
    }
}
