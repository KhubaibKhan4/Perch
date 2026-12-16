import Foundation
import SwiftUI

// MARK: - The `perch` command (runs in the script's terminal, then exits)

/// `perch` lets any script or tool use the island:
///
///     perch status "Deploying to staging" --progress 40%
///     perch done "Deployed"            perch fail "Tests failed"
///     perch notify "Backup finished"   perch clear
///     perch ask "Deploy to production?" && ./deploy.sh
///
/// It's this same binary, linked as `perch` (Perch --install-cli) or run as `Perch --cli …`.
/// It talks to the running app over the hook socket; if Perch isn't running, status messages are
/// skipped quietly so scripts never break, and `ask` exits 2.
enum PerchCLI {
    static let usage = """
    Usage: perch <command> [text] [options]

      status <text>   Show a live task in the notch until done/fail/clear.
                        --progress <0-1 or N%>   --detail <text>   --name <id>   --symbol <SF Symbol>
      done [text]     Mark the task finished (shows a short "done" alert).
      fail [text]     Mark the task failed.
      notify <text>   Show a short message.
      ask <question>  Ask yes/no in the notch. Exit 0 = Allow, 1 = Deny, 2 = no answer or Perch not running.
                        --detail <text>   --timeout <seconds, default 120>
                      If you deny with a note, the note is printed.
      clear           Remove the task (or all tasks with --all).

    --name keeps several tasks apart (default: "default").
    """

    static func runIfRequested() {
        if CommandLine.arguments.contains("--install-cli") {
            do { print("Linked \(try installLink()) → \(AgentMonitor.helperPath)"); exit(0) }
            catch { FileHandle.standardError.write(Data("Couldn't link perch: \(error.localizedDescription)\n".utf8)); exit(1) }
        }
        var args = Array(CommandLine.arguments.dropFirst())
        let invokedAsPerch = (CommandLine.arguments.first.map { ($0 as NSString).lastPathComponent } ?? "") == "perch"
        if let i = args.firstIndex(of: "--cli") { args.remove(at: i) } else if !invokedAsPerch { return }
        signal(SIGPIPE, SIG_IGN)
        exit(run(args))
    }

    /// Parses the command line into the request sent to the app.
    static func parse(_ args: [String]) -> [String: Any]? {
        guard let command = args.first, ["status", "done", "fail", "notify", "ask", "clear"].contains(command) else { return nil }
        var r: [String: Any] = ["perch_event": "cli", "command": command, "name": "default"]
        var text: [String] = []
        var i = 1
        while i < args.count {
            let a = args[i]
            func value() -> String? { i + 1 < args.count ? args[i + 1] : nil }
            switch a {
            case "--progress":
                guard let v = value() else { return nil }
                let n = v.hasSuffix("%") ? Double(v.dropLast()).map { $0 / 100 } : Double(v).map { $0 > 1 ? $0 / 100 : $0 }
                guard let n else { return nil }
                r["progress"] = min(max(n, 0), 1); i += 2
            case "--detail", "--name", "--symbol", "--timeout":
                guard let v = value() else { return nil }
                let key = String(a.dropFirst(2))
                r[key] = key == "timeout" ? (Double(v) as Any) : v
                if key == "timeout", Double(v) == nil { return nil }
                i += 2
            case "--all": r["all"] = true; i += 1
            default: text.append(a); i += 1
            }
        }
        if !text.isEmpty { r["text"] = text.joined(separator: " ") }
        if ["status", "notify", "ask"].contains(command), r["text"] == nil { return nil }
        if let cwd = Optional(FileManager.default.currentDirectoryPath) { r["cwd"] = cwd }
        return r
    }

    static func run(_ args: [String]) -> Int32 {
        if args.isEmpty || ["help", "-h", "--help"].contains(args[0]) { print(usage); return args.isEmpty ? 64 : 0 }
        guard let request = parse(args) else {
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            return 64
        }
        let isAsk = request["command"] as? String == "ask"
        guard let reply = HookClient.ask(request) else {
            FileHandle.standardError.write(Data("perch: Perch isn't running.\n".utf8))
            return isAsk ? 2 : 0
        }
        guard isAsk else { return 0 }
        let obj = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        let decision = (obj?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
        switch decision?["behavior"] as? String {
        case "allow": return 0
        case "deny":
            if let note = ScriptTasks.note(fromDenial: decision?["message"] as? String) { print(note) }
            return 1
        default: return 2
        }
    }

    /// Links `perch` into ~/.local/bin (no admin password needed).
    static func installLink() throws -> String {
        let bin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let link = bin.appendingPathComponent("perch")
        try? FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: AgentMonitor.helperPath)
        return link.path
    }

