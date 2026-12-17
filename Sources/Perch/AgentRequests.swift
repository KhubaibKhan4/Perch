import AppKit
import SwiftUI

/// Things Claude Code is waiting on you for, shown as cards in the notch:
/// permission to use a tool, a multiple-choice question, or "finished, anything else?".
final class AgentRequests: ObservableObject {
    static let shared = AgentRequests()

    struct Question: Equatable {
        struct Option: Equatable { var label: String; var detail: String? }
        var question: String
        var header: String?
        var options: [Option]
        var multiSelect: Bool
    }

    enum Kind: Equatable {
        /// tool: display name; command: the main thing it will do; detail: secondary line.
        case permission(tool: String, command: String, detail: String?, canAlwaysAllow: Bool)
        case questions([Question])
        case finished(message: String)
    }

    struct Request: Identifiable, Equatable {
        let id: UUID
        let kind: Kind
        let agent: AgentSession.Kind
        let title: String       // session name, e.g. "Fix login bug"
        let project: String     // folder name
        let created: Date
        var deadline: Date?     // when Perch hands the decision back to Claude's own prompt
        var composing = false   // the user is typing a reply, so don't time out
    }

    @Published private(set) var queue: [Request] = []
    /// Tests: no window, no sounds.
    var headless = false
    var current: Request? { queue.first }

    private var responders: [UUID: ([String: Any]?) -> Void] = [:]
    /// Cursor: each conversation's last answer, shown on its "finished" card.
    private var lastResponses: [String: String] = [:]
    private var payloads: [UUID: [String: Any]] = [:]
    private var timer: Timer?
    private let elsewhere = AnsweredElsewhere()
    private var ticks = 0

    var enabled: Bool { UserDefaults.standard.bool(forKey: Prefs.approveInNotch) }
    var waitSeconds: TimeInterval { max(UserDefaults.standard.double(forKey: Prefs.approvalWait), 10) }
    var replyWindow: TimeInterval { UserDefaults.standard.double(forKey: Prefs.replyWindow) }

    func start() {
        HookServer.shared.handler = { [weak self] request, id, respond in
            self?.handle(request, id: id, respond: respond) ?? respond(nil)
        }
        HookServer.shared.onCancel = { [weak self] id in self?.drop(id) }
        HookServer.shared.start()
    }

    /// The countdown timer only runs while a card is up or a log is being watched, so an idle Perch doesn't wake twice a second.
    private func ensureTicking() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Incoming hooks

