import AppKit
import Foundation
import SwiftUI

/// Developer aid: `Perch --selftest` checks parsing and settings-file editing, then exits.
/// Run with PERCH_CLAUDE_SETTINGS pointing at a scratch file, never the real one.
enum SelfTest {
    static func runIfRequested() {
        if CommandLine.arguments.contains("--claude-status") { printClaudeStatus() }
        if CommandLine.arguments.contains("--install-hooks") || CommandLine.arguments.contains("--remove-hooks") {
            // Same code as the Turn On / Remove buttons in the Agents tab.
            let install = CommandLine.arguments.contains("--install-hooks")
            do {
                if install { try AgentMonitor().installHooks() } else { try AgentMonitor().removeHooks() }
                print(install ? "Installed Perch's hooks in \(AgentMonitor.settingsURL.path)"
                              : "Removed Perch's hooks from \(AgentMonitor.settingsURL.path)")
                exit(0)
            } catch {
                print("Failed: \(error.localizedDescription)")
                exit(1)
            }
        }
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

        do {
            // Working glow and spinner: real Core Animation layers with running animations.
            let host = NSHostingView(rootView: HStack {
                AgentGlyph(kind: .claude, size: 20, active: true)
                WorkingSpinner()
            }.padding(4))
            let window = NSWindow(contentRect: NSRect(x: -2000, y: -2000, width: 80, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            func find<T: NSView>(_ type: T.Type, in v: NSView) -> T? {
                if let t = v as? T { return t }
                for sub in v.subviews { if let t = find(type, in: sub) { return t } }
                return nil
            }
            let ring = find(BreathingRing.RingView.self, in: host)
            let spinner = find(LayerSpinner.SpinnerView.self, in: host)
            let ringLayer = ring?.layer?.sublayers?.first
            let ringOK = (ring?.bounds.width ?? 0) >= 19 && ringLayer?.animation(forKey: "breathe") != nil
            check(ringOK, "working glow: sized ring that breathes")
            let spinOK = spinner?.bounds.width == 12 && spinner?.arc.path != nil && spinner?.arc.animation(forKey: "spin") != nil
            check(spinOK, "working spinner: 12pt arc that spins")
            let wave = NSHostingView(rootView: Waveform(isPlaying: true).frame(width: 22, height: 14))
            window.contentView = wave
            wave.layoutSubtreeIfNeeded()
            let bars = find(LayerWaveform.BarsView.self, in: wave)?.layer?.sublayers ?? []
            check(bars.count == 4 && bars.allSatisfy { $0.animation(forKey: "bounce") != nil && $0.bounds.height == 14 },
                  "music bars: 4 Core Animation bars while playing")
            window.close()
        }

        do {
            // Claude usage: replies repeated per content block count once; 5-hour sessions from the hour.
            let reply = #"{"type":"assistant","timestamp":"2026-12-16T09:40:00.000Z","requestId":"r1","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":90,"cache_creation_input_tokens":900,"cache_read_input_tokens":50000}}}"#
            let parsed = ClaudeUsage.parse(Data(reply.utf8))
            check(parsed?.0 == "m1:r1" && parsed?.1.tokens == 1000, "usage: parses a reply, skips cache reads")
            check(ClaudeUsage.parse(Data(#"{"type":"user","message":{"content":"usage"}}"#.utf8)) == nil, "usage: ignores other lines")
            let base = ISO8601DateFormatter().date(from: "2026-12-16T09:40:00Z")!
            let e = { (minutes: Double, tokens: Int) in ClaudeUsage.Entry(at: base.addingTimeInterval(minutes * 60), tokens: tokens) }
            // 09:40 and 13:30 → one session (09:00–14:00); 14:10 starts a new one (14:00–19:00).
            let entries = [e(0, 100), e(230, 200), e(270, 300), e(300, 400), e(-3 * 24 * 60, 5000), e(-8 * 24 * 60, 9999)]
            let s = ClaudeUsage.summarize(entries, now: base.addingTimeInterval(310 * 60))
            let fourteen = ClaudeUsage.floorToHour(base.addingTimeInterval(270 * 60))
            check(s.sessionStart == fourteen && s.sessionResets == fourteen.addingTimeInterval(5 * 3600) && s.sessionTokens == 700 && s.sessionReplies == 2,
                  "usage: current 5-hour session and reset time")
            check(s.weekTokens == 6000 && s.weekReplies == 5, "usage: 7-day total leaves out older replies")
            check(ClaudeUsage.summarize(entries, now: base.addingTimeInterval(13 * 3600)).sessionResets == nil, "usage: no active session after it ends")
            check(ClaudeUsage.format(845_300) == "845K" && ClaudeUsage.format(1_234_000) == "1.2M", "usage: token formatting")
            let started = Date()
            var done = false
            ClaudeUsage.shared.refresh { done = true }
            while !done && Date().timeIntervalSince(started) < 60 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let first = Date().timeIntervalSince(started)
            let again = Date()
            done = false
            ClaudeUsage.shared.refresh { done = true }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            if let u = ClaudeUsage.shared.summary {
                print(String(format: "info: usage first read %.2fs, refresh %.3fs; session %@ resets %@; 7d %@ tokens, %d replies", first,
                             Date().timeIntervalSince(again), ClaudeUsage.format(u.sessionTokens),
                             u.sessionResets.map { "\($0)" } ?? "-", ClaudeUsage.format(u.weekTokens), u.weekReplies))
            }
        }

        let me = ProcessInfo.processInfo.processIdentifier
        check(ProcessTable.all().contains { $0.pid == me && $0.ppid == getppid() }, "process table: finds itself")
        check(ProcessTable.path(of: me) == Bundle.main.executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, "process table: executable path")
        check(ProcessTable.workingDirectory(of: me) == FileManager.default.currentDirectoryPath, "process table: working directory")
        check(ProcessTable.arguments(of: me) == CommandLine.arguments, "process table: arguments")
        check((ProcessTable.cpuTime(of: me) ?? 0) > 0, "process table: CPU time")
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

        hookBridgeTests(check)

        // Other agents' hook files: in a temporary home folder.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("perch-home-\(getpid())")
        setenv("PERCH_HOME", home.path, 1)
        defer { unsetenv("PERCH_HOME"); try? FileManager.default.removeItem(at: home) }
        try? FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try? #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
            .write(to: AgentHooks.codex.configURL, atomically: true, encoding: .utf8)
        do {
            check(AgentHooks.codex.detected && !AgentHooks.gemini.detected, "agents: detects installed agents by config folder")
            for i in AgentHooks.all { try AgentHooks.install(i); try AgentHooks.install(i) }
            let cx = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentHooks.codex.configURL)) as! [String: Any]
            let cxh = cx["hooks"] as! [String: Any]
            check((cxh["Stop"] as! [Any]).count == 2 && (cxh["PermissionRequest"] as! [Any]).count == 1, "codex hooks: added once, user's kept")
            let perm = ((cxh["PermissionRequest"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]])[0]
            check((perm["command"] as? String)?.hasSuffix("--hook permission --agent codex") == true && perm["timeout"] as? Int == 600,
                  "codex hooks: command and timeout")
            let cu = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentHooks.cursor.configURL)) as! [String: Any]
            let stopEntry = ((cu["hooks"] as! [String: Any])["stop"] as! [[String: Any]])[0]
            check(cu["version"] as? Int == 1 && (stopEntry["command"] as? String)?.contains("--agent cursor") == true,
                  "cursor hooks: version 1, flat entries")
            let ge = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentHooks.gemini.configURL)) as! [String: Any]
            let geh = (((ge["hooks"] as! [String: Any])["AfterAgent"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]])[0]
            check(geh["timeout"] as? Int == 5000 && geh["name"] as? String == "perch-done", "gemini hooks: named, timeout in ms")
            check(AgentHooks.all.allSatisfy { AgentHooks.status($0) == .current }, "agents: status current after install")
            for i in AgentHooks.all { try AgentHooks.remove(i) }
            let back = try JSONSerialization.jsonObject(with: Data(contentsOf: AgentHooks.codex.configURL)) as! [String: Any]
            let backHooks = back["hooks"] as! [String: Any]
            check(backHooks.count == 1 && (backHooks["Stop"] as! [Any]).count == 1, "codex hooks: remove keeps only the user's")
            check(AgentHooks.all.allSatisfy { AgentHooks.status($0) == .none }, "agents: status none after remove")

            // Claude-format Perch hooks copied into Codex's file (no --agent) get replaced, not duplicated.
            let helper = AgentMonitor.helperPath
            let copied = #"{"hooks":{"PermissionRequest":[{"hooks":[{"type":"command","command":"\"HELPER\" --hook permission","timeout":600}]}],"#
                + #""PreToolUse":[{"matcher":"AskUserQuestion","hooks":[{"type":"command","command":"\"HELPER\" --hook question","timeout":600}]}],"#
                + #""Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
            try copied.replacingOccurrences(of: "HELPER", with: helper).write(to: AgentHooks.codex.configURL, atomically: true, encoding: .utf8)
            check(AgentHooks.status(AgentHooks.codex) == .none, "codex: copied Claude hooks alone aren't 'connected'")
            try AgentHooks.install(AgentHooks.codex)
            let fixed = (try JSONSerialization.jsonObject(with: Data(contentsOf: AgentHooks.codex.configURL)) as! [String: Any])["hooks"] as! [String: Any]
            let perms = (fixed["PermissionRequest"] as! [[String: Any]]).flatMap { ($0["hooks"] as! [[String: Any]]).compactMap { $0["command"] as? String } }
            check(perms.count == 1 && perms[0].hasSuffix("--agent codex") && fixed["PreToolUse"] == nil
                  && (fixed["Stop"] as! [Any]).count == 2, "codex: copied Claude-format Perch hooks replaced, user's kept")
            check(AgentHooks.status(AgentHooks.codex) == .current, "codex: status current after cleanup")
            var both = fixed
            both["PreToolUse"] = [["matcher": "AskUserQuestion", "hooks": [["type": "command", "command": "\"\(helper)\" --hook question"]]]]
            try JSONSerialization.data(withJSONObject: ["hooks": both]).write(to: AgentHooks.codex.configURL)
            check(AgentHooks.status(AgentHooks.codex) == .outdated, "codex: stray copied hook shows Update")
        } catch { check(false, "agents: \(error)") }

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
                check(hooks["Notification"] != nil && hooks["UserPromptSubmit"] != nil && hooks["PermissionRequest"] != nil, "hooks: adds Notification, UserPromptSubmit, PermissionRequest")
                let pre = (hooks["PreToolUse"] as? [[String: Any]])?.first
                check(pre?["matcher"] as? String == "AskUserQuestion"
                      && ((pre?["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int) == 600, "hooks: question hook with matcher and timeout")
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

    /// Runs the real hook helper (this binary with --hook) against the real socket server and request queue.
    static func hookBridgeTests(_ check: (Bool, String) -> Void) {
        // Never touch the running app's socket.
        setenv("PERCH_HOOK_SOCKET", NSTemporaryDirectory() + "perch-test-\(getpid()).sock", 1)
        Prefs.register()
        UserDefaults.standard.set(true, forKey: Prefs.approveInNotch)
        UserDefaults.standard.set(12.0, forKey: Prefs.replyWindow)
        let requests = AgentRequests.shared
        requests.headless = true
        requests.start()

        let socket = HookBridge.socketPath
        func spin(until done: () -> Bool, timeout: TimeInterval = 5) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return done()
        }
        /// Starts the helper; returns a function that waits for its output.
        func runHelper(_ event: String, _ payload: [String: Any], agent: String? = nil) -> (Process, () -> [String: Any]?) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            p.arguments = ["--hook", event] + (agent.map { ["--agent", $0] } ?? [])
            var env = ProcessInfo.processInfo.environment
            env["PERCH_HOOK_SOCKET"] = socket
            p.environment = env
            let inPipe = Pipe(), outPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            try? p.run()
            inPipe.fileHandleForWriting.write(try! JSONSerialization.data(withJSONObject: payload))
            try? inPipe.fileHandleForWriting.close()
            var output: Data?
            DispatchQueue.global().async {
                let d = outPipe.fileHandleForReading.readDataToEndOfFile()
                DispatchQueue.main.async { output = d }
            }
            return (p, {
                _ = spin(until: { output != nil })
                guard let d = output, !d.isEmpty else { return [:] }
                return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            })
        }
        let base: [String: Any] = ["session_id": "t", "cwd": "/tmp/demo-project", "transcript_path": "/nonexistent.jsonl"]

        // 1. Permission → Allow
        var payload = base
        payload["hook_event_name"] = "PermissionRequest"
        payload["tool_name"] = "Bash"
        payload["tool_input"] = ["command": "rm -rf node_modules", "description": "Remove node_modules"]
        payload["permission_suggestions"] = [["type": "addRules", "behavior": "allow", "destination": "localSettings",
                                              "rules": [["toolName": "Bash", "ruleContent": "rm -rf node_modules"]]]]
        var (_, wait) = runHelper("permission", payload)
        check(spin(until: { requests.current != nil }), "hooks: permission request reaches the notch")
        if case .permission(let tool, let command, let detail, let always)? = requests.current?.kind {
            check(tool == "run a command" && command == "rm -rf node_modules" && detail == "Remove node_modules" && always,
                  "hooks: card shows the command")
        } else { check(false, "hooks: card shows the command") }
        check(requests.current?.project == "demo-project", "hooks: card names the project")
        requests.allow(requests.current!.id)
        var out = wait()
        let decision = ((out?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        check((out?["hookSpecificOutput"] as? [String: Any])?["hookEventName"] as? String == "PermissionRequest"
              && decision?["behavior"] as? String == "allow" && decision?["updatedPermissions"] == nil,
              "hooks: Allow → {decision: {behavior: allow}}")

        // 2. Permission → Always allow
        (_, wait) = runHelper("permission", payload)
        _ = spin(until: { requests.current != nil })
        requests.allow(requests.current!.id, always: true)
        out = wait()
        let always = ((out?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        check((always?["updatedPermissions"] as? [[String: Any]])?.first?["destination"] as? String == "localSettings",
              "hooks: Always → passes Claude's suggested rule")

        // 3. Permission → Deny with a note
        (_, wait) = runHelper("permission", payload)
        _ = spin(until: { requests.current != nil })
        requests.deny(requests.current!.id, message: "use npm ci instead")
        out = wait()
        let denied = ((out?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        check(denied?["behavior"] as? String == "deny" && (denied?["message"] as? String)?.contains("use npm ci instead") == true,
              "hooks: Deny + note → behavior deny with message")

        // 4. Question → answer
        var question = base
        question["hook_event_name"] = "PreToolUse"
        question["tool_name"] = "AskUserQuestion"
        question["tool_input"] = ["questions": [["question": "Which database?", "header": "DB", "multiSelect": false,
                                                 "options": [["label": "Postgres", "description": "Relational"],
                                                             ["label": "SQLite", "description": "File"]]]]]
        (_, wait) = runHelper("question", question)
        _ = spin(until: { requests.current != nil })
        if case .questions(let qs)? = requests.current?.kind {
            check(qs.first?.options.map(\.label) == ["Postgres", "SQLite"], "hooks: question options parsed")
        } else { check(false, "hooks: question options parsed") }
        requests.answer(requests.current!.id, answers: ["Which database?": "SQLite"])
        out = wait()
        let hso = out?["hookSpecificOutput"] as? [String: Any]
        let updated = hso?["updatedInput"] as? [String: Any]
        check(hso?["permissionDecision"] as? String == "allow"
              && (updated?["answers"] as? [String: String])?["Which database?"] == "SQLite"
              && (updated?["questions"] as? [Any])?.count == 1,
              "hooks: answer → allow + updatedInput with questions and answers")

        // 5. Finished → reply
        var stop = base
        stop["hook_event_name"] = "Stop"
        stop["stop_hook_active"] = false
        stop["last_assistant_message"] = "**Done.** I fixed the bug in `Login.swift`."
        (_, wait) = runHelper("stop", stop)
        _ = spin(until: { requests.current != nil })
        if case .finished(let message)? = requests.current?.kind {
            check(message == "Done. I fixed the bug in Login.swift.", "hooks: finished card shows Claude's last message")
        } else { check(false, "hooks: finished card shows Claude's last message") }
        requests.reply(requests.current!.id, text: "Now add a test for it")
        out = wait()
        check(out?["decision"] as? String == "block" && (out?["reason"] as? String)?.contains("Now add a test for it") == true,
              "hooks: reply → decision block with the message")

        // 6. Finished, ignored → no decision after the reply window
        UserDefaults.standard.set(1.0, forKey: Prefs.replyWindow)
        (_, wait) = runHelper("stop", stop)
        _ = spin(until: { requests.current != nil })
        out = wait()
        check(out?.isEmpty == true && spin(until: { requests.current == nil }), "hooks: ignored reply box closes with no decision")

        // 7. Claude gives up waiting (hook killed) → card disappears
        let (proc, _) = runHelper("permission", payload)
        _ = spin(until: { requests.current != nil })
        proc.terminate()
        check(spin(until: { requests.current == nil }), "hooks: card removed when Claude stops waiting")

        // 7b. Answered in the terminal / Claude app → card closes from the session log
        let log = NSTemporaryDirectory() + "perch-test-\(getpid()).jsonl"
        func line(_ obj: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)! + "\n"
        }
        func toolUse(_ id: String, _ input: [String: Any]) -> String {
            line(["type": "assistant", "message": ["role": "assistant", "stop_reason": "tool_use",
                                                   "content": [["type": "tool_use", "id": id, "name": "Bash", "input": input]]]])
        }
        func toolResult(_ id: String) -> String {
            line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]]])
        }
        func append(_ s: String) {
            let fh = FileHandle(forWritingAtPath: log)!
            fh.seekToEndOfFile(); fh.write(Data(s.utf8)); try? fh.close()
        }
        let input = payload["tool_input"] as! [String: Any]
        // An earlier run of the same command, already finished, then the one now waiting.
        try? (toolUse("toolu_old", input) + toolResult("toolu_old") + toolUse("toolu_new", input))
            .write(toFile: log, atomically: true, encoding: .utf8)
        var logged = payload
        logged["transcript_path"] = log
        (_, wait) = runHelper("permission", logged)
        _ = spin(until: { requests.current != nil })
        for _ in 0..<3 { requests.checkAnsweredElsewhere() }
        check(requests.current != nil, "hooks: an earlier identical command doesn't close the card")
        let result = toolResult("toolu_new")   // one string: key order can differ between two encodings
        append(String(result.prefix(20)))       // half-written line
        requests.checkAnsweredElsewhere()
        check(requests.current != nil, "hooks: a half-written log line is ignored")
        append(String(result.dropFirst(20)))
        out = wait()
        check(out?.isEmpty == true && spin(until: { requests.current == nil }, timeout: 3),
              "hooks: answered elsewhere → card closes, no decision sent")

        // The turn ended without the call (denied in the app or interrupted).
        try? toolUse("toolu_x", input).write(toFile: log, atomically: true, encoding: .utf8)
        (_, wait) = runHelper("permission", logged)
        _ = spin(until: { requests.current != nil })
        append(line(["type": "assistant", "message": ["role": "assistant", "stop_reason": "end_turn",
                                                       "content": [["type": "text", "text": "OK, I won't."]]]]))
        out = wait()
        check(out?.isEmpty == true && spin(until: { requests.current == nil }, timeout: 3), "hooks: turn ended → card closes")

        // Claude gives the tool call's id directly.
        try? "".write(toFile: log, atomically: true, encoding: .utf8)
        var withID = logged
        withID["tool_use_id"] = "toolu_direct"
        (_, wait) = runHelper("permission", withID)
        _ = spin(until: { requests.current != nil })
        append(toolResult("toolu_direct"))
        out = wait()
        check(out?.isEmpty == true && spin(until: { requests.current == nil }, timeout: 3), "hooks: tool_use_id from the hook is used")

        // You typed a new message to that session → its finished card closes.
        UserDefaults.standard.set(12.0, forKey: Prefs.replyWindow)
        (_, wait) = runHelper("stop", stop)
        _ = spin(until: { requests.current != nil })
        var prompt = base
        prompt["hook_event_name"] = "UserPromptSubmit"
        prompt["prompt"] = "something else"
        let (_, promptWait) = runHelper("prompt", prompt)
        _ = promptWait()
        out = wait()
        check(out?.isEmpty == true && spin(until: { requests.current == nil }), "hooks: new message → that session's card closes")
        try? FileManager.default.removeItem(atPath: log)

        // Other agents
        UserDefaults.standard.set(30.0, forKey: Prefs.replyWindow)
        // Codex: same PermissionRequest format as Claude, no "always" rule.
        var codex: [String: Any] = ["session_id": "c1", "turn_id": "t1", "cwd": "/tmp/codex-project", "hook_event_name": "PermissionRequest",
                                    "tool_name": "Bash", "tool_input": ["command": "git push --force", "description": "Force push"],
                                    "permission_mode": "default", "model": "gpt-5"]
        (_, wait) = runHelper("permission", codex, agent: "codex")
        check(spin(until: { requests.current != nil }), "codex: permission reaches the notch")
        if case .permission(_, let command, _, let always)? = requests.current?.kind {
            check(command == "git push --force" && !always && requests.current?.agent == .codex && requests.current?.project == "codex-project",
                  "codex: card shows the command, project and agent")
        } else { check(false, "codex: card shows the command, project and agent") }
        requests.deny(requests.current!.id, message: "not on main")
        out = wait()
        let codexDecision = (out?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
        check(codexDecision?["behavior"] as? String == "deny" && (codexDecision?["message"] as? String)?.contains("not on main") == true,
              "codex: Deny → PermissionRequest deny with message")
        codex["hook_event_name"] = "Stop"
        codex["last_assistant_message"] = "Pushed the branch."
        (_, wait) = runHelper("stop", codex, agent: "codex")
        _ = spin(until: { requests.current != nil })
        requests.release(requests.current!.id)
        out = wait()
        check(out != nil && out?.isEmpty == true, "codex: Stop with no reply → {} (Codex needs JSON)")

        // Cursor: replies go back as followup_message; prompts must answer continue: true.
        let cursorBase: [String: Any] = ["conversation_id": "cur1", "generation_id": "g1", "workspace_roots": ["/tmp/cursor-project"],
                                         "cursor_version": "2.0", "user_email": "x@example.com"]
        var cursor = cursorBase
        cursor["hook_event_name"] = "afterAgentResponse"
        cursor["text"] = "Renamed the **component**."
        (_, wait) = runHelper("response", cursor, agent: "cursor")
        out = wait()
        check(out != nil && out?.isEmpty == true, "cursor: afterAgentResponse → {}")
        cursor = cursorBase
        cursor["hook_event_name"] = "stop"
        cursor["status"] = "completed"
        cursor["loop_count"] = 0
        (_, wait) = runHelper("stop", cursor, agent: "cursor")
        _ = spin(until: { requests.current != nil })
        if case .finished(let message)? = requests.current?.kind {
            check(message == "Renamed the component." && requests.current?.agent == .cursor && requests.current?.project == "cursor-project",
                  "cursor: finished card shows its last answer")
        } else { check(false, "cursor: finished card shows its last answer") }
        requests.reply(requests.current!.id, text: "Also update the tests")
        out = wait()
        check(out?["followup_message"] as? String == "Also update the tests", "cursor: reply → followup_message")
        cursor["status"] = "aborted"
        (_, wait) = runHelper("stop", cursor, agent: "cursor")
        out = wait()
        check(out != nil && out?.isEmpty == true && requests.current == nil, "cursor: aborted turn → no reply card")
        cursor = cursorBase
        cursor["hook_event_name"] = "beforeSubmitPrompt"
        cursor["prompt"] = "hi"
        (_, wait) = runHelper("prompt", cursor, agent: "cursor")
        out = wait()
        check(out?["continue"] as? Bool == true, "cursor: prompt → continue: true")

        // Gemini: alerts only; never blocks a tool.
        let gemini: [String: Any] = ["session_id": "g", "cwd": "/tmp/gemini-project", "hook_event_name": "Notification",
                                     "notification_type": "ToolPermission", "message": "Allow shell?", "timestamp": "2026-12-16T00:00:00Z"]
        (_, wait) = runHelper("notification", gemini, agent: "gemini")
        out = wait()
        check(out != nil && out?.isEmpty == true && requests.current == nil, "gemini: notification → {} and no card")
        UserDefaults.standard.set(1.0, forKey: Prefs.replyWindow)

        // The perch command
        func runCLI(_ args: [String], wait limit: TimeInterval = 5) -> (Process, () -> (Int32, String)) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            p.arguments = ["--cli"] + args
            var env = ProcessInfo.processInfo.environment
            env["PERCH_HOOK_SOCKET"] = socket
            p.environment = env
            let outPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = outPipe // stderr too, so a wrong "isn't running" warning shows up in tests
            try? p.run()
            var output: Data?
            DispatchQueue.global().async {
                let d = outPipe.fileHandleForReading.readDataToEndOfFile()
                DispatchQueue.main.async { output = d }
            }
            return (p, {
                _ = spin(until: { output != nil && !p.isRunning }, timeout: limit)
                return (p.isRunning ? -1 : p.terminationStatus, String(decoding: output ?? Data(), as: UTF8.self))
            })
        }
        let tasks = ScriptTasks.shared
        var (_, cli) = runCLI(["status", "Deploying", "to", "staging", "--progress", "40%", "--name", "deploy", "--detail", "step 2"])
        let first = cli()
        check(first.0 == 0 && spin(until: { tasks.current?.name == "deploy" }), "cli: status exits 0 and shows a task")
        check(first.1.isEmpty, "cli: status prints nothing when Perch is running (got: \(first.1))")
        check(tasks.current?.title == "Deploying to staging" && tasks.current?.progress == 0.4 && tasks.current?.detail == "step 2",
              "cli: status title, progress and detail")
        (_, cli) = runCLI(["status", "Uploading", "--progress", "0.8", "--name", "deploy"])
        check(cli().0 == 0 && spin(until: { tasks.current?.progress == 0.8 }) && tasks.tasks.count == 1 && tasks.current?.detail == "step 2",
              "cli: status updates the same task")
        (_, cli) = runCLI(["done", "--name", "deploy"])
        check(cli().0 == 0 && spin(until: { tasks.tasks.isEmpty }), "cli: done removes the task")
        if case .taskDone(let title, true)? = ActivityCenter.shared.alert?.kind {
            check(title == "Uploading", "cli: done alert uses the task's title")
        } else { check(false, "cli: done alert uses the task's title") }
        let (askProc, askWait) = runCLI(["ask", "Deploy to production?", "--detail", "main → prod"])
        check(spin(until: { requests.current?.agent == .script }), "cli: ask shows a card")
        if case .permission(_, let question, let detail, false)? = requests.current?.kind {
            check(question == "Deploy to production?" && detail == "main → prod", "cli: ask card shows the question")
        } else { check(false, "cli: ask card shows the question") }
        requests.allow(requests.current!.id)
        check(askWait().0 == 0, "cli: Allow → exit 0")
        _ = askProc
        (_, cli) = runCLI(["ask", "Delete the cache?"])
        _ = spin(until: { requests.current != nil })
        requests.deny(requests.current!.id, message: "use the staging bucket")
        let deniedRun = cli()
        check(deniedRun.0 == 1 && deniedRun.1.trimmingCharacters(in: .whitespacesAndNewlines) == "use the staging bucket",
              "cli: Deny → exit 1 and prints the note")
        (_, cli) = runCLI(["ask", "Quick?", "--timeout", "5"], wait: 12)
        _ = spin(until: { requests.current != nil })
        check(cli().0 == 2, "cli: unanswered → exit 2")
        (_, cli) = runCLI(["bogus"])
        check(cli().0 == 64, "cli: unknown command → usage, exit 64")
        check(PerchCLI.parse(["status", "x", "--progress", "150"])?["progress"] as? Double == 1, "cli: progress clamps to 100%")

        // 8. Perch not running → helper says nothing, quickly
        HookServer.shared.stop()
        let start = Date()
        (_, wait) = runHelper("permission", payload)
        out = wait()
        check(out?.isEmpty == true && Date().timeIntervalSince(start) < 2, "hooks: no Perch → no decision (normal prompt)")
        (_, wait) = runHelper("prompt", ["conversation_id": "x", "prompt": "hi"], agent: "cursor")
        check(wait()?["continue"] as? Bool == true, "cursor: no Perch → still continue: true")
        (_, cli) = runCLI(["status", "Still fine"])
        check(cli().0 == 0, "cli: no Perch → status still exits 0")
        (_, cli) = runCLI(["ask", "Anyone there?"])
        check(cli().0 == 2, "cli: no Perch → ask exits 2")

        // 9. Turned off → no decision
        UserDefaults.standard.set(false, forKey: Prefs.approveInNotch)
        HookServer.shared.start()
        (_, wait) = runHelper("permission", payload)
        out = wait()
        check(out?.isEmpty == true && requests.current == nil, "hooks: setting off → no decision")
        HookServer.shared.stop()
        UserDefaults.standard.set(true, forKey: Prefs.approveInNotch)
        UserDefaults.standard.set(12.0, forKey: Prefs.replyWindow)
    }
}
