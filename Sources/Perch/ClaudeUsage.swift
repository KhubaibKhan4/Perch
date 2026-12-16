import Foundation
import SwiftUI

/// How much Claude Code you've used, read from its own session logs (~/.claude/projects).
///
/// Claude's plans limit usage per 5-hour session and per week, but the limits themselves aren't
/// published as token counts, so Perch shows what it can measure honestly: tokens used in the current
/// session and when it resets, and the last 7 days. Nothing leaves your Mac.
final class ClaudeUsage: ObservableObject {
    static let shared = ClaudeUsage()

    struct Entry: Equatable {
        let at: Date
        /// Input + output + cache writes. Cache reads are left out: they're cheap and would dwarf the rest.
        let tokens: Int
    }

    struct Summary: Equatable {
        var sessionStart: Date?
        var sessionResets: Date?
        var sessionTokens = 0
        var sessionReplies = 0
        var weekTokens = 0
        var weekReplies = 0
    }

    @Published private(set) var summary: Summary?

    static let window: TimeInterval = 5 * 3600
    static let week: TimeInterval = 7 * 86400

    private let queue = DispatchQueue(label: "perch.usage", qos: .utility)
    private var offsets: [String: UInt64] = [:]
    private var partial: [String: Data] = [:]
    private var entries: [String: Entry] = [:]  // by message id + request id (logs repeat a reply per content block)
    private var refreshing = false

    static var root: URL {
        if let override = ProcessInfo.processInfo.environment["PERCH_CLAUDE_PROJECTS"] { return URL(fileURLWithPath: override) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    }

    /// Reads whatever was added to the logs since last time, then updates `summary`.
    /// For renders only: fixed numbers, and no reading of real logs.
    func setPreview(_ s: Summary) { summary = s; preview = true }
    private var preview = false

    func refresh(completion: (() -> Void)? = nil) {
        guard !refreshing, !preview else { completion?(); return }
        refreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            let now = Date()
            self.readNewLines(since: now.addingTimeInterval(-Self.week))
            self.entries = self.entries.filter { now.timeIntervalSince($0.value.at) < Self.week }
            let summary = Self.summarize(Array(self.entries.values), now: now)
            DispatchQueue.main.async {
                self.refreshing = false
                if self.summary != summary { self.summary = summary }
                completion?()
            }
        }
    }

    private func readNewLines(since cutoff: Date) {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: Self.root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                         options: [.skipsHiddenFiles]) else { return }
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, modified > cutoff else { continue }
            let path = url.path
            let size = UInt64(values.fileSize ?? 0)
            var offset = offsets[path] ?? 0
            if size < offset { offset = 0; partial[path] = nil } // rewritten
            guard size > offset, let fh = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? fh.close() }
            try? fh.seek(toOffset: offset)
            guard let chunk = try? fh.readToEnd(), !chunk.isEmpty else { continue }
            offsets[path] = offset + UInt64(chunk.count)
            var data = (partial[path] ?? Data()) + chunk
            if let last = data.lastIndex(of: 0x0A) {
                partial[path] = data[(last + 1)...].isEmpty ? nil : Data(data[(last + 1)...])
                data = data[..<last]
            } else {
                partial[path] = data
                continue
            }
            for line in data.split(separator: 0x0A) {
                if let (key, entry) = Self.parse(Data(line)) { entries[key] = entry }
            }
        }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// One log line → a reply's usage, or nil if it isn't an assistant reply with usage.
    static func parse(_ line: Data) -> (String, Entry)? {
        // Cheap check before parsing JSON: most lines are tool output or user messages.
        guard line.range(of: Data("\"usage\"".utf8)) != nil,
              let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              o["type"] as? String == "assistant",
              let message = o["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let stamp = o["timestamp"] as? String,
              let at = iso.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp) else { return nil }
        func n(_ k: String) -> Int { (usage[k] as? NSNumber)?.intValue ?? 0 }
        let tokens = n("input_tokens") + n("output_tokens") + n("cache_creation_input_tokens")
        let key = "\(message["id"] as? String ?? UUID().uuidString):\(o["requestId"] as? String ?? "")"
        return (key, Entry(at: at, tokens: tokens))
    }

    /// Sessions run 5 hours from the first message (rounded down to the hour, as Claude's limits count them);
    /// the next message after that starts a new one.
    static func summarize(_ entries: [Entry], now: Date) -> Summary {
        var s = Summary()
        let sorted = entries.filter { now.timeIntervalSince($0.at) < week && $0.at <= now.addingTimeInterval(60) }
            .sorted { $0.at < $1.at }
        var blockStart: Date?
        var blockTokens = 0, blockReplies = 0
        for e in sorted {
            s.weekTokens += e.tokens
            s.weekReplies += 1
            if let start = blockStart, e.at < start.addingTimeInterval(window) {
                blockTokens += e.tokens; blockReplies += 1
            } else {
                blockStart = floorToHour(e.at)
                blockTokens = e.tokens; blockReplies = 1
            }
        }
        if let start = blockStart, now < start.addingTimeInterval(window) {
            s.sessionStart = start
            s.sessionResets = start.addingTimeInterval(window)
            s.sessionTokens = blockTokens
            s.sessionReplies = blockReplies
        }
        return s
    }

    static func floorToHour(_ d: Date) -> Date {
        Calendar.current.dateInterval(of: .hour, for: d)?.start ?? d
    }

    static func format(_ tokens: Int) -> String {
        switch tokens {
        case ..<1000: return "\(tokens)"
        case ..<1_000_000: return String(format: "%.0fK", Double(tokens) / 1000)
        case ..<10_000_000: return String(format: "%.1fM", Double(tokens) / 1_000_000)
        default: return String(format: "%.0fM", Double(tokens) / 1_000_000)
        }
    }
}

/// One line in the Agents tab: this session's usage and reset time, and the week's.
struct ClaudeUsageRow: View {
    @ObservedObject private var usage = ClaudeUsage.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.50percent")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AgentSession.Kind.claude.color)
            Text("Claude usage").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
            if let s = usage.summary {
                if let resets = s.sessionResets {
                    pill("This session", "\(ClaudeUsage.format(s.sessionTokens)) tokens · resets \(resets.formatted(date: .omitted, time: .shortened))")
                } else {
                    pill("This session", "none active")
                }
                pill("7 days", "\(ClaudeUsage.format(s.weekTokens)) tokens · \(s.weekReplies) replies")
            } else {
                Text("Reading logs…").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 0)
        }
        .help("From Claude Code's logs on this Mac. Tokens = input + output + cache writes (cache reads aren't counted). "
              + "Claude's plan limits aren't published as token counts, so there's no percentage.")
        .onAppear { usage.refresh() }
        .onReceive(Timer.publish(every: 60, tolerance: 10, on: .main, in: .common).autoconnect()) { _ in usage.refresh() }
    }

    private func pill(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.tertiary)
            Text(value).font(.system(size: 11, weight: .semibold)).monospacedDigit()
        }
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(Theme.surface))
    }
}