    private func handle(_ req: [String: Any], id: UUID, respond: @escaping ([String: Any]?) -> Void) {
        let event = req["perch_event"] as? String ?? ""
        let cwd = req["cwd"] as? String
        let agent = (req["perch_agent"] as? String).flatMap(AgentSession.Kind.init(rawValue:)) ?? .claude
        let project = cwd.map { ($0 as NSString).lastPathComponent } ?? agent.name
        let monitor = AgentMonitor.shared

        switch event {
        case "prompt":
            // You typed to that session yourself, so any card for it is out of date.
            if let session = req["session_id"] as? String {
                for r in queue where payloads[r.id]?["session_id"] as? String == session { drop(r.id, respond: true) }
            }
            monitor.handleHook(event: "working", project: project, agent: agent)
            respond(nil)

        case "cli":
            guard req["command"] as? String == "ask" else {
                ScriptTasks.shared.handle(req)
                respond(["ok": true]) // an empty reply would read as "Perch isn't running"
                return
            }
            let timeout = (req["timeout"] as? Double).map { max($0, 5) } ?? 120
            enqueue(id: id, kind: .permission(tool: "go ahead", command: req["text"] as? String ?? "Continue?",
                                              detail: req["detail"] as? String, canAlwaysAllow: false),
                    req: req.merging(["perch_agent": AgentSession.Kind.script.rawValue]) { $1 }, project: project,
                    deadline: Date().addingTimeInterval(timeout), respond: respond)

        case "response":
            // Cursor sends the agent's final text separately from its stop event.
            if let session = req["session_id"] as? String, let text = req["text"] as? String { lastResponses[session] = text }
            respond(nil)

        case "done":
            monitor.handleHook(event: "done", project: project, agent: agent)
            respond(nil)

        case "notification":
            // Claude's own "needs your permission" reminder; skip it while our card is up for that project.
            let type = req["notification_type"] as? String
            if type == "permission_prompt", !queue.contains(where: { $0.project == project }) {
                monitor.handleHook(event: "waiting", project: project, agent: agent)
            }
            respond(nil)

        case "permission":
            guard enabled else { respond(nil); return }
            let tool = req["tool_name"] as? String ?? "a tool"
            let input = req["tool_input"] as? [String: Any] ?? [:]
            let (command, detail) = Self.summarize(tool: tool, input: input)
            let suggestions = req["permission_suggestions"] as? [[String: Any]] ?? []
            enqueue(id: id, kind: .permission(tool: Self.toolName(tool), command: command, detail: detail,
                                              canAlwaysAllow: !suggestions.isEmpty),
                    req: req, project: project, deadline: Date().addingTimeInterval(waitSeconds), respond: respond)

        case "question":
            guard enabled, req["tool_name"] as? String == "AskUserQuestion" else { respond(nil); return }
            let input = req["tool_input"] as? [String: Any] ?? [:]
            let questions = Self.parseQuestions(input)
            guard !questions.isEmpty else { respond(nil); return }
            enqueue(id: id, kind: .questions(questions), req: req, project: project,
                    deadline: Date().addingTimeInterval(waitSeconds), respond: respond)

        case "stop":
            guard enabled, replyWindow > 0 else {
                monitor.handleHook(event: "done", project: project, agent: agent)
                respond(nil)
                return
            }
            let session = req["session_id"] as? String
            let message = (req["last_assistant_message"] as? String) ?? session.flatMap { lastResponses.removeValue(forKey: $0) } ?? ""
            enqueue(id: id, kind: .finished(message: Self.plain(message)), req: req, project: project,
                    deadline: Date().addingTimeInterval(replyWindow), respond: respond)

        default:
            respond(nil)
        }
    }

