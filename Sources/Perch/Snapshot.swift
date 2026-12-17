import AppKit
import SwiftUI

/// Developer aid: `Perch --snapshot <folder>` renders each screen to PNG and exits.
enum Snapshot {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        LayerAnimations.stillFrames = true
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Prefs.register()

        let model = NotchModel.shared
        let geo = NotchGeometry.current()
        model.notchSize = geo.size
        model.hasPhysicalNotch = geo.hasPhysicalNotch

        // Give icons a moment to load from disk / network.
        for app in AppStore.shared.apps { _ = IconLoader.shared.image(for: app) }
        for p in Preset.all { _ = IconLoader.shared.webIcon(host: p.host) }
        RunLoop.main.run(until: Date().addingTimeInterval(4))

        let activity = ActivityCenter.shared
        let hour = ClaudeUsage.floorToHour(Date())
        ClaudeUsage.shared.setPreview(.init(sessionStart: hour.addingTimeInterval(-7200), sessionResets: hour.addingTimeInterval(3 * 3600),
                                            sessionTokens: 1_240_000, sessionReplies: 212, weekTokens: 18_400_000, weekReplies: 2930))
        let sampleSong = NowPlaying(source: .music, title: "Midnight City Lights", artist: "The Night Owls",
                                    album: "Neon", isPlaying: true, duration: 214, position: 82,
                                    positionDate: Date(), artwork: nil)
        let pages: [(String, NotchModel.Page, NotchModel.Mode, () -> Void)] = [
            ("0-collapsed", .home, .collapsed, {}), ("1-home", .home, .open, {}),
            ("2-add", .add, .open, {}), ("3-settings", .settings, .open, {}),
            ("4-compact-music", .home, .collapsed, { activity.nowPlaying = sampleSong }),
            ("5-music", .music, .open, {}),
            ("6-compact-timer", .home, .collapsed, { activity.startTimer(seconds: 1500) }),
            ("7-timer", .timer, .open, {}),
            ("8-timer-idle", .timer, .open, { activity.stopTimer(); activity.nowPlaying = nil }),
            ("9-compact-charging", .home, .collapsed, { activity.show(IslandAlert(kind: .charging(46)), for: 60) }),
            ("10-home", .home, .open, {
                activity.dismissAlert()
                if let first = AppStore.shared.apps.last { WebPool.shared.setPreviewBadges([first.id: 3]) }
            }),
            ("11-agents", .agents, .open, {
                let now = Date()
                AgentMonitor.shared.setPreview([
                    AgentSession(pid: 1, kind: .claude, cwd: "/Users/me/perch-app", state: .waiting, cpu: 0,
                                 startedAt: now.addingTimeInterval(-2400), stateSince: now),
                    AgentSession(pid: 2, kind: .codex, cwd: "/Users/me/api-server", state: .working, cpu: 40,
                                 startedAt: now.addingTimeInterval(-600), stateSince: now),
                    AgentSession(pid: 3, kind: .claude, cwd: "/Users/me/landing-page", state: .idle, cpu: 0,
                                 startedAt: now.addingTimeInterval(-7300), stateSince: now),
                ], hooks: false)
            }),
            ("12-compact-agent-waiting", .home, .collapsed, {}),
            ("13-compact-agent-working", .home, .collapsed, {
                let now = Date()
                AgentMonitor.shared.setPreview([
                    AgentSession(pid: 2, kind: .claude, cwd: "/Users/me/api", state: .working, cpu: 40, startedAt: now, stateSince: now),
                    AgentSession(pid: 4, kind: .codex, cwd: "/Users/me/web", state: .working, cpu: 30, startedAt: now, stateSince: now),
                ], hooks: true)
            }),
            ("14-shelf", .shelf, .open, {
                AgentMonitor.shared.setPreview([], hooks: false)
                let res = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                Shelf.shared.setPreview([res.appendingPathComponent("Resources/AppIcon.icns"),
                                         res.appendingPathComponent("Package.swift"),
                                         res.appendingPathComponent("Scripts/build.sh"),
                                         res.appendingPathComponent("build/preview-player.png")])
            }),
            ("15-calendar-connect", .calendar, .open, {}),
            ("16-calendar", .calendar, .open, {
                let now = Date()
                CalendarWatcher.shared.overrideMeetings = [
                    Meeting(id: "1", title: "Design review", start: now.addingTimeInterval(240), end: now.addingTimeInterval(2040),
                            color: .orange, joinURL: URL(string: "https://meet.google.com/abc-defg-hij"), location: nil),
                    Meeting(id: "2", title: "1:1 with Sam", start: now.addingTimeInterval(5400), end: now.addingTimeInterval(7200),
                            color: .blue, joinURL: URL(string: "https://zoom.us/j/123"), location: nil),
                    Meeting(id: "3", title: "Gym", start: now.addingTimeInterval(14000), end: now.addingTimeInterval(17600),
                            color: .green, joinURL: nil, location: nil),
                ]
            }),
            ("17-compact-meeting", .home, .collapsed, {}),
            ("18-compact-message", .home, .collapsed, {
                CalendarWatcher.shared.overrideMeetings = nil
                if let first = AppStore.shared.apps.last { activity.show(IslandAlert(kind: .newMessage(first.id, 3)), for: 60) }
            }),
            ("19-compact-claude-live", .home, .collapsed, {
                activity.dismissAlert()
                AgentMonitor.shared.setPreview(Self.liveSessions(), hooks: true)
            }),
            ("20-agents-live", .agents, .open, {}),
            ("21-compact-claude-waiting", .home, .collapsed, {
                var s = Self.liveSessions()
                s[0].state = .waiting
                AgentMonitor.shared.setPreview(s, hooks: true)
            }),
            ("22-clipboard", .clipboard, .open, {
                AgentMonitor.shared.setPreview([], hooks: true)
                let now = Date()
                ClipboardHistory.shared.setPreview([
                    .init(content: .text("https://github.com/sindresorhus/awesome"), date: now.addingTimeInterval(-40),
                          sourceApp: "Safari", sourceIcon: nil),
                    .init(content: .text("let shelf = Shelf.shared\nshelf.add(urls)"), date: now.addingTimeInterval(-300),
                          sourceApp: "Xcode", sourceIcon: nil, pinned: true),
                    .init(content: .text("Meeting moved to 4:30, same link"), date: now.addingTimeInterval(-900),
                          sourceApp: "Slack", sourceIcon: nil),
                    .init(content: .files([URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/Package.swift")]),
                          date: now.addingTimeInterval(-3600), sourceApp: "Finder", sourceIcon: nil),
                    .init(content: .text("brew install --cask perch"), date: now.addingTimeInterval(-7200),
                          sourceApp: "Terminal", sourceIcon: nil),
                ])
            }),
            ("23-compact-volume", .home, .collapsed, { activity.show(IslandAlert(kind: .volume(0.62, false)), for: 60) }),
            ("24-compact-brightness", .home, .collapsed, { activity.show(IslandAlert(kind: .brightness(0.8)), for: 60) }),
            ("31-compact-task", .home, .collapsed, {
                activity.dismissAlert()
                AgentMonitor.shared.setPreview([], hooks: true)
                ScriptTasks.shared.setPreview([.init(name: "deploy", title: "Deploying to staging", detail: "Uploading",
                                                     progress: 0.62, symbol: "shippingbox.fill", updated: Date())])
            }),
            ("32-compact-task-done", .home, .collapsed, {
                ScriptTasks.shared.setPreview([])
                activity.show(IslandAlert(kind: .taskDone("Deployed to staging", true)), for: 60)
            }),
            ("25-approve", .requests, .open, {
                activity.dismissAlert()
                AgentRequests.shared.setPreview([Self.request(.permission(tool: "run a command",
                    command: "rm -rf node_modules && npm ci", detail: "Reinstall dependencies from the lockfile",
                    canAlwaysAllow: true)), Self.request(.finished(message: ""))])
            }),
            ("26-compact-approve", .home, .collapsed, {}),
            ("27-question", .requests, .open, {
                AgentRequests.shared.setPreview([Self.request(.questions([.init(
                    question: "Which database should the app use?", header: "Database",
                    options: [.init(label: "Postgres", detail: "Best for many users, needs a server"),
                              .init(label: "SQLite", detail: "A single file, simplest to ship"),
                              .init(label: "Keep the JSON files", detail: "No change")],
                    multiSelect: false)]))])
            }),
            ("28-finished", .requests, .open, {
                AgentRequests.shared.setPreview([Self.request(.finished(message:
                    "Done. I fixed the redirect loop in Login.swift: the session cookie was set after the redirect, so the guard sent you back to /login. All 42 tests pass."))])
            }),
            ("29-compact-reply", .home, .collapsed, {}),
        ]
        for (name, page, mode, setup) in pages {
            setup()
            model.page = page
            model.mode = mode
            let size = model.shapeSize
            let frame = NSRect(x: 0, y: 0, width: size.width + 80, height: size.height + 40)
            let root = ZStack(alignment: .top) {
                // Stand-in for a desktop wallpaper; PERCH_SNAPSHOT_CLEAR=1 renders a transparent background (website).
                ProcessInfo.processInfo.environment["PERCH_SNAPSHOT_CLEAR"] == nil ? Color(white: 0.82) : Color.clear
                NotchRootView()
            }
            .environmentObject(model)
            .environmentObject(AppStore.shared)
            .environmentObject(IconLoader.shared)
            .environmentObject(WebPool.shared)
            .environmentObject(ActivityCenter.shared)
            .environmentObject(AgentMonitor.shared)
            .environmentObject(CalendarWatcher.shared)
            .environmentObject(Shelf.shared)
            .environmentObject(ClipboardHistory.shared)
            .environmentObject(AgentRequests.shared)
            .transaction { $0.animation = nil }

            let host = NSHostingView(rootView: root)
            host.frame = frame
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        // The setup window.
        let setup = NSHostingView(rootView: SetupView()
            .environmentObject(AgentMonitor.shared).environmentObject(CalendarWatcher.shared)
            .environment(\.colorScheme, .dark))
        setup.frame = NSRect(x: 0, y: 0, width: 560, height: SetupView.height)
        let setupWindow = NSWindow(contentRect: setup.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setupWindow.appearance = NSAppearance(named: .darkAqua)
        setupWindow.contentView = setup
        setup.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        if let rep = setup.bitmapImageRepForCachingDisplay(in: setup.bounds) {
            setup.cacheDisplay(in: setup.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("30-setup.png"))
        }
        print("notch:", geo.size, "physical:", geo.hasPhysicalNotch)
        exit(0)
    }

    static func liveSessions() -> [AgentSession] {
        let now = Date()
        var a = AgentSession(pid: 11, kind: .claude, cwd: "/Users/me/perch", state: .working, cpu: 30,
                             startedAt: now.addingTimeInterval(-1800), stateSince: now)
        var live = ClaudeStatus()
        live.title = "Add clipboard history"
        live.activity = "Editing ClipboardHistory.swift"
        live.steps = [.init(content: "Study logs", status: "completed"), .init(content: "Show live status", status: "completed"),
                      .init(content: "Build clipboard history", status: "in_progress"), .init(content: "Volume HUD", status: "pending"),
                      .init(content: "Test and relaunch", status: "pending")]
        live.turnEnded = false
        live.lastEvent = now
        a.live = live
        var b = AgentSession(pid: 12, kind: .claude, cwd: "/Users/me/api-server", state: .idle, cpu: 0,
                             startedAt: now.addingTimeInterval(-5000), stateSince: now)
        var liveB = ClaudeStatus()
        liveB.title = "Fix login redirect bug"
        liveB.activity = "Finished"
        liveB.turnEnded = true
        b.live = liveB
        let c = AgentSession(pid: 13, kind: .codex, cwd: "/Users/me/landing", state: .working, cpu: 20,
                             startedAt: now.addingTimeInterval(-600), stateSince: now)
        return [a, c, b]
    }

    static func request(_ kind: AgentRequests.Kind) -> AgentRequests.Request {
        AgentRequests.Request(id: UUID(), kind: kind, agent: .claude, title: "Fix login redirect bug", project: "web-app",
                              created: Date().addingTimeInterval(-18), deadline: Date().addingTimeInterval(42))
    }
}
