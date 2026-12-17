import Foundation

/// Hooks for coding agents other than Claude Code. Each agent gets only what its hooks support reliably:
///
/// - Codex: approve or deny (its PermissionRequest event fires only when Codex is about to ask you,
///   like Claude's), reply when it finishes (Stop), working state.
/// - Cursor: reply when the agent finishes (stop → followup_message), working state. Its shell hook
///   fires for every command, including ones you've set to run automatically, so Perch doesn't use it.
/// - Gemini CLI: "needs you" and "done" alerts. Its BeforeTool hook also fires on every tool call.
///
/// Inside the hook, Perch's helper turns each agent's JSON into the Claude-shaped request the app
/// already understands, and turns the app's answer back into that agent's format (`HookTranslator`).
enum AgentHooks {
    struct Spec {
        let event: String       // the agent's event name
        let perchEvent: String  // Perch's helper event
        let timeout: Int        // in the agent's own unit
    }

    struct Integration: Identifiable {
        let kind: AgentSession.Kind
        let configPath: String          // relative to home
        let specs: [Spec]
        let flat: Bool                  // Cursor: entries hold the command directly
        let summary: String             // what Perch can do with it
        let note: String?               // a step the user has to take in the agent itself
        var id: String { kind.rawValue }

        var configURL: URL {
            if let override = ProcessInfo.processInfo.environment["PERCH_HOME"] {
                return URL(fileURLWithPath: override).appendingPathComponent(configPath)
            }
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(configPath)
        }
        /// Whether the agent seems to be set up on this Mac (its config folder exists).
        var detected: Bool { FileManager.default.fileExists(atPath: configURL.deletingLastPathComponent().path) }
    }

    static let codex = Integration(
        kind: .codex, configPath: ".codex/hooks.json",
        specs: [Spec(event: "UserPromptSubmit", perchEvent: "prompt", timeout: 5),
                Spec(event: "PermissionRequest", perchEvent: "permission", timeout: 600),
                Spec(event: "Stop", perchEvent: "stop", timeout: 600)],
        flat: false,
        summary: "Allow/Deny, replies and live status",
        note: "Codex runs new hooks only after you trust them: type /hooks in Codex once.")

    static let cursor = Integration(
        kind: .cursor, configPath: ".cursor/hooks.json",
        specs: [Spec(event: "beforeSubmitPrompt", perchEvent: "prompt", timeout: 5),
                Spec(event: "afterAgentResponse", perchEvent: "response", timeout: 5),
                Spec(event: "stop", perchEvent: "stop", timeout: 600)],
        flat: true,
        summary: "Replies when the agent finishes, and live status",
        note: nil)

    static let gemini = Integration(
        kind: .gemini, configPath: ".gemini/settings.json",
        specs: [Spec(event: "BeforeAgent", perchEvent: "prompt", timeout: 5000),
                Spec(event: "Notification", perchEvent: "notification", timeout: 5000),
                Spec(event: "AfterAgent", perchEvent: "done", timeout: 5000)],
        flat: false,
        summary: "\"Needs you\" and \"done\" alerts",
        note: nil)

    static let all = [codex, cursor, gemini]

    static func command(_ perchEvent: String, agent: AgentSession.Kind) -> String {
        "\"\(AgentMonitor.helperPath)\" --hook \(perchEvent) --agent \(agent.rawValue)"
    }

    enum Status { case none, current, outdated }

    static func status(_ i: Integration) -> Status {
        guard let data = try? Data(contentsOf: i.configURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return .none }
        let ours = perchCommands(in: hooks, i)
        guard ours.contains(where: { $0.contains("--agent \(i.kind.rawValue)") }) else { return .none }
        let wanted = Set(i.specs.map { command($0.perchEvent, agent: i.kind) })
        return Set(ours) == wanted ? .current : .outdated
    }

    /// A Perch hook command that belongs in this agent's file: tagged for it, or untagged (Claude-format
    /// Perch hooks copied over from Claude's settings, which would show a second, Claude-style card).
    private static func isPerch(_ command: String, _ i: Integration) -> Bool {
        guard command.contains("--hook "), command.contains("/Perch\"") || command.contains("/Perch ") else { return false }
        return command.contains("--agent \(i.kind.rawValue)") || !command.contains("--agent ")
    }

