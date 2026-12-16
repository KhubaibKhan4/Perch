import AppKit
import SwiftUI
import IOKit.ps

/// What's playing in Apple Music or Spotify.
struct NowPlaying: Equatable {
    enum Source: String {
        case music = "com.apple.Music"
        case spotify = "com.spotify.client"
        var appName: String { self == .music ? "Music" : "Spotify" }
    }

    var source: Source
    var title: String
    var artist: String
    var album: String
    var isPlaying: Bool
    var duration: Double
    /// Position (seconds) at `positionDate`; while playing it advances in real time.
    var position: Double
    var positionDate: Date
    var artwork: NSImage?

    func elapsed(at date: Date) -> Double {
        let p = position + (isPlaying ? date.timeIntervalSince(positionDate) : 0)
        return duration > 0 ? min(max(p, 0), duration) : max(p, 0)
    }

    var sameTrack: (NowPlaying) -> Bool { { $0.title == title && $0.artist == artist && $0.source == source } }
}

/// A short-lived message the island shows, like iPhone's charging or timer alerts.
struct IslandAlert: Equatable {
    enum Kind: Equatable {
        case charging(Int), onBattery(Int), timerDone
        case agentDone(String, String)      // agent, project
        case agentNeedsYou(String, String)  // agent, project
        case newMessage(UUID, Int)          // pinned app, unread count
        case volume(Double, Bool)           // level, muted
        case brightness(Double)
        case taskDone(String, Bool)         // a `perch done/fail` title, success
        case note(String)                   // `perch notify`
    }
    let kind: Kind
    let id = UUID()
}

/// Watches music, timers and power, and decides what the closed island shows.
final class ActivityCenter: ObservableObject {
    static let shared = ActivityCenter()

    enum Compact: Equatable { case request, alert, meeting, timer, agentWaiting, task, music, agentWorking }

    @Published var nowPlaying: NowPlaying?
    @Published private(set) var pausedAt: Date?
    @Published var alert: IslandAlert?

    @Published private(set) var timerEnd: Date?
    @Published private(set) var timerPausedRemaining: TimeInterval?
    @Published private(set) var timerDuration: TimeInterval = 0

    private var alertWork: DispatchWorkItem?
    private var timerWork: DispatchWorkItem?
    private var musicExpiry: DispatchWorkItem?
    private var lastOnAC: Bool?

    // MARK: What the closed island shows

    var compact: Compact? {
        if AgentRequests.shared.current != nil { return .request }
        if alert != nil { return .alert }
        if CalendarWatcher.shared.soon != nil { return .meeting }
        if timerActive { return .timer }
        if !AgentMonitor.shared.waiting.isEmpty { return .agentWaiting }
        if ScriptTasks.shared.current != nil { return .task }
        if showsMusic { return .music }
        if !AgentMonitor.shared.working.isEmpty { return .agentWorking }
        return nil
    }

    /// Show music while playing, and for two minutes after pausing.
    var showsMusic: Bool {
        guard let np = nowPlaying else { return false }
        if np.isPlaying { return true }
        return Date().timeIntervalSince(pausedAt ?? .distantPast) < 120
    }

    /// The expanded page that matches the current activity.
    var preferredPage: NotchModel.Page {
        switch compact {
        case .timer: return .timer
        case .music: return .music
        case .meeting: return .calendar
        case .request: return .requests
        case .agentWaiting, .agentWorking: return .agents
        case .task: return .home
        case .alert:
            switch alert?.kind {
            case .timerDone: return .timer
            case .agentDone, .agentNeedsYou: return .agents
            case .newMessage(let id, _): return .app(id)
            default: return showsMusic ? .music : .home
            }
        case nil: return .home
        }
    }

    // MARK: Start

