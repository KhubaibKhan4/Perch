import AppKit
import SwiftUI

/// One running AI coding agent (Claude Code, Codex, …) found on this Mac.
struct AgentSession: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case claude, codex, cursor, gemini, opencode, aider

        var name: String {
            switch self {
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .cursor: "Cursor Agent"
            case .gemini: "Gemini CLI"
            case .opencode: "OpenCode"
            case .aider: "Aider"
            }
        }
        var shortName: String { self == .claude ? "Claude" : name.components(separatedBy: " ").first ?? name }

        var color: Color {
            switch self {
            case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
            case .codex: Color(red: 0.55, green: 0.85, blue: 0.75)
            case .cursor: Color(white: 0.85)
            case .gemini: Color(red: 0.45, green: 0.6, blue: 1)
            case .opencode: Color(red: 0.95, green: 0.8, blue: 0.4)
            case .aider: Color(red: 0.4, green: 0.85, blue: 0.45)
            }
        }

        var symbol: String {
            switch self {
            case .claude: "sparkle"
            case .codex: "chevron.left.forwardslash.chevron.right"
            case .cursor: "cursorarrow.rays"
            case .gemini: "diamond.fill"
            case .opencode: "terminal.fill"
            case .aider: "wand.and.stars"
            }
        }

        /// Matches the executable (or script) names these tools run as.
        static func detect(args: [String]) -> Kind? {
            detect(exec: args.first ?? "", commandLine: args.joined(separator: " "))
        }

        static func isInterpreter(_ exec: String) -> Bool {
            ["node", "bun", "deno", "python", "python3"].contains((exec as NSString).lastPathComponent.lowercased())
        }

        /// `exec` is the full executable path (may contain spaces); `commandLine` is needed for node/python tools.
        static func detect(exec: String, commandLine: String?) -> Kind? {
            let rawName = (exec as NSString).lastPathComponent
            // Skip desktop apps (e.g. Claude.app's "Claude"), but keep Claude Code, which the
            // desktop app ships inside a lowercase "claude.app" bundle.
            if exec.contains(".app/Contents/MacOS/") && rawName != "claude" { return nil }
            let name = rawName.lowercased()
            let direct: [String: Kind] = ["claude": .claude, "codex": .codex, "cursor-agent": .cursor,
                                          "gemini": .gemini, "opencode": .opencode, "aider": .aider]
            if let k = direct[name] { return k }
            guard isInterpreter(exec), let script = commandLine?.lowercased() else { return nil }
            if script.contains("claude-code") || script.contains("/claude ") || script.hasSuffix("/claude") { return .claude }
            if script.contains("@openai/codex") || script.contains("/codex ") || script.hasSuffix("/codex") { return .codex }
            if script.contains("gemini-cli") || script.contains("/gemini ") || script.hasSuffix("/gemini") { return .gemini }
            if script.contains("opencode") { return .opencode }
            if script.contains("/aider ") || script.hasSuffix("/aider") { return .aider }
            return nil
        }
    }

    enum State: String { case working, idle, waiting }

    let pid: Int32
    let kind: Kind
    var cwd: String?
    var state: State
    var cpu: Double
    var startedAt: Date
    var stateSince: Date
    /// Live details from Claude Code's session log (title, current action, task progress).
    var live: ClaudeStatus?

    var id: Int32 { pid }
    var project: String { cwd.map { ($0 as NSString).lastPathComponent } ?? kind.name }
    /// The session's real name when known (e.g. "Fix login bug"), else the folder name.
    var title: String { live?.title ?? project }
    /// What it's doing right now, e.g. "Editing Shelf.swift".
    var activity: String? {
        switch state {
        case .waiting: live?.activity == "Asking you a question" ? "Asking you a question" : "Needs your approval"
        case .idle: live?.turnEnded == true ? "Finished" : nil
        case .working: live?.activity ?? "Working…"
        }
    }
}

/// Finds running coding agents and tracks whether each is working, idle or waiting for you.
final class AgentMonitor: ObservableObject {
    static let shared = AgentMonitor()

    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var hooksInstalled = false

    private var timer: Timer?
    private let queue = DispatchQueue(label: "perch.agents", qos: .utility)
    private var cwdCache: [Int32: String] = [:]
    private var commandLines: [Int32: String] = [:]
    private var transcripts: [Int32: ClaudeTranscript] = [:]
    private var lastAlert: (key: String, at: Date)?
    private var quietSamples: [Int32: Int] = [:]
    /// Latest state reported by Claude Code's own hooks, by project folder name.
    private var hookState: [String: (state: AgentSession.State, at: Date)] = [:]