    private static func perchCommands(in hooks: [String: Any], _ i: Integration) -> [String] {
        hooks.values.flatMap { value -> [String] in
            ((value as? [[String: Any]]) ?? []).flatMap { entry in
                ((entry["hooks"] as? [[String: Any]]) ?? [entry]).compactMap { $0["command"] as? String }
            }
        }.filter { isPerch($0, i) }
    }

    /// Adds Perch's hooks (after saving a backup copy); the agent's other hooks are kept.
    static func install(_ i: Integration) throws {
        try update(i) { hooks in
            strip(&hooks, i)
            for spec in i.specs {
                var list = (hooks[spec.event] as? [[String: Any]]) ?? []
                let handler: [String: Any] = ["type": "command", "command": command(spec.perchEvent, agent: i.kind),
                                              "timeout": spec.timeout]
                if i.flat {
                    list.append(["command": command(spec.perchEvent, agent: i.kind), "timeout": spec.timeout])
                } else if i.kind == .gemini {
                    list.append(["hooks": [handler.merging(["name": "perch-\(spec.perchEvent)"]) { $1 }]])
                } else {
                    list.append(["hooks": [handler]])
                }
                hooks[spec.event] = list
            }
        }
    }

    static func remove(_ i: Integration) throws {
        try update(i) { strip(&$0, i) }
    }

    private static func strip(_ hooks: inout [String: Any], _ i: Integration) {
        for (event, value) in hooks {
            guard var list = value as? [[String: Any]] else { continue }
            list.removeAll { entry in
                let commands = ((entry["hooks"] as? [[String: Any]]) ?? [entry]).compactMap { $0["command"] as? String }
                return commands.contains { isPerch($0, i) }
            }
            hooks[event] = list.isEmpty ? nil : list
        }
    }

    private static func update(_ i: Integration, _ change: (inout [String: Any]) -> Void) throws {
        let url = i.configURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "Perch", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) isn't a JSON object"])
            }
            root = parsed
            try data.write(to: url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".perch-backup"))
        }
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        change(&hooks)
        root["hooks"] = hooks.isEmpty ? nil : hooks
        if i.flat, root["hooks"] != nil, root["version"] == nil { root["version"] = 1 }
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: url, options: .atomic)
    }
}

/// Converts between another agent's hook JSON and the Claude-shaped JSON the Perch app speaks.
enum HookTranslator {
    static let replyPrefix = "The user replied from the Perch notch: "

    /// The agent's hook input → the app's request.
    static func request(_ input: [String: Any], event: String, agent: AgentSession.Kind) -> [String: Any] {
        var r = input
        r["perch_agent"] = agent.rawValue
        switch agent {
        case .cursor:
            if r["cwd"] == nil, let roots = input["workspace_roots"] as? [String] { r["cwd"] = roots.first }
            if r["session_id"] == nil { r["session_id"] = input["conversation_id"] }
            r["user_email"] = nil // not needed by Perch
            // Only a finished turn gets a reply card; an aborted or failed one just updates the status.
            if event == "stop", let status = input["status"] as? String, status != "completed" { r["perch_event_override"] = "done" }
        case .gemini:
            if event == "notification", input["notification_type"] as? String == "ToolPermission" {
                r["notification_type"] = "permission_prompt"
            }
        default: break
        }
        return r
    }

    /// The app's answer (nil = no decision) → what the agent reads on stdout (nil = print nothing).
    static func output(_ reply: [String: Any]?, event: String, agent: AgentSession.Kind) -> [String: Any]? {
        switch agent {
        case .codex:
            // Codex's PermissionRequest and Stop outputs match Claude's; Stop must print JSON.
            if let reply { return reply }
            return event == "stop" ? [:] : nil
        case .cursor:
            switch event {
            case "prompt": return ["continue": true]
            case "stop":
                if reply?["decision"] as? String == "block", var text = reply?["reason"] as? String {
                    if text.hasPrefix(replyPrefix) { text.removeFirst(replyPrefix.count) }
                    return ["followup_message": text]
                }
                return [:]
            default: return [:]
            }
        case .gemini:
            return [:]
        default:
            return reply
        }
    }
}