    func start() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(musicNotification(_:)),
                        name: Notification.Name("com.apple.Music.playerInfo"), object: nil)
        dnc.addObserver(self, selector: #selector(spotifyNotification(_:)),
                        name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil)
        watchPower()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.readCurrentPlayers() }
    }

    // MARK: Music

    @objc private func musicNotification(_ n: Notification) { update(from: n.userInfo ?? [:], source: .music) }
    @objc private func spotifyNotification(_ n: Notification) { update(from: n.userInfo ?? [:], source: .spotify) }

    private func update(from info: [AnyHashable: Any], source: NowPlaying.Source) {
        let state = (info["Player State"] as? String ?? "").lowercased()
        if state == "stopped" {
            if nowPlaying?.source == source { nowPlaying = nil }
            return
        }
        let playing = state == "playing"
        let durationMS = (info["Total Time"] as? Double) ?? (info["Duration"] as? Double) ?? 0
        var position = (info["Playback Position"] as? Double) ?? -1
        if position < 0 { position = Self.scriptNumber("player position", in: source) ?? 0 }

        var next = NowPlaying(source: source,
                              title: info["Name"] as? String ?? nowPlaying?.title ?? "",
                              artist: info["Artist"] as? String ?? "",
                              album: info["Album"] as? String ?? "",
                              isPlaying: playing,
                              duration: durationMS / 1000,
                              position: position, positionDate: Date(), artwork: nil)
        apply(&next)
    }

    private func apply(_ next: inout NowPlaying) {
        let changedTrack = !(nowPlaying.map(next.sameTrack) ?? false)
        if !changedTrack { next.artwork = nowPlaying?.artwork }
        if next.duration <= 0 { next.duration = nowPlaying?.duration ?? 0 }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { nowPlaying = next }
        if next.isPlaying {
            pausedAt = nil
        } else {
            pausedAt = Date()
            musicExpiry?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.objectWillChange.send() }
            musicExpiry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 121, execute: work)
        }
        if changedTrack || next.artwork == nil { loadArtwork(for: next) }
    }

    /// Asks an already-running Music or Spotify what's playing (never launches them).
    func readCurrentPlayers() {
        for source in [NowPlaying.Source.spotify, .music] where Self.isRunning(source) {
            let script = """
            tell application "\(source.appName)"
                if player state is playing or player state is paused then
                    return {name of current track, artist of current track, album of current track, ¬
                            duration of current track, player position, (player state as string)}
                end if
            end tell
            """
            guard let list = Self.run(script), list.numberOfItems >= 6 else { continue }
            let rawDuration = list.atIndex(4)?.doubleValue ?? 0
            var np = NowPlaying(source: source,
                                title: list.atIndex(1)?.stringValue ?? "",
                                artist: list.atIndex(2)?.stringValue ?? "",
                                album: list.atIndex(3)?.stringValue ?? "",
                                isPlaying: list.atIndex(6)?.stringValue == "playing",
                                duration: source == .spotify ? rawDuration / 1000 : rawDuration,
                                position: list.atIndex(5)?.doubleValue ?? 0,
                                positionDate: Date(), artwork: nil)
            apply(&np)
            if np.isPlaying { return }
        }
    }

    private func loadArtwork(for np: NowPlaying) {
        switch np.source {
        case .music:
            if let data = Self.run("tell application \"Music\" to get raw data of artwork 1 of current track")?.data
                ?? Self.run("tell application \"Music\" to get data of artwork 1 of current track")?.data,
               let image = NSImage(data: data) {
                setArtwork(image, for: np)
            }
        case .spotify:
            guard let urlString = Self.run("tell application \"Spotify\" to artwork url of current track")?.stringValue,
                  let url = URL(string: urlString) else { return }
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                guard let data, let image = NSImage(data: data) else { return }
                DispatchQueue.main.async { self?.setArtwork(image, for: np) }
            }.resume()
        }
    }

    private func setArtwork(_ image: NSImage, for np: NowPlaying) {
        guard let current = nowPlaying, np.sameTrack(current) else { return }
        nowPlaying?.artwork = image
    }

    // Controls
    func togglePlayPause() {
        guard var np = nowPlaying, Self.isRunning(np.source) else { return }
        Self.run("tell application \"\(np.source.appName)\" to playpause")
        np.position = np.elapsed(at: Date())
        np.positionDate = Date()
        np.isPlaying.toggle()
        apply(&np)
    }

    func nextTrack() { command("next track") }
    func previousTrack() { command("previous track") }

    func seek(to seconds: Double) {
        guard var np = nowPlaying, Self.isRunning(np.source) else { return }
        Self.run("tell application \"\(np.source.appName)\" to set player position to \(Int(seconds))")
        np.position = seconds
        np.positionDate = Date()
        nowPlaying = np
    }

    func openPlayerApp() {
        guard let np = nowPlaying,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: np.source.rawValue) else { return }
        NativeApps.open(url)
    }

    private func command(_ verb: String) {
        guard let np = nowPlaying, Self.isRunning(np.source) else { return }
        Self.run("tell application \"\(np.source.appName)\" to \(verb)")
    }

    static func isRunning(_ source: NowPlaying.Source) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: source.rawValue).isEmpty
    }

    private static func scriptNumber(_ property: String, in source: NowPlaying.Source) -> Double? {
        guard isRunning(source) else { return nil }
        return run("tell application \"\(source.appName)\" to \(property)")?.doubleValue
    }

    @discardableResult
    static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }

    // MARK: Timer

    var timerActive: Bool { timerEnd != nil || timerPausedRemaining != nil }
    var timerRunning: Bool { timerEnd != nil }

    func timerRemaining(at date: Date) -> TimeInterval {
        if let end = timerEnd { return max(0, end.timeIntervalSince(date)) }
        return timerPausedRemaining ?? 0
    }

    func timerProgress(at date: Date) -> Double {
        guard timerDuration > 0 else { return 0 }
        return 1 - timerRemaining(at: date) / timerDuration
    }

    func startTimer(seconds: TimeInterval) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) {
            timerDuration = seconds
            timerEnd = Date().addingTimeInterval(seconds)
            timerPausedRemaining = nil
        }
        scheduleTimer()
    }

    func pauseTimer() {
        guard let end = timerEnd else { return }
        timerPausedRemaining = max(0, end.timeIntervalSinceNow)
        timerEnd = nil
        timerWork?.cancel()
    }

    func resumeTimer() {
        guard let remaining = timerPausedRemaining else { return }
        timerEnd = Date().addingTimeInterval(remaining)
        timerPausedRemaining = nil
        scheduleTimer()
    }

    func addToTimer(_ seconds: TimeInterval) {
        timerDuration += seconds
        if let end = timerEnd {
            timerEnd = end.addingTimeInterval(seconds)
            scheduleTimer()
        } else if let remaining = timerPausedRemaining {
            timerPausedRemaining = remaining + seconds
        }
    }

    func stopTimer() {
        timerWork?.cancel()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
            timerEnd = nil
            timerPausedRemaining = nil
            timerDuration = 0
        }
    }

    private func scheduleTimer() {
        timerWork?.cancel()
        guard let end = timerEnd else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopTimer()
            NSSound(named: "Glass")?.play()
            self.show(IslandAlert(kind: .timerDone), for: 8)
        }
        timerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, end.timeIntervalSinceNow), execute: work)
    }

    // MARK: Power

    private func watchPower() {
        lastOnAC = BatteryInfo.read()?.onAC
        let context = Unmanaged.passUnretained(self).toOpaque()
        let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let center = Unmanaged<ActivityCenter>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { center.powerChanged() }
        }, context)
        if let source = source?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    private func powerChanged() {
        guard let battery = BatteryInfo.read() else { return }
        defer { lastOnAC = battery.onAC }
        guard let last = lastOnAC, last != battery.onAC else { return }
        show(IslandAlert(kind: battery.onAC ? .charging(battery.percent) : .onBattery(battery.percent)), for: 3.5)
    }

    // MARK: Alerts

    func show(_ alert: IslandAlert, for seconds: TimeInterval) {
        alertWork?.cancel()
        let sameKind: Bool = {
            switch (self.alert?.kind, alert.kind) {
            case (.volume, .volume), (.brightness, .brightness): return true
            default: return false
            }
        }()
        withAnimation(sameKind ? .spring(response: 0.25, dampingFraction: 0.9) : .spring(response: 0.42, dampingFraction: 0.58)) {
            self.alert = alert
        }
        let work = DispatchWorkItem { [weak self] in self?.dismissAlert() }
        alertWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    var isShowingBrightness: Bool {
        if case .brightness = alert?.kind { return true }
        return false
    }

    func dismissAlert() {
        alertWork?.cancel()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.75)) { alert = nil }
    }
}
