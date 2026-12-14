import Foundation

/// Live status of one Claude Code session, read from its own log in ~/.claude/projects.
/// Perch only reads these files, on this Mac; nothing leaves the computer.
struct ClaudeStatus: Equatable {
    struct Step: Equatable { var content: String; var status: String }

    var sessionID: String?
    var title: String?
    var lastPrompt: String?
    var activity: String?
    var steps: [Step] = []
    var turnEnded = true
    var lastEvent = Date.distantPast

    var doneCount: Int { steps.filter { $0.status == "completed" }.count }
    var currentStep: String? {
        steps.first { $0.status == "in_progress" }?.content ?? steps.first { $0.status == "pending" }?.content
    }
    var progress: Double? { steps.isEmpty ? nil : Double(doneCount) / Double(steps.count) }
}

/// Follows a session log incrementally: the first read takes the whole file (or its last few MB),
/// later reads only the bytes added since.
final class ClaudeTranscript {
    let url: URL
    private(set) var status = ClaudeStatus()
    private var offset: UInt64 = 0
    private var partial = Data()

    init(url: URL) { self.url = url }

    /// Root of Claude Code's logs; the folder name for a project is its path with every
    /// character other than a letter or digit replaced by "-".
    static var projectsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true)
    }

    static func folderName(for cwd: String) -> String {
        String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// The session log most recently written in the project folder of `cwd`.
    static func latestLog(forWorkingDirectory cwd: String) -> URL? {
        let dir = projectsRoot.appendingPathComponent(folderName(for: cwd), isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "jsonl" }
            .max { modified($0) < modified($1) }
    }

    static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Reads whatever was added since the last call. Returns true if the status changed.
    @discardableResult
    func update() -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset { offset = 0; partial = Data(); status = ClaudeStatus() } // file replaced
        guard size > offset else { return false }

        if offset == 0, size > 6_000_000 {
            offset = size - 6_000_000 // start near the end of very large logs
            partial = Data()
        }
        try? handle.seek(toOffset: offset)
        guard var data = try? handle.readToEnd() else { return false }
        offset = size
        if !partial.isEmpty { data = partial + data; partial = Data() }

        // Keep an unfinished last line for next time.
        if let lastNewline = data.lastIndex(of: 0x0A) {
            if lastNewline < data.index(before: data.endIndex) {
                partial = data[data.index(after: lastNewline)...]
            }
            data = data[..<lastNewline]
        } else {
            partial = data
            return false
        }

        let before = status
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            apply(line)
        }
        return status != before
    }

    // MARK: Parsing

    private func apply(_ line: Data.SubSequence) {
        // Skip big bookkeeping lines without decoding them.
        let head = line.prefix(48)
        if head.range(of: Data("\"type\":\"api-request".utf8)) != nil
            || head.range(of: Data("\"type\":\"data-flow".utf8)) != nil
            || head.range(of: Data("\"type\":\"file-history".utf8)) != nil { return }

        guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        if let id = obj["sessionId"] as? String { status.sessionID = id }

        switch type {
        case "custom-title":
            if let t = obj["customTitle"] as? String, !t.isEmpty { status.title = t }
        case "agent-name":
            if status.title == nil, let t = obj["agentName"] as? String, !t.isEmpty { status.title = t }
        case "summary":
            if status.title == nil, let t = obj["summary"] as? String { status.title = t }
        case "last-prompt":
            if let p = obj["lastPrompt"] as? String { status.lastPrompt = p }
        case "assistant":
            guard (obj["isSidechain"] as? Bool) != true,
                  let message = obj["message"] as? [String: Any] else { return }
            touch(obj)
            let blocks = (message["content"] as? [[String: Any]]) ?? []
            for block in blocks {
                switch block["type"] as? String {
                case "tool_use":
                    let name = block["name"] as? String ?? ""
                    let input = block["input"] as? [String: Any] ?? [:]
                    applyPlan(tool: name, input: input)
                    if let text = Self.describe(tool: name, input: input) { status.activity = text }
                case "thinking", "redacted_thinking":
                    status.activity = "Thinking…"
                case "text":
                    status.activity = "Writing a reply…"
                default: break
                }
            }
            status.turnEnded = (message["stop_reason"] as? String) == "end_turn"
            if status.turnEnded { status.activity = "Finished" }
        case "user":
            guard (obj["isSidechain"] as? Bool) != true,
                  let message = obj["message"] as? [String: Any] else { return }
            touch(obj)
            let content = message["content"]
            let isToolResult = (content as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } ?? false
            status.turnEnded = false
            if isToolResult {
                if status.activity == nil || !(status.activity!.hasSuffix("…")) { status.activity = "Thinking…" }
            } else if (obj["isMeta"] as? Bool) != true {
                status.activity = "Reading your message…"
                if let text = content as? String { status.lastPrompt = text }
            }
        default:
            break
        }
    }

    private func touch(_ obj: [String: Any]) {
        if let ts = obj["timestamp"] as? String, let date = Self.isoFormatter.date(from: ts) {
            status.lastEvent = date
        } else {
            status.lastEvent = Date()
        }
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Task lists: Claude Code's TodoWrite, and the Claude app's plan tool.
    private func applyPlan(tool: String, input: [String: Any]) {
        if tool == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
            status.steps = todos.map { .init(content: ($0["content"] as? String) ?? "", status: ($0["status"] as? String) ?? "pending") }
            return
        }
        guard tool.hasSuffix("update_plan") else { return }
        if let items = input["items"] as? [[String: Any]] {
            status.steps = items.map { .init(content: ($0["content"] as? String) ?? "", status: ($0["status"] as? String) ?? "pending") }
        }
        if input["advance"] as? Bool == true {
            if let i = status.steps.firstIndex(where: { $0.status == "in_progress" }) { status.steps[i].status = "completed" }
            if let j = status.steps.firstIndex(where: { $0.status == "pending" }) { status.steps[j].status = "in_progress" }
        }
        if let done = input["done"] as? [Int] {
            for n in done where n >= 1 && n <= status.steps.count { status.steps[n - 1].status = "completed" }
        }
        if let start = input["start"] as? Int, start >= 1, start <= status.steps.count {
            for i in status.steps.indices where status.steps[i].status == "in_progress" { status.steps[i].status = "completed" }
            status.steps[start - 1].status = "in_progress"
        }
    }

    /// A short, human description of a tool call, e.g. "Editing Shelf.swift".
    static func describe(tool: String, input: [String: Any]) -> String? {
        func file(_ key: String) -> String {
            ((input[key] as? String).map { ($0 as NSString).lastPathComponent }) ?? "a file"
        }
        switch tool {
        case "Bash":
            if let d = input["description"] as? String, !d.isEmpty { return d }
            let cmd = (input["command"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
            return "Running \(cmd.prefix(40))"
        case "Edit", "MultiEdit": return "Editing \(file("file_path"))"
        case "Write": return "Writing \(file("file_path"))"
        case "NotebookEdit": return "Editing \(file("notebook_path"))"
        case "Read": return "Reading \(file("file_path"))"
        case "Grep", "Glob": return "Searching the code"
        case "WebSearch": return "Searching the web"
        case "WebFetch": return "Reading a web page"
        case "Agent", "Task":
            return (input["description"] as? String).map { "Agent: \($0)" } ?? "Running a sub-agent"
        case "TodoWrite": return "Updating the task list"
        case "AskUserQuestion": return "Asking you a question"
        case "ExitPlanMode": return "Waiting for plan approval"
        case "ToolSearch", "Skill": return nil
        default:
            if tool.hasSuffix("update_plan") { return nil }
            if tool.hasPrefix("mcp__") {
                let action = tool.split(separator: "_").last.map(String.init) ?? "tool"
                if tool.contains("Browser") || tool.contains("chrome") { return "Using the browser" }
                return "Using \(action.replacingOccurrences(of: "-", with: " "))"
            }
            return "Using \(tool)"
        }
    }
}
