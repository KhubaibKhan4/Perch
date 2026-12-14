import AppKit
import Foundation

/// Developer aid: `Perch --selftest` checks parsing and settings-file editing, then exits.
/// Run with PERCH_CLAUDE_SETTINGS pointing at a scratch file, never the real one.
enum SelfTest {
    static func runIfRequested() {
        if CommandLine.arguments.contains("--claude-status") { printClaudeStatus() }
        guard CommandLine.arguments.contains("--selftest") else { return }
        var failures = 0
        func check(_ ok: Bool, _ name: String) { print(ok ? "PASS" : "FAIL", name); if !ok { failures += 1 } }

        check(WebPool.unreadCount(in: "(3) WhatsApp") == 3, "unread: (3) WhatsApp")
        check(WebPool.unreadCount(in: "Inbox (12) - me@example.com - Gmail") == 12, "unread: Gmail inbox")
        check(WebPool.unreadCount(in: "Claude") == 0, "unread: none")
        check(WebPool.unreadCount(in: "(99+) Slack") == 99, "unread: 99+")

        check(CalendarWatcher.joinURL(in: [nil, "Room 4", "Join: https://us02web.zoom.us/j/123456?pwd=abc thanks"])?.host == "us02web.zoom.us", "join: zoom in notes")
        check(CalendarWatcher.joinURL(in: ["https://meet.google.com/abc-defg-hij"])?.host == "meet.google.com", "join: meet")
        check(CalendarWatcher.joinURL(in: ["https://example.com/agenda"]) == nil, "join: ignores normal links")

        check(AgentMonitor.parseElapsed("05:07") == 307, "etime mm:ss")
        check(AgentMonitor.parseElapsed("1-02:03:04") == 93784, "etime d-hh:mm:ss")
        check(AgentSession.Kind.detect(args: ["/usr/local/bin/claude"]) == .claude, "detect claude binary")
        check(AgentSession.Kind.detect(args: ["node", "/opt/node_modules/@openai/codex/bin/codex.js"]) == .codex, "detect codex via node")
        check(AgentSession.Kind.detect(args: ["/Applications/Claude.app/Contents/MacOS/Claude"]) == nil, "skip desktop app")
        check(AgentSession.Kind.detect(args: ["/Users/x/Library/Application Support/Claude/claude-code-fixed/a/claude.app/Contents/MacOS/claude"]) == .claude, "detect Claude Code inside the desktop app")
        check(AgentSession.Kind.detect(args: ["/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"]) == nil, "skip desktop helper")

        // Claude Code session log reading
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("perch-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("s.jsonl")
        func line(_ obj: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)! + "\n"
        }
        let ts = "2026-12-14T10:00:00.000Z"
        var text = line(["type": "custom-title", "customTitle": "Fix login bug", "sessionId": "x"])
        text += line(["type": "user", "timestamp": ts, "message": ["role": "user", "content": "please fix it"]])
        text += line(["type": "assistant", "timestamp": ts, "message": ["stop_reason": "tool_use", "content": [
            ["type": "tool_use", "name": "mcp__ccd_turn__update_plan", "input": ["items": [
                ["content": "Find bug", "status": "in_progress"], ["content": "Fix", "status": "pending"], ["content": "Test", "status": "pending"]]]],
            ["type": "tool_use", "name": "Edit", "input": ["file_path": "/a/b/Login.swift"]]]]])
        try? text.write(to: log, atomically: true, encoding: .utf8)
        let t = ClaudeTranscript(url: log)
        t.update()
        check(t.status.title == "Fix login bug", "log: session title")
        check(t.status.activity == "Editing Login.swift", "log: current action")
        check(t.status.steps.count == 3 && t.status.doneCount == 0 && !t.status.turnEnded, "log: plan read, turn running")
        // Append: advance the plan, then half a line (still being written), then finish it.
        let more = line(["type": "assistant", "timestamp": ts, "message": ["stop_reason": "tool_use", "content": [
            ["type": "tool_use", "name": "mcp__ccd_turn__update_plan", "input": ["advance": true]],
            ["type": "tool_use", "name": "Bash", "input": ["command": "swift test", "description": "Run the tests"]]]]])
        let end = line(["type": "assistant", "timestamp": ts, "message": ["stop_reason": "end_turn", "content": [["type": "text", "text": "Done"]]]])
        let h = try! FileHandle(forWritingTo: log)
        h.seekToEndOfFile(); h.write(Data(more.utf8)); h.write(Data(end.utf8.prefix(20)))
        t.update()
        check(t.status.doneCount == 1 && t.status.currentStep == "Fix", "log: plan advance (\(t.status.doneCount)/\(t.status.currentStep ?? "-"))")
        check(t.status.activity == "Run the tests", "log: incremental read, partial line held back")
        h.write(Data(end.utf8.dropFirst(20))); try? h.close()
        t.update()
        check(t.status.turnEnded && t.status.activity == "Finished", "log: turn end detected")
        check(ClaudeTranscript.folderName(for: "/Users/a b/My_App") == "-Users-a-b-My-App", "log: project folder name")
        try? FileManager.default.removeItem(at: dir)

        print("info: volume", SystemHUD.volume(of: SystemHUD.defaultOutputDevice()).map { String(format: "%.2f", $0) } ?? "n/a",
              "brightness", SystemHUD.brightness().map { String(format: "%.2f", $0) } ?? "n/a",
              "accessibility", AXIsProcessTrusted())

        if let path = ProcessInfo.processInfo.environment["PERCH_CLAUDE_SETTINGS"] {
            let url = URL(fileURLWithPath: path)
            let original = #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
            try? original.write(to: url, atomically: true, encoding: .utf8)
            let monitor = AgentMonitor()
            do {
                try monitor.installHooks()
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                let hooks = json["hooks"] as! [String: Any]
                check(json["model"] as? String == "opus", "hooks: keeps other settings")
                check((hooks["Stop"] as! [Any]).count == 2, "hooks: keeps the user's own Stop hook")
                check(hooks["Notification"] != nil && hooks["UserPromptSubmit"] != nil, "hooks: adds Notification + UserPromptSubmit")
                try monitor.installHooks()
                let again = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                check(((again["hooks"] as! [String: Any])["Stop"] as! [Any]).count == 2, "hooks: installing twice doesn't duplicate")
                check(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("settings.json.perch-backup").path), "hooks: backup written")
                try monitor.removeHooks()
                let removed = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                let rh = removed["hooks"] as! [String: Any]
                check((rh["Stop"] as! [Any]).count == 1 && rh["Notification"] == nil, "hooks: remove restores the user's hooks")
            } catch {
                check(false, "hooks: \(error)")
            }
        }
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    /// Developer aid: prints what Perch reads from each recent Claude Code session log.
    static func printClaudeStatus() {
        let root = ClaudeTranscript.projectsRoot
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let logs = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "jsonl" }
            .sorted { ClaudeTranscript.modified($0) > ClaudeTranscript.modified($1) }
            .prefix(4)
        for log in logs {
            let t = ClaudeTranscript(url: log)
            let start = Date()
            t.update()
            let s = t.status
            print("— \(s.title ?? "(no title)")  [read in \(Int(Date().timeIntervalSince(start) * 1000)) ms]")
            print("  activity: \(s.activity ?? "-")  turnEnded: \(s.turnEnded)  last: \(s.lastEvent)")
            print("  steps: \(s.doneCount)/\(s.steps.count)  now: \(s.currentStep ?? "-")")
        }
        exit(0)
    }
}