    private func enqueue(id: UUID, kind: Kind, req: [String: Any], project: String, deadline: Date,
                         respond: @escaping ([String: Any]?) -> Void) {
        let agent = (req["perch_agent"] as? String).flatMap(AgentSession.Kind.init(rawValue:)) ?? .claude
        let session = AgentMonitor.shared.sessions.first { $0.kind == agent && $0.project == project }
        let fromLog = agent == .claude ? Self.titleFromLog(req["transcript_path"] as? String) : nil
        let title = session?.title ?? fromLog ?? project
        let request = Request(id: id, kind: kind, agent: agent, title: title, project: project,
                              created: Date(), deadline: deadline)
        responders[id] = respond
        payloads[id] = req
        // Only Claude's session log is followed; other agents wait on the hook until it's answered.
        if case .finished = kind {} else if agent == .claude { elsewhere.watch(id, request: req) }
        ensureTicking()
        if !headless { Self.note("opened \(req["perch_event"] as? String ?? "?") \(req["tool_name"] as? String ?? "")") }
        // Auto mode or an allow rule often settles a permission within a moment: don't flash a card for those.
        if case .permission = kind, agent == .claude, !headless, Self.showDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay) { [weak self] in
                guard let self, self.responders[id] != nil else { return }
                self.checkAnsweredElsewhere()
                guard self.responders[id] != nil else { return }
                self.show(request)
            }
            return
        }
        show(request)
    }

    /// How long a permission waits, unseen, for Claude to settle it on its own.
    static let showDelay: TimeInterval = 1.0

    private func show(_ request: Request) {
        let kind = request.kind, project = request.project
        withAnimation(Theme.spring) { queue.append(request) }
        if case .finished = kind {} else {
            AgentMonitor.shared.markHook(project: project, state: .waiting, agent: request.agent)
            if !headless, UserDefaults.standard.bool(forKey: Prefs.agentAlerts) { NSSound(named: "Tink")?.play() }
        }
        present()
    }

    private func present() {
        guard current != nil, !headless else { return }
        let model = NotchModel.shared
        if model.isExpanded, model.page == .requests { NotchController.shared.refitForContent(); return }
        // Show it without taking focus from whatever you're typing in.
        if !(model.isExpanded && model.page != .requests && model.mode == .open) {
            NotchController.shared.open(page: .requests, activate: false, sticky: true)
        }
    }

    // MARK: Answers

    func allow(_ id: UUID, always: Bool = false) {
        guard let req = payloads[id] else { return }
        var decision: [String: Any] = ["behavior": "allow"]
        if always, let suggestions = req["permission_suggestions"] as? [[String: Any]], !suggestions.isEmpty {
            decision["updatedPermissions"] = suggestions
        }
        finish(id, with: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]], state: .working)
    }

    func deny(_ id: UUID, message: String? = nil) {
        let text = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = (text?.isEmpty == false) ? "The user denied this from Perch and said: \(text!)"
                                              : "The user denied this from Perch."
        finish(id, with: ["hookSpecificOutput": ["hookEventName": "PermissionRequest",
                                                 "decision": ["behavior": "deny", "message": reason]]], state: .working)
    }

    /// answers: question text → chosen label(s), comma-separated for multi-select.
    func answer(_ id: UUID, answers: [String: String]) {
        guard let req = payloads[id] else { return }
        var input = req["tool_input"] as? [String: Any] ?? [:]
        input["answers"] = answers
        finish(id, with: ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "allow",
                                                 "updatedInput": input]], state: .working)
    }

    /// Sends a follow-up message so Claude keeps going.
    func reply(_ id: UUID, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { release(id); return }
        finish(id, with: ["decision": "block", "reason": "The user replied from the Perch notch: \(t)"], state: .working)
    }

    /// Hands the decision back to Claude Code's own prompt (terminal or app).
    func release(_ id: UUID) {
        let state: AgentSession.State
        if case .finished = queue.first(where: { $0.id == id })?.kind { state = .idle } else { state = .waiting }
        finish(id, with: nil, state: state)
    }

    func setComposing(_ id: UUID, _ on: Bool) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[i].composing = on
        if on, case .finished = queue[i].kind { queue[i].deadline = nil } // wait while you type
    }

    private func finish(_ id: UUID, with response: [String: Any]?, state: AgentSession.State) {
        let project = queue.first { $0.id == id }?.project
        let agent = queue.first { $0.id == id }?.agent ?? .claude
        if !headless, responders[id] != nil { Self.note(response == nil ? "closed: handed back to the agent" : "closed: answered in Perch") }
        responders.removeValue(forKey: id)?(response)
        payloads[id] = nil
        elsewhere.forget(id)
        withAnimation(Theme.spring) { queue.removeAll { $0.id == id } }
        if let project { AgentMonitor.shared.markHook(project: project, state: state, agent: agent) }
        afterChange()
    }

    /// Claude stopped waiting (answered in the terminal or app, hook timed out, session closed).
    /// respond: also close the helper, which Claude may still be running.
    private func drop(_ id: UUID, respond: Bool = false) {
        let project = queue.first { $0.id == id }?.project
        let agent = queue.first { $0.id == id }?.agent ?? .claude
        let responder = responders.removeValue(forKey: id)
        if !headless, !respond, responder != nil { Self.note("closed: Claude stopped waiting") }
        if respond { responder?(nil) }
        payloads[id] = nil
        elsewhere.forget(id)
        if respond, let project { AgentMonitor.shared.markHook(project: project, state: .working, agent: agent) }
        withAnimation(Theme.spring) { queue.removeAll { $0.id == id } }
        afterChange()
    }

    private func afterChange() {
        guard !headless else { return }
        let model = NotchModel.shared
        if queue.isEmpty {
            if model.isExpanded, model.page == .requests { NotchController.shared.collapse(restoreFocus: false) }
        } else {
            NotchController.shared.refitForContent()
        }
    }

    private func tick() {
        let now = Date()
        ticks += 1
        if !elsewhere.isEmpty { checkAnsweredElsewhere() }
        for r in queue where !r.composing {
            if let d = r.deadline, d <= now { release(r.id) }
        }
        // Keep finished cards from outliving Claude's hook timeout (10 min).
        for r in queue where now.timeIntervalSince(r.created) > 540 { release(r.id) }
        if !queue.isEmpty { objectWillChange.send() } // countdowns
        if queue.isEmpty && elsewhere.isEmpty { timer?.invalidate(); timer = nil }
    }

    /// Closes cards whose tool call Claude has already run or skipped.
    func checkAnsweredElsewhere() {
        let polled = elsewhere.poll()
        for id in polled where responders[id] != nil {
            if !headless { Self.note("closed: answered in Claude") }
            drop(id, respond: true)
        }
    }

    /// A short record of cards opening and closing, kept in Perch's support folder for troubleshooting.
    static let activityLog = (HookBridge.socketPath as NSString).deletingLastPathComponent + "/activity.log"
    static func note(_ text: String) {
        let line = ISO8601DateFormatter().string(from: Date()) + " " + text + "\n"
        let url = URL(fileURLWithPath: activityLog)
        var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: true)
        lines = lines.suffix(199)
        try? (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n") + line).write(to: url, atomically: true, encoding: .utf8)
    }

    /// For renders only.
    func setPreview(_ requests: [Request]) { queue = requests }

    // MARK: Describing requests

    static func toolName(_ tool: String) -> String {
        let names = ["Bash": "run a command", "Edit": "edit a file", "MultiEdit": "edit a file", "Write": "create a file",
                     "NotebookEdit": "edit a notebook", "WebFetch": "open a web page", "WebSearch": "search the web",
                     "Read": "read a file"]
        if let name = names[tool] { return name }
        if tool.hasPrefix("mcp__") {
            let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
            return "use \(parts.last.map(String.init) ?? tool)"
        }
        return "use \(tool)"
    }

    static func summarize(tool: String, input: [String: Any]) -> (String, String?) {
        func str(_ k: String) -> String? { (input[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch tool {
        case "Bash":
            return (str("command") ?? "", str("description"))
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit":
            let path = str("file_path") ?? str("notebook_path") ?? ""
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let short = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
            var detail: String?
            if tool == "Edit", let new = str("new_string") {
                detail = "→ " + new.split(separator: "\n").prefix(2).joined(separator: " ⏎ ")
            } else if tool == "Write", let content = str("content") {
                detail = "\(content.split(separator: "\n").count) lines"
            }
            return (short, detail)
        case "WebFetch":
            return (str("url") ?? "", str("prompt"))
        case "WebSearch":
            return (str("query") ?? "", nil)
        default:
            let pairs = input.prefix(3).map { k, v in "\(k): \(String(describing: v).prefix(80))" }
            return (pairs.joined(separator: "  ·  "), tool.hasPrefix("mcp__") ? tool : nil)
        }
    }

    static func parseQuestions(_ input: [String: Any]) -> [Question] {
        ((input["questions"] as? [[String: Any]]) ?? []).compactMap { q in
            guard let text = q["question"] as? String else { return nil }
            let options = ((q["options"] as? [[String: Any]]) ?? []).compactMap { o -> Question.Option? in
                guard let label = o["label"] as? String else { return nil }
                return .init(label: label, detail: o["description"] as? String)
            }
            return Question(question: text, header: q["header"] as? String, options: options,
                            multiSelect: q["multiSelect"] as? Bool ?? false)
        }
    }

    /// Markdown → plain text, for the "finished" preview.
    static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: "[code]", options: .regularExpression)
        for p in ["**", "__", "`", "### ", "## ", "# "] { t = t.replacingOccurrences(of: p, with: "") }
        t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func titleFromLog(_ path: String?) -> String? {
        guard let path else { return nil }
        let t = ClaudeTranscript(url: URL(fileURLWithPath: path))
        t.update()
        return t.status.title
    }
}