    static var linkInstalled: Bool {
        let link = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/perch").path
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == AgentMonitor.helperPath
    }
}

// MARK: - Tasks shown in the island (inside the app)

final class ScriptTasks: ObservableObject {
    static let shared = ScriptTasks()

    struct Task: Identifiable, Equatable {
        let name: String
        var title: String
        var detail: String?
        var progress: Double?
        var symbol: String
        var updated: Date
        var id: String { name }
    }

    @Published private(set) var tasks: [Task] = []
    /// The most recently updated task, which the closed island shows.
    var current: Task? { tasks.max { $0.updated < $1.updated } }

    /// A task that stops updating is dropped after this long, so a crashed script doesn't stay up forever.
    static let staleAfter: TimeInterval = 15 * 60
    private var sweep: Timer?

    /// For renders only.
    func setPreview(_ tasks: [Task]) { self.tasks = tasks }

    /// Handles everything but `ask`, which goes through the approval cards.
    func handle(_ r: [String: Any]) {
        let name = r["name"] as? String ?? "default"
        let text = r["text"] as? String
        switch r["command"] as? String {
        case "status":
            var t = tasks.first { $0.name == name } ?? Task(name: name, title: text ?? "Working", detail: nil, progress: nil,
                                                             symbol: "terminal", updated: Date())
            if let text { t.title = text }
            if r.keys.contains("detail") { t.detail = r["detail"] as? String }
            if let p = r["progress"] as? Double { t.progress = p }
            if let s = r["symbol"] as? String, NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil { t.symbol = s }
            t.updated = Date()
            withAnimation(Theme.spring) {
                if let i = tasks.firstIndex(where: { $0.name == name }) { tasks[i] = t } else { tasks.append(t) }
            }
            startSweeping()
        case "done", "fail":
            let success = r["command"] as? String == "done"
            let old = tasks.first { $0.name == name }
            remove(name)
            let title = text ?? old?.title ?? (success ? "Done" : "Failed")
            ActivityCenter.shared.show(IslandAlert(kind: .taskDone(title, success)), for: success ? 4 : 6)
            if UserDefaults.standard.bool(forKey: Prefs.agentAlerts) { NSSound(named: success ? "Glass" : "Basso")?.play() }
        case "notify":
            ActivityCenter.shared.show(IslandAlert(kind: .note(text ?? "")), for: 4)
        case "clear":
            if r["all"] as? Bool == true { withAnimation(Theme.spring) { tasks.removeAll() } } else { remove(name) }
        default: break
        }
    }

    private func remove(_ name: String) {
        withAnimation(Theme.spring) { tasks.removeAll { $0.name == name } }
    }

    private func startSweeping() {
        guard sweep == nil else { return }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            let stale = self.tasks.filter { now.timeIntervalSince($0.updated) > Self.staleAfter }.map(\.name)
            stale.forEach(self.remove)
            if self.tasks.isEmpty { self.sweep?.invalidate(); self.sweep = nil }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        sweep = t
    }

    /// The note typed with Deny, from the decision message Perch sends.
    static func note(fromDenial message: String?) -> String? {
        let prefix = "The user denied this from Perch and said: "
        guard let message, message.hasPrefix(prefix) else { return nil }
        return String(message.dropFirst(prefix.count))
    }
}

/// Closed island while a script reports progress: its title on the left, detail and progress on the right.
struct TaskWingLeading: View {
    let task: ScriptTasks.Task
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: task.symbol).font(.system(size: 11, weight: .bold))
                .foregroundStyle(AgentSession.Kind.script.color)
                .frame(width: 18, height: 18)
                .background(Circle().fill(AgentSession.Kind.script.color.opacity(0.18)))
            Text(task.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                .contentTransition(.opacity)
        }
        .animation(.easeOut(duration: 0.25), value: task.title)
    }
}

struct TaskWingTrailing: View {
    let task: ScriptTasks.Task
    var body: some View {
        HStack(spacing: 6) {
            if let detail = task.detail {
                Text(detail).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            if let p = task.progress {
                StepRing(progress: p, color: AgentSession.Kind.script.color, label: "\(Int((p * 100).rounded()))%")
            } else {
                WorkingSpinner()
            }
        }
    }
}