    var waiting: [AgentSession] { sessions.filter { $0.state == .waiting } }
    var working: [AgentSession] { sessions.filter { $0.state == .working } }

    /// For renders only.
    func setPreview(_ sessions: [AgentSession], hooks: Bool) { self.sessions = sessions; hooksInstalled = hooks }

    func start() {
        refreshHookStatus()
        scan()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.scan() }
    }

    // MARK: Scanning

    private struct Found { let pid: Int32; let ppid: Int32; let cpu: Double; let elapsed: TimeInterval; let kind: AgentSession.Kind }

    private func scan() {
        queue.async { [weak self] in
            guard let self else { return }
            // comm= is the full executable path, spaces included, so it goes last.
            let output = Self.shell("/bin/ps", ["-axww", "-o", "pid=,ppid=,pcpu=,etime=,comm="])
            var found: [Found] = []
            var seenInterpreters = Set<Int32>()
            for line in output.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
                guard parts.count == 5, let pid = Int32(parts[0]), let ppid = Int32(parts[1]),
                      let cpu = Double(parts[2]) else { continue }
                let exec = String(parts[4]).trimmingCharacters(in: .whitespaces)
                var commandLine: String?
                if AgentSession.Kind.isInterpreter(exec) {
                    seenInterpreters.insert(pid)
                    if self.commandLines[pid] == nil {
                        self.commandLines[pid] = Self.shell("/bin/ps", ["-ww", "-o", "args=", "-p", "\(pid)"])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    commandLine = self.commandLines[pid]
                }
                guard let kind = AgentSession.Kind.detect(exec: exec, commandLine: commandLine) else { continue }
                found.append(Found(pid: pid, ppid: ppid, cpu: cpu, elapsed: Self.parseElapsed(String(parts[3])), kind: kind))
            }
            // Helper processes spawned by an agent (sub-agents etc.) count as part of their parent.
            self.commandLines = self.commandLines.filter { seenInterpreters.contains($0.key) }
            let pids = Set(found.map(\.pid))
            found.removeAll { pids.contains($0.ppid) }
            for f in found where self.cwdCache[f.pid] == nil {
                self.cwdCache[f.pid] = Self.workingDirectory(of: f.pid)
            }
            let cwds = self.cwdCache
            // Follow each Claude Code session's log for its title, current step and progress.
            var live: [Int32: ClaudeStatus] = [:]
            for f in found where f.kind == .claude {
                guard let cwd = cwds[f.pid], let log = ClaudeTranscript.latestLog(forWorkingDirectory: cwd) else { continue }
                if self.transcripts[f.pid]?.url != log { self.transcripts[f.pid] = ClaudeTranscript(url: log) }
                self.transcripts[f.pid]?.update()
                live[f.pid] = self.transcripts[f.pid]?.status
            }
            let alive = Set(found.map(\.pid))
            self.transcripts = self.transcripts.filter { alive.contains($0.key) }
            DispatchQueue.main.async { self.merge(found, cwds: cwds, live: live) }
        }
    }

    private func merge(_ found: [Found], cwds: [Int32: String], live: [Int32: ClaudeStatus] = [:]) {
        let now = Date()
        let previous = Dictionary(uniqueKeysWithValues: sessions.map { ($0.pid, $0) })
        var next: [AgentSession] = []

        for f in found {
            let prev = previous[f.pid]
            let project = cwds[f.pid].map { ($0 as NSString).lastPathComponent } ?? f.kind.name
            var state: AgentSession.State

            let status = live[f.pid]
            if let status {
                // The session log says exactly when a turn starts and ends.
                let recent = now.timeIntervalSince(status.lastEvent) < 20 * 60
                state = !status.turnEnded && recent ? .working : .idle
                if state == .working, ["Asking you a question", "Waiting for plan approval"].contains(status.activity ?? "") {
                    state = .waiting
                }
                if hooksInstalled, let hook = hookState[project], hook.state == .waiting, hook.at > status.lastEvent {
                    state = .waiting
                }
            } else if f.kind == .claude, hooksInstalled, let hook = hookState[project] {
                state = hook.state
                // A busy CPU after "waiting" means you answered and it's working again.
                if state != .working && f.cpu > 8 && now.timeIntervalSince(hook.at) > 4 { state = .working }
            } else if f.cpu >= 1.5 {
                quietSamples[f.pid] = 0
                state = .working
            } else {
                let quiet = (quietSamples[f.pid] ?? 0) + 1
                quietSamples[f.pid] = quiet
                state = quiet >= 3 ? .idle : (prev?.state ?? .idle)
            }
            if status == nil, prev?.state == .waiting, state == .idle { state = .waiting }

            var session = AgentSession(pid: f.pid, kind: f.kind, cwd: cwds[f.pid], state: state, cpu: f.cpu,
                                       startedAt: now.addingTimeInterval(-f.elapsed),
                                       stateSince: prev?.state == state ? (prev?.stateSince ?? now) : now)
            session.live = status
            if let prev, prev.state != state {
                if state == .idle, prev.state == .working || prev.state == .waiting {
                    alertOnce(.agentDone(f.kind.shortName, session.title), for: 5)
                } else if state == .waiting, status != nil {
                    alertOnce(.agentNeedsYou(f.kind.shortName, session.title), for: 6)
                }
            }
            next.append(session)
        }

        // Waiting first, then working, then idle; most recently active first within each.
        let order: [AgentSession.State: Int] = [.waiting: 0, .working: 1, .idle: 2]
        func activeAt(_ s: AgentSession) -> Date { s.live?.lastEvent ?? s.startedAt }
        next.sort { a, b in
            order[a.state]! != order[b.state]! ? order[a.state]! < order[b.state]! : activeAt(a) > activeAt(b)
        }
        if next != sessions { withAnimation(Theme.spring) { sessions = next } }
        let alive = Set(found.map(\.pid))
        cwdCache = cwdCache.filter { alive.contains($0.key) }
        quietSamples = quietSamples.filter { alive.contains($0.key) }
    }

    // MARK: Claude Code hooks  (perch://agent?event=working|waiting|done&project=…)

    func handleHook(event: String, project: String?) {
        let state: AgentSession.State
        switch event {
        case "waiting": state = .waiting
        case "done": state = .idle
        default: state = .working
        }
        let key = project ?? sessions.first(where: { $0.kind == .claude })?.project ?? "Claude Code"
        hookState[key] = (state, Date())
        switch event {
        case "waiting":
            alertOnce(.agentNeedsYou("Claude", title(forProject: key)), for: 6)
        case "done":
            alertOnce(.agentDone("Claude", title(forProject: key)), for: 5)
        default: break
        }
        scan()
    }

    static var settingsURL: URL {
        if let override = ProcessInfo.processInfo.environment["PERCH_CLAUDE_SETTINGS"] { return URL(fileURLWithPath: override) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }
    /// Perch's hooks are recognised by these strings: the current helper and the older perch:// links.
    private static let markers = ["--hook ", "perch://agent"]

    /// The helper Claude Code runs: this copy of Perch in hook mode.
    static var helperPath: String {
        Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
    }

    private static func hookCommand(_ event: String) -> String {
        "\"\(helperPath)\" --hook \(event)"
    }

    /// (Claude Code event, Perch helper event, matcher, timeout in seconds)
    private static let hookSpecs: [(String, String, String?, Int)] = [
        ("UserPromptSubmit", "prompt", nil, 5),
        ("Notification", "notification", nil, 5),
        ("PermissionRequest", "permission", nil, 600),
        ("PreToolUse", "question", "AskUserQuestion", 600),
        ("Stop", "stop", nil, 600),
    ]
    private static let allEvents = ["UserPromptSubmit", "Notification", "PermissionRequest", "PreToolUse", "Stop"]

    enum HookStatus { case none, current, outdated }

    static func hookStatus() -> HookStatus {
        guard let text = try? String(contentsOf: settingsURL, encoding: .utf8) else { return .none }
        let ours = text.contains("perch://agent") || (text.contains("--hook ") && text.contains("Perch"))
        guard ours else { return .none }
        return text.contains(helperPath) && text.contains("--hook permission") && !text.contains("perch://agent")
            ? .current : .outdated
    }

    static func hooksPresent() -> Bool { hookStatus() != .none }

    @Published private(set) var hooksOutdated = false

    func refreshHookStatus() {
        let status = Self.hookStatus()
        hooksInstalled = status != .none
        hooksOutdated = status == .outdated
    }

    /// Adds Perch's hooks to ~/.claude/settings.json (after saving a backup copy). Existing hooks are kept,
    /// and older Perch hooks are replaced.
    func installHooks() throws {
        try updateSettings { hooks in
            for event in Self.allEvents {
                guard var list = hooks[event] as? [[String: Any]] else { continue }
                list.removeAll { Self.containsMarker($0) }
                hooks[event] = list.isEmpty ? nil : list
            }
            for (event, arg, matcher, timeout) in Self.hookSpecs {
                var list = (hooks[event] as? [[String: Any]]) ?? []
                var entry: [String: Any] = ["hooks": [["type": "command", "command": Self.hookCommand(arg), "timeout": timeout]]]
                if let matcher { entry["matcher"] = matcher }
                list.append(entry)
                hooks[event] = list
            }
        }
        refreshHookStatus()
    }

    func removeHooks() throws {
        try updateSettings { hooks in
            for event in Self.allEvents {
                guard var list = hooks[event] as? [[String: Any]] else { continue }
                list.removeAll { Self.containsMarker($0) }
                hooks[event] = list.isEmpty ? nil : list
            }
        }
        refreshHookStatus()
    }

    /// Records a state reported by a hook (no alert; the notch card is the alert).
    func markHook(project: String, state: AgentSession.State) {
        hookState[project] = (state, Date())
        scan()
    }

    private func updateSettings(_ change: (inout [String: Any]) -> Void) throws {
        let url = Self.settingsURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url) {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "Perch", code: 1, userInfo: [NSLocalizedDescriptionKey: "settings.json isn't a JSON object"])
            }
            root = parsed
            try data.write(to: url.deletingLastPathComponent().appendingPathComponent("settings.json.perch-backup"))
        }
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        change(&hooks)
        root["hooks"] = hooks.isEmpty ? nil : hooks
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: url, options: .atomic)
    }

    private static func containsMarker(_ entry: [String: Any]) -> Bool {
        ((entry["hooks"] as? [[String: Any]]) ?? []).contains { hook in
            guard let command = hook["command"] as? String else { return false }
            return command.contains("perch://agent") || (command.contains("--hook ") && command.contains("Perch"))
        }
    }

    // MARK: Actions

    /// Brings forward the terminal or editor window this agent runs in.
    func jump(to session: AgentSession) {
        queue.async {
            var pid = session.pid
            for _ in 0..<20 {
                if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
                    DispatchQueue.main.async {
                        NotchController.shared.collapse(restoreFocus: false)
                        app.activate()
                    }
                    return
                }
                let parent = Self.shell("/bin/ps", ["-o", "ppid=", "-p", "\(pid)"]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let next = Int32(parent), next > 1 else { break }
                pid = next
            }
            if let cwd = session.cwd {
                DispatchQueue.main.async { NSWorkspace.shared.open(URL(fileURLWithPath: cwd)) }
            }
        }
    }

    func reveal(_ session: AgentSession) {
        guard let cwd = session.cwd else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
    }

    // MARK: Helpers

    /// Shows an alert unless the same one was just shown (hooks and the session log can both report it).
    private func alertOnce(_ kind: IslandAlert.Kind, for seconds: TimeInterval) {
        guard UserDefaults.standard.bool(forKey: Prefs.agentAlerts) else { return }
        let key = "\(kind)"
        if let last = lastAlert, last.key == key, Date().timeIntervalSince(last.at) < 8 { return }
        lastAlert = (key, Date())
        if case .agentNeedsYou = kind { NSSound(named: "Tink")?.play() }
        ActivityCenter.shared.show(IslandAlert(kind: kind), for: seconds)
    }

    private func title(forProject project: String) -> String {
        sessions.first { $0.kind == .claude && $0.project == project }?.title ?? project
    }

    static func shell(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private static func workingDirectory(of pid: Int32) -> String? {
        let out = shell("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"])
        return out.split(separator: "\n").first { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
    }

    /// ps etime: [[dd-]hh:]mm:ss
    static func parseElapsed(_ s: String) -> TimeInterval {
        var days = 0.0
        var rest = Substring(s)
        if let dash = s.firstIndex(of: "-") { days = Double(s[..<dash]) ?? 0; rest = s[s.index(after: dash)...] }
        let parts = rest.split(separator: ":").compactMap { Double($0) }
        var total = 0.0
        for p in parts { total = total * 60 + p }
        return days * 86400 + total
    }
}
