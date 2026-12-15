import Foundation

/// Notices when Claude Code went ahead without Perch's answer.
///
/// Claude asks Perch and shows its own prompt at the same time. If you answer in the
/// terminal or the Claude app (or auto mode decides), Claude never tells the hook, so the
/// card would sit in the notch until it timed out. This watches the session log instead:
/// once the tool call has a result, or the turn has ended, the card is no longer needed.
final class AnsweredElsewhere {
    private struct Watch {
        let path: String
        /// Lines that end at or before this byte were written before the card appeared:
        /// they can identify the tool call but never resolve it.
        let startSize: UInt64
        var offset: UInt64
        let tool: String
        let input: Data?
        var toolUseID: String?
        let idFromHook: Bool
        var partial = Data()
    }

    private var watches: [UUID: Watch] = [:]
    /// How far back to look for the tool call that's waiting.
    static let lookBack: UInt64 = 1 << 20
    /// Most bytes read from one log per poll.
    static let maxRead = 4 << 20

    var isEmpty: Bool { watches.isEmpty }

    func watch(_ id: UUID, request req: [String: Any]) {
        guard let path = req["transcript_path"] as? String, !path.isEmpty else { return }
        let size = Self.fileSize(path)
        let hookID = req["tool_use_id"] as? String
        watches[id] = Watch(path: path, startSize: size,
                            offset: hookID != nil ? size : (size > Self.lookBack ? size - Self.lookBack : 0),
                            tool: req["tool_name"] as? String ?? "",
                            input: Self.canonical(req["tool_input"]),
                            toolUseID: hookID, idFromHook: hookID != nil)
    }

    func forget(_ id: UUID) { watches[id] = nil }

    /// Requests whose tool call has already gone ahead (or whose turn ended).
    func poll() -> [UUID] {
        var done: [UUID] = []
        for (id, var w) in watches {
            if scan(&w) { done.append(id); watches[id] = nil } else { watches[id] = w }
        }
        return done
    }

    private func scan(_ w: inout Watch) -> Bool {
        let size = Self.fileSize(w.path)
        if size < w.offset { w.offset = size; w.partial = Data() } // log rewritten
        guard size > w.offset, let fh = FileHandle(forReadingAtPath: w.path) else { return false }
        defer { try? fh.close() }
        try? fh.seek(toOffset: w.offset)
        guard let chunk = try? fh.read(upToCount: Self.maxRead), !chunk.isEmpty else { return false }
        var data = w.partial + chunk
        var lineEnd = w.offset - UInt64(w.partial.count)   // file position of `data`'s first byte
        w.offset += UInt64(chunk.count)

        var resolved = false
        while let nl = data.firstIndex(of: 0x0A) {
            let line = data[data.startIndex..<nl]
            lineEnd += UInt64(line.count + 1)
            data = Data(data[(nl + 1)...])
            if apply(line: line, isNew: lineEnd > w.startSize, to: &w) { resolved = true }
        }
        w.partial = data
        return resolved
    }

    /// Returns true when this line shows the request no longer needs an answer.
    private func apply(line: Data, isNew: Bool, to w: inout Watch) -> Bool {
        // Cheap filter before parsing: only lines about tools or a finished turn matter.
        guard line.range(of: Data("tool_".utf8)) != nil || line.range(of: Data("end_turn".utf8)) != nil,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let message = obj["message"] as? [String: Any] else { return false }

        if let blocks = message["content"] as? [[String: Any]] {
            for b in blocks {
                switch b["type"] as? String {
                case "tool_use" where !w.idFromHook:
                    // The latest identical call is the one waiting.
                    if b["name"] as? String == w.tool, let id = b["id"] as? String,
                       Self.canonical(b["input"]) == w.input {
                        w.toolUseID = id
                    }
                case "tool_result":
                    if isNew, let id = w.toolUseID, b["tool_use_id"] as? String == id { return true }
                default: break
                }
            }
        }
        // The turn ended without the call (denied in the app, interrupted).
        if isNew, w.toolUseID != nil, message["stop_reason"] as? String == "end_turn" { return true }
        return false
    }

    static func canonical(_ value: Any?) -> Data? {
        guard let value, JSONSerialization.isValidJSONObject(value) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    static func fileSize(_ path: String) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }
}
