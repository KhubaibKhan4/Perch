import AppKit
import SwiftUI

/// Developer aid: `Perch --promo <folder>` renders the 35-second promo video, square (1080×1080)
/// and vertical (1080×1920), from Perch's real views. Needs ffmpeg (brew install ffmpeg).
/// `--stills 2,9,30` writes PNG frames at those seconds instead, for checking.
@MainActor
enum Promo {
    struct Island {
        var image: NSImage?
        var shape: CGSize      // the black shape, in points
        var open: Bool
        var canvas: CGSize     // the image, in points (shape centered at the top)
    }

    enum Format: String, CaseIterable {
        case square, vertical, landscape
        var size: CGSize {
            switch self {
            case .square: CGSize(width: 540, height: 540)
            case .vertical: CGSize(width: 540, height: 960)
            case .landscape: CGSize(width: 960, height: 540)   // 16:9, for YouTube
            }
        }
        /// Where the Mac screen shows.
        var screen: CGRect {
            switch self {
            case .square: CGRect(x: 16, y: 16, width: 508, height: 336)
            case .vertical: CGRect(x: 16, y: 210, width: 508, height: 470)
            case .landscape: CGRect(x: 110, y: 20, width: 740, height: 360)
            }
        }
        var captionCenter: CGFloat {
            switch self {
            case .square: 438
            case .vertical: 775
            case .landscape: 445
            }
        }
    }

    static let fps = 30.0
    static let duration = 33.5

    // MARK: Entry

    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--promo"), i + 1 < args.count else { return }
        LayerAnimations.stillFrames = true
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Prefs.register()

        let model = NotchModel.shared
        model.notchSize = CGSize(width: 185, height: 32) // 14" MacBook Pro notch, whatever Mac renders it
        model.hasPhysicalNotch = true
        // A neutral set of pinned apps, not whatever this Mac has pinned.
        AppStore.shared.setPreview(["Claude", "ChatGPT", "Gemini", "WhatsApp", "Notion"].compactMap { name in
            Preset.all.first { $0.name == name }.map { PinnedApp(name: $0.name, kind: .web, location: $0.url) }
        })
        for app in AppStore.shared.apps { _ = IconLoader.shared.image(for: app) }
        RunLoop.main.run(until: Date().addingTimeInterval(4))

        let scene = Scene(islands: captureIslands())

        if args.contains("--thumbnails") {
            writeThumbnails(scene, to: dir)
            exit(0)
        }

        if let s = args.firstIndex(of: "--stills"), s + 1 < args.count {
            let times = args[s + 1].split(separator: ",").compactMap { Double($0) }
            for format in Format.allCases {
                for t in times {
                    guard let image = render(scene, format: format, t: t) else { continue }
                    let rep = NSBitmapImageRep(cgImage: image)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: dir.appendingPathComponent("\(format.rawValue)-\(String(format: "%05.2f", t)).png"))
                }
            }
            for (name, island) in scene.islands {
                if let tiff = island.image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("island-\(name).png"))
                }
            }
            exit(0)
        }

        // --voice <audio>: mix a voiceover in, starting at 0 s.
        let voice = args.firstIndex(of: "--voice").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        if let voice, !FileManager.default.fileExists(atPath: voice.path) { print("No such file: \(voice.path)"); exit(1) }
        for format in Format.allCases {
            let url = dir.appendingPathComponent("Perch-\(format.rawValue).mp4")
            let start = Date()
            guard encode(scene, format: format, to: url, voice: voice) else { exit(1) }
            print("Wrote \(url.path) in \(Int(Date().timeIntervalSince(start))) s")
        }
        exit(0)
    }

    // MARK: Real Perch states

    static func session(done: Int, activity: String) -> AgentSession {
        let now = Date()
        var s = AgentSession(pid: 11, kind: .claude, cwd: "/Users/me/web-app", state: .working, cpu: 30,
                             startedAt: now.addingTimeInterval(-1500), stateSince: now)
        var live = ClaudeStatus()
        live.title = "Fix login redirect bug"
        live.activity = activity
        let names = ["Find the cause", "Patch Login.swift", "Reinstall dependencies", "Run the tests", "Open a pull request"]
        live.steps = names.enumerated().map { i, n in
            .init(content: n, status: i < done ? "completed" : (i == done ? "in_progress" : "pending"))
        }
        live.turnEnded = false
        live.lastEvent = now
        s.live = live
        return s
    }

    static func captureIslands() -> [String: Island] {
        let model = NotchModel.shared
        let activity = ActivityCenter.shared, agents = AgentMonitor.shared, requests = AgentRequests.shared
        var out: [String: Island] = [:]
        func grab(_ name: String, _ page: NotchModel.Page, _ mode: NotchModel.Mode, _ setup: () -> Void) {
            setup()
            model.page = page
            model.mode = mode
            out[name] = capture()
        }
        let reset = {
            requests.setPreview([])
            activity.dismissAlert()
            CalendarWatcher.shared.overrideMeetings = nil
        }
        grab("live1", .home, .collapsed) { reset(); agents.setPreview([session(done: 1, activity: "Editing Login.swift")], hooks: true) }
        grab("approve", .requests, .open) {
            var s = session(done: 2, activity: "Waiting for you")
            s.state = .waiting
            agents.setPreview([s], hooks: true)
            requests.setPreview([Snapshot.request(.permission(tool: "run a command", command: "rm -rf node_modules && npm ci",
                                                              detail: "Reinstall dependencies from the lockfile", canAlwaysAllow: true))])
        }
        grab("live2", .home, .collapsed) { reset(); agents.setPreview([session(done: 2, activity: "Running npm ci")], hooks: true) }
        grab("live3", .home, .collapsed) { agents.setPreview([session(done: 3, activity: "Running the tests")], hooks: true) }
        grab("question", .requests, .open) {
            requests.setPreview([Snapshot.request(.questions([.init(
                question: "Which database should the app use?", header: "Database",
                options: [.init(label: "Postgres", detail: "Best for many users, needs a server"),
                          .init(label: "SQLite", detail: "A single file, simplest to ship"),
                          .init(label: "Keep the JSON files", detail: "No change")],
                multiSelect: false)]))])
        }
        grab("finished", .requests, .open) {
            requests.setPreview([Snapshot.request(.finished(message:
                "Done. I fixed the redirect loop in Login.swift: the session cookie was set after the redirect, so the guard sent you back to /login. All 42 tests pass."))])
        }
        grab("clipboard", .clipboard, .open) {
            reset()
            agents.setPreview([], hooks: true)
            let now = Date()
            ClipboardHistory.shared.setPreview([
                .init(content: .text("https://github.com/KhubaibKhan4/Perch"), date: now.addingTimeInterval(-40), sourceApp: "Safari", sourceIcon: nil),
                .init(content: .text("let session = try await auth.refresh()"), date: now.addingTimeInterval(-300),
                      sourceApp: "Xcode", sourceIcon: nil, pinned: true),
                .init(content: .text("Design review moved to 4:30, same link"), date: now.addingTimeInterval(-900), sourceApp: "Slack", sourceIcon: nil),
                .init(content: .text("npm ci && npm test"), date: now.addingTimeInterval(-2400), sourceApp: "Terminal", sourceIcon: nil),
                .init(content: .text("Ship the login fix before Friday"), date: now.addingTimeInterval(-7200), sourceApp: "Notes", sourceIcon: nil),
            ])
        }
        grab("home", .home, .open) {}
        grab("meeting", .home, .collapsed) {
            let now = Date()
            CalendarWatcher.shared.overrideMeetings = [
                Meeting(id: "1", title: "Design review", start: now.addingTimeInterval(240), end: now.addingTimeInterval(2040),
                        color: .orange, joinURL: URL(string: "https://meet.google.com/abc-defg-hij"), location: nil)]
        }
        grab("volume", .home, .collapsed) {
            CalendarWatcher.shared.overrideMeetings = nil
            activity.show(IslandAlert(kind: .volume(0.62, false)), for: 60)
        }
        reset()
        let notch = model.notchSize
        out["plain"] = Island(image: nil, shape: CGSize(width: notch.width, height: notch.height), open: false, canvas: notch)
        out["none"] = Island(image: nil, shape: CGSize(width: notch.width * 0.5, height: 0), open: false, canvas: .zero)
        return out
    }

    /// Draws the island as Perch shows it, on a transparent background.
    static func capture() -> Island? {
        let model = NotchModel.shared
        let size = model.shapeSize
        let open = model.isExpanded
        let frame = NSRect(x: 0, y: 0, width: size.width + 80, height: size.height + 40)
        let root = ZStack(alignment: .top) {
            Color.clear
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
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: frame.size)
        image.addRepresentation(rep)
        return Island(image: image, shape: CGSize(width: size.width + (open ? 32 : 14), height: size.height),
                      open: open, canvas: frame.size)
    }

    /// Finds the Allow button (its purple-to-pink gradient) in the approve card, in image points.
    nonisolated static func allowButton(in island: Island) -> CGRect? {
        guard let tiff = island.image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        let scale = CGFloat(rep.pixelsWide) / island.canvas.width
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.9 else { continue }
                let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                if b > g + 0.2, r > g + 0.15, b > 0.55 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                      width: CGFloat(maxX - minX) / scale, height: CGFloat(maxY - minY) / scale)
    }

    // MARK: Rendering

    @MainActor
    static func render(_ scene: Scene, format: Format, t: Double) -> CGImage? {
        let renderer = ImageRenderer(content: PromoFrame(scene: scene, format: format, t: t))
        renderer.scale = 2
        return renderer.cgImage
    }

    static func encode(_ scene: Scene, format: Format, to url: URL, voice: URL? = nil) -> Bool {
        guard let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: FileManager.default.isExecutableFile) else {
            print("ffmpeg not found: brew install ffmpeg")
            return false
        }
        let w = Int(format.size.width * 2), h = Int(format.size.height * 2)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        var a = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(w)x\(h)",
                 "-r", "\(Int(fps))", "-i", "-"]
        if let voice {
            // Social platforms play at about -14 LUFS; pad with silence to the end of the video.
            a += ["-i", voice.path, "-map", "0:v", "-map", "1:a",
                  "-af", "loudnorm=I=-14:TP=-1.5:LRA=11,apad", "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-shortest"]
        }
        a += ["-c:v", "libx264", "-preset", "slow", "-crf", "17", "-pix_fmt", "yuv420p", "-profile:v", "high",
              "-movflags", "+faststart", url.path]
        p.arguments = a
        let pipe = Pipe()
        p.standardInput = pipe
        do { try p.run() } catch { print("ffmpeg: \(error)"); return false }

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let frames = Int(duration * fps)
        for f in 0..<frames {
            autoreleasepool {
                guard let image = render(scene, format: format, t: Double(f) / fps),
                      let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: info) else { return }
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let data = ctx.data {
                    pipe.fileHandleForWriting.write(Data(bytes: data, count: w * h * 4))
                }
            }
            if f % 150 == 0 { print("  \(format.rawValue): \(f)/\(frames)") }
        }
        try? pipe.fileHandleForWriting.close()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

// MARK: - Timeline

extension Promo {
    struct Caption { let start, end: Double; let title: String; var sub: String? = nil; var accent = false }

    struct Scene {
        let islands: [String: Island]
        let allow: CGRect?   // in approve-image points

        init(islands: [String: Island]) {
            self.islands = islands
            allow = islands["approve"].flatMap(Promo.allowButton)
        }

        /// The island goes to `state` at `t`.
        let beats: [(t: Double, state: String)] = [
            // Timed to the voiceover (Perch Promo/voiceover.mp3): each change lands on its line.
            (0, "plain"), (5.2, "live1"), (9.55, "approve"), (13.75, "live2"), (17.4, "live3"),
            (20.0, "question"), (21.35, "finished"), (22.95, "clipboard"), (24.45, "home"),
            (25.3, "meeting"), (25.95, "volume"), (26.35, "none"), (26.75, "plain"), (27.75, "live3"),
        ]
        static let morph = 0.55

        let captions: [Caption] = [
            .init(start: 0.05, end: 2.85, title: "Claude Code keeps stopping to ask for permission"),
            .init(start: 2.95, end: 5.05, title: "…so you keep switching windows."),
            .init(start: 5.2, end: 9.45, title: "Meet Perch", sub: "Your Mac's notch, now a Dynamic Island", accent: true),
            .init(start: 9.55, end: 14.75, title: "Approve Claude from the notch", sub: "See exactly what it wants to run."),
            .init(start: 14.85, end: 19.9, title: "No window switching.\nClaude keeps going.", sub: "Its progress, always in view."),
            .init(start: 20.0, end: 21.3, title: "Answer its questions"),
            .init(start: 21.35, end: 22.85, title: "Reply when it's done"),
            .init(start: 22.95, end: 24.4, title: "Clipboard history", sub: "⌃⌥V from anywhere"),
            .init(start: 24.45, end: 26.3, title: "Your apps, meetings and more"),
            .init(start: 26.7, end: 29.0, title: "No notch? Perch adds one.", sub: "Any Mac with macOS 14 or later"),
        ]

        // Cursor: comes in, clicks Allow, leaves.
        static let cursorIn = 11.2, cursorAt = 12.9, click = 13.35, cursorOut = 13.95
        static let outro = 29.15

        func island(_ name: String) -> Island { islands[name] ?? islands["plain"]! }

        /// (from, to, progress 0…1)
        func islandState(at t: Double) -> (Island?, Island, Double) {
            var idx = 0
            for (i, b) in beats.enumerated() where b.t <= t { idx = i }
            let b = beats[idx]
            let from = idx > 0 ? island(beats[idx - 1].state) : nil
            return (from, island(b.state), from == nil ? 1 : (t - b.t) / Self.morph)
        }

        func fit(_ i: Island, in r: CGRect) -> Double {
            if i.image == nil { return 1.0 }
            return min(1.0, 0.94 * r.width / i.shape.width, 0.8 * r.height / max(i.shape.height, 1))
        }

        /// Camera zoom: wide on the desktop first, then follows the island.
        func zoom(at t: Double, in r: CGRect) -> Double {
            let wide = max(0.36, r.height / 982 + 0.01, r.width / 1512 + 0.01)  // wallpaper always fills the frame
            if t < 5.0 { return wide }
            let (from, to, p) = islandState(at: t)
            let target = fit(to, in: r)
            var k: Double
            if t < 6.1 { k = lerp(wide, target, ease((t - 5.0) / 1.1)) }
            else if let from {
                let start = (from.image == nil && to.image == nil) ? target : fit(from, in: r)
                k = lerp(start, target, ease(p / 1.1))
            } else { k = target }
            // Never let a growing island spill past the edges.
            let size = morphSize(at: t)
            if size.width > 1, size.height > 1, to.image != nil || from?.image != nil {
                k = min(k, 0.94 * r.width / size.width, 0.8 * r.height / size.height)
            }
            return k
        }

        /// The black shape's size right now, mid-morph included.
        func morphSize(at t: Double) -> CGSize {
            let (from, to, p) = islandState(at: t)
            let s = spring(p), a = from ?? to
            return CGSize(width: lerp(a.shape.width, to.shape.width, s), height: max(0, lerp(a.shape.height, to.shape.height, s)))
        }

        /// Where the Allow button is, in screen points (notch at x = 0, y = 0).
        var allowInScreen: CGRect? {
            guard let a = allow, let card = islands["approve"] else { return nil }
            return a.offsetBy(dx: -card.canvas.width / 2, dy: 0)
        }
    }
}

// MARK: - Easing

private func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
private func ease(_ x: Double) -> Double { let x = clamp(x); return x * x * (3 - 2 * x) }
private func easeOut(_ x: Double) -> Double { 1 - pow(1 - clamp(x), 3) }
private func spring(_ x: Double) -> Double { let x = clamp(x); return x >= 1 ? 1 : 1 - exp(-6 * x) * cos(7.5 * x) }
private func lerp(_ a: Double, _ b: Double, _ p: Double) -> Double { a + (b - a) * p }
/// 0→1 over [a, a+fade], 1, then 1→0 over [b-fade, b].
private func window(_ t: Double, _ a: Double, _ b: Double, fade: Double = 0.3) -> Double {
    min(clamp((t - a) / fade), clamp((b - t) / fade))
}

// MARK: - Frame

private struct PromoFrame: View {
    let scene: Promo.Scene
    let format: Promo.Format
    let t: Double

    var body: some View {
        let size = format.size
        ZStack(alignment: .topLeading) {
            background
            screen.frame(width: format.screen.width, height: format.screen.height)
                .offset(x: format.screen.minX, y: format.screen.minY)
            captions.frame(width: size.width).position(x: size.width / 2, y: format.captionCenter)
            brand
            outro.opacity(clamp((t - Promo.Scene.outro) / 0.5))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    var background: some View {
        ZStack {
            Color(red: 0.035, green: 0.035, blue: 0.06)
            RadialGradient(colors: [Color(red: 0.42, green: 0.27, blue: 0.85).opacity(0.35), .clear],
                           center: UnitPoint(x: 0.5, y: format == .square ? 0.85 : 0.82), startRadius: 0, endRadius: 360)
        }
        .frame(width: format.size.width, height: format.size.height)
    }

    // MARK: Screen

    /// Screen space: a 14" MacBook Pro display, 1512 × 982 points, notch at the top center.
    static let screenSize = CGSize(width: 1512, height: 982)

    var screen: some View {
        let r = format.screen
        let k = scene.zoom(at: t, in: r)
        return ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                wallpaper
                windows
                menuBar
                island
                cursor
            }
            .frame(width: Self.screenSize.width, height: Self.screenSize.height, alignment: .top)
            .scaleEffect(k, anchor: .top)
        }
        .frame(width: r.width, height: r.height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }

    var wallpaper: some View {
        let second = clamp((t - 26.35) / 0.4)
        return ZStack {
            ZStack {
                LinearGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.36), Color(red: 0.36, green: 0.18, blue: 0.52),
                                        Color(red: 0.93, green: 0.52, blue: 0.40)], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(red: 0.98, green: 0.62, blue: 0.45).opacity(0.7), .clear],
                               center: UnitPoint(x: 0.75, y: 0.95), startRadius: 0, endRadius: 700)
                RadialGradient(colors: [Color(red: 0.35, green: 0.45, blue: 0.95).opacity(0.55), .clear],
                               center: UnitPoint(x: 0.15, y: 0.25), startRadius: 0, endRadius: 650)
            }
            ZStack {
                LinearGradient(colors: [Color(red: 0.04, green: 0.20, blue: 0.26), Color(red: 0.08, green: 0.45, blue: 0.45),
                                        Color(red: 0.55, green: 0.80, blue: 0.62)], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(red: 0.30, green: 0.75, blue: 0.95).opacity(0.5), .clear],
                               center: UnitPoint(x: 0.8, y: 0.2), startRadius: 0, endRadius: 650)
            }
            .opacity(second)
        }
        .frame(width: Self.screenSize.width, height: Self.screenSize.height)
    }

    var menuBar: some View {
        HStack(spacing: 18) {
            Image(systemName: "apple.logo").font(.system(size: 15, weight: .semibold))
            Text("Terminal").font(.system(size: 14, weight: .bold))
            ForEach(["Shell", "Edit", "View"], id: \.self) { Text($0).font(.system(size: 14, weight: .medium)) }
            Spacer()
            ForEach(["magnifyingglass", "wifi", "battery.75percent"], id: \.self) {
                Image(systemName: $0).font(.system(size: 14, weight: .medium))
            }
            Text("Mon 9:41").font(.system(size: 14, weight: .medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .frame(width: Self.screenSize.width, height: 32)
        .background(Color.black.opacity(0.28))
    }

    // MARK: Windows (opening scene)

    var windows: some View {
        let browser = 1 - clamp((t - 4.9) / 0.6)
        let browserFront = (t >= 3.25 && t < 3.85) || (t >= 4.35 && t < 5.3)
        return ZStack(alignment: .topLeading) {
            browserWindow.offset(x: 470, y: 150).zIndex(browserFront ? 2 : 1).opacity(browser)
            // After the opening it steps back into a smaller window, so it stays whole when the camera zooms in.
            terminalWindow
                .scaleEffect(lerp(1, 0.52, ease((t - 5.0) / 1.0)), anchor: .top)
                .offset(x: 306, y: lerp(96, 118, ease((t - 5.0) / 1.0)))
                .opacity(lerp(1, 0.92, ease((t - 5.0) / 1.0)))
                .zIndex(browserFront ? 1 : 2)
        }
        .frame(width: Self.screenSize.width, height: Self.screenSize.height, alignment: .topLeading)
    }

    func titleBar(_ title: String, dark: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 13, height: 13)
            Circle().fill(Color(red: 1, green: 0.74, blue: 0.18)).frame(width: 13, height: 13)
            Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 13, height: 13)
            Spacer()
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(dark ? .white.opacity(0.6) : .black.opacity(0.55))
            Spacer()
            Color.clear.frame(width: 55, height: 1)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(dark ? Color(white: 0.17) : Color(white: 0.93))
    }

    var terminalWindow: some View {
        let orange = Color(red: 0.85, green: 0.47, blue: 0.34)
        let mono = Font.system(size: 19, weight: .regular, design: .monospaced)
        let blink = Int(t * 2) % 2 == 0
        return VStack(alignment: .leading, spacing: 0) {
            titleBar("web-app — claude", dark: true)
            VStack(alignment: .leading, spacing: 9) {
                Text("> fix the login redirect bug").foregroundStyle(.white.opacity(0.55))
                Text("⏺ ").foregroundColor(orange) + Text("Found it: the session cookie is set after the redirect.")
                Text("⏺ ").foregroundColor(orange) + Text("Update(Login.swift) ").bold() + Text("✓").foregroundColor(.green)
                if t >= 13.75 { terminalAfterAllow(orange) } else { terminalPrompt(orange, blink: blink) }
            }
            .font(mono)
            .foregroundStyle(.white.opacity(0.92))
            .padding(22)
            .frame(width: 900, height: 470, alignment: .topLeading)
            .background(Color(white: 0.08))
        }
        .frame(width: 900)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
    }

    @ViewBuilder func terminalAfterAllow(_ orange: Color) -> some View {
        Text("⏺ ").foregroundColor(orange) + Text("Bash(rm -rf node_modules && npm ci) ").bold() + Text("✓").foregroundColor(.green)
        Text("  added 812 packages in 9s").foregroundStyle(.white.opacity(0.5))
        if t >= 17.4 {
            Text("⏺ ").foregroundColor(orange) + Text("Bash(npm test)").bold()
            Text(t >= 19.0 ? "  ✓ 42 passed" : "  Running 42 tests…").foregroundStyle(t >= 19.0 ? Color.green : .white.opacity(0.5))
        }
    }

    @ViewBuilder func terminalPrompt(_ orange: Color, blink: Bool) -> some View {
                Text("⏺ ").foregroundColor(orange) + Text("Bash(rm -rf node_modules && npm ci)").bold()
                VStack(alignment: .leading, spacing: 7) {
                    Text("Do you want to proceed?").bold()
                    Text(blink ? "❯ 1. Yes" : "  1. Yes").foregroundColor(orange)
                    Text("  2. Yes, and don't ask again")
                    Text("  3. No, and tell Claude what to do")
                }
                .padding(16)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(orange.opacity(0.8), lineWidth: 1.5))
                .padding(.top, 6)
    }

    var browserWindow: some View {
        VStack(spacing: 0) {
            titleBar("localhost:3000/login", dark: false)
            VStack(alignment: .leading, spacing: 18) {
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.85)).frame(width: 260, height: 26)
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.9)).frame(width: 520, height: 16)
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.9)).frame(width: 460, height: 16)
                HStack(spacing: 18) {
                    RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.92)).frame(width: 330, height: 200)
                    RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.92)).frame(width: 330, height: 200)
                }
                .padding(.top, 10)
            }
            .padding(30)
            .frame(width: 860, height: 430, alignment: .topLeading)
            .background(Color.white)
        }
        .frame(width: 860)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 14)
    }

    // MARK: Island

    var island: some View {
        let (from, to, p) = scene.islandState(at: t)
        let s = spring(p)
        let a = from ?? to
        let w = lerp(a.shape.width, to.shape.width, s)
        let h = max(0, lerp(a.shape.height, to.shape.height, s))
        let openness = lerp(a.open ? 1 : 0, to.open ? 1 : 0, ease(p))
        let shape = NotchShape(topRadius: lerp(7, 16, openness), bottomRadius: min(lerp(11, 30, openness), h / 2))
        return ZStack(alignment: .top) {
            shape.fill(Color.black)
                .frame(width: w, height: h)
                .shadow(color: .black.opacity(0.55 * openness), radius: 24, y: 12)
            ZStack(alignment: .top) {
                if let from, let img = from.image, p < 0.4 {
                    Image(nsImage: img).frame(width: from.canvas.width, height: from.canvas.height)
                        .opacity(1 - clamp(p / 0.35))
                }
                if let img = to.image {
                    Image(nsImage: img).frame(width: to.canvas.width, height: to.canvas.height)
                        .scaleEffect(lerp(0.97, 1, easeOut((p - 0.3) / 0.6)), anchor: .top)
                        .opacity(from == nil ? 1 : clamp((p - 0.3) / 0.45))
                }
                allowPress
            }
            .frame(width: w, height: h, alignment: .top)
            .mask(shape.frame(width: w, height: h))
        }
        .frame(width: Self.screenSize.width, alignment: .top)
    }

    /// The Allow button lights up when the cursor clicks it.
    @ViewBuilder var allowPress: some View {
        let c = Promo.Scene.click
        if let r = scene.allow, let card = scene.islands["approve"], t >= c, t < scene.beats[3].t {
            let flash = 1 - clamp((t - c) / 0.4)
            RoundedRectangle(cornerRadius: r.height / 2)
                .fill(Color.white.opacity(0.45 * flash))
                .frame(width: r.width, height: r.height)
                .offset(x: r.midX - card.canvas.width / 2, y: r.minY)
                .frame(width: card.canvas.width, alignment: .top)
        }
    }

    // MARK: Cursor

    @ViewBuilder var cursor: some View {
        if let target = scene.allowInScreen, t >= Promo.Scene.cursorIn, t < Promo.Scene.cursorOut + 0.7 {
            let S = Promo.Scene.self
            let end = CGPoint(x: target.midX + 12, y: target.midY + 6)
            let start = CGPoint(x: end.x + 300, y: end.y + 240)
            let away = CGPoint(x: end.x + 140, y: end.y + 260)
            let pos: CGPoint = t < S.cursorOut
                ? CGPoint(x: lerp(start.x, end.x, ease((t - S.cursorIn) / (S.cursorAt - S.cursorIn))),
                          y: lerp(start.y, end.y, ease((t - S.cursorIn) / (S.cursorAt - S.cursorIn))))
                : CGPoint(x: lerp(end.x, away.x, ease((t - S.cursorOut) / 0.7)), y: lerp(end.y, away.y, ease((t - S.cursorOut) / 0.7)))
            let opacity = min(clamp((t - S.cursorIn) / 0.25), 1 - clamp((t - S.cursorOut) / 0.6))
            let pressed = t >= S.click && t < S.click + 0.14
            let ripple = clamp((t - S.click) / 0.5)
            ZStack(alignment: .topLeading) {
                if t >= S.click && ripple < 1 {
                    Circle().strokeBorder(Color.white.opacity(0.9 * (1 - ripple)), lineWidth: 3)
                        .frame(width: 20 + 70 * ripple, height: 20 + 70 * ripple)
                        .offset(x: -(10 + 35 * ripple), y: -(10 + 35 * ripple))
                }
                CursorArrow()
                    .fill(Color.black)
                    .overlay(CursorArrow().stroke(Color.white, lineWidth: 2.2))
                    .frame(width: 26, height: 38)
                    .scaleEffect(pressed ? 0.85 : 1, anchor: .topLeading)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
            }
            .offset(x: Self.screenSize.width / 2 + pos.x, y: pos.y)
            .opacity(opacity)
            .frame(width: Self.screenSize.width, height: Self.screenSize.height, alignment: .topLeading)
        }
    }

    // MARK: Text

    var captions: some View {
        ZStack {
            ForEach(Array(scene.captions.enumerated()), id: \.offset) { _, c in
                if t >= c.start - 0.05, t <= c.end + 0.05 {
                    let inP = easeOut((t - c.start) / 0.35)
                    let out = clamp((c.end - t) / 0.25)
                    VStack(spacing: 10) {
                        title(c)
                        if let sub = c.sub {
                            Text(sub).font(.system(size: format == .square ? 17 : 19, weight: .medium))
                                .foregroundStyle(.white.opacity(0.68))
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                    .offset(y: 14 * (1 - inP))
                    .opacity(min(inP, out))
                }
            }
        }
    }

    @ViewBuilder func title(_ c: Promo.Caption) -> some View {
        let font = Font.system(size: format == .square ? 30 : 34, weight: .bold)
        if c.accent {
            Text(c.title).font(.system(size: format == .square ? 44 : 50, weight: .heavy))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.62, green: 0.50, blue: 1.0), Color(red: 0.95, green: 0.52, blue: 0.72)],
                                                startPoint: .leading, endPoint: .trailing))
        } else {
            // Wide frames have room for one line.
            Text(format == .landscape ? c.title.replacingOccurrences(of: "\n", with: " ") : c.title).font(font).foregroundStyle(.white)
        }
    }

    static let icon: NSImage? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        ?? NSImage(contentsOfFile: FileManager.default.currentDirectoryPath + "/Resources/AppIcon.icns")

    /// Small brand line, after the opening.
    var brand: some View {
        let o = clamp((t - 5.2) / 0.5) * (1 - clamp((t - Promo.Scene.outro) / 0.4))
        return Group {
            if format == .vertical {
                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        if let icon = Self.icon { Image(nsImage: icon).resizable().frame(width: 46, height: 46) }
                        Text("Perch").font(.system(size: 34, weight: .heavy)).foregroundStyle(.white)
                    }
                    Text("for macOS").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                }
                .position(x: format.size.width / 2, y: 110)
            } else {
                HStack(spacing: 8) {
                    if let icon = Self.icon { Image(nsImage: icon).resizable().frame(width: 20, height: 20) }
                    Text("Perch for macOS").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                }
                .position(x: format.size.width / 2, y: format.size.height - 25)
            }
        }
        .opacity(o)
    }

    var outro: some View {
        let o = Promo.Scene.outro
        let iconP = spring((t - o - 0.15) / 0.7)
        let line = { (d: Double) in clamp((t - o - d) / 0.4) }
        return ZStack {
            Color(red: 0.035, green: 0.035, blue: 0.06)
            RadialGradient(colors: [Color(red: 0.50, green: 0.32, blue: 0.95).opacity(0.45), .clear],
                           center: .center, startRadius: 0, endRadius: 330)
            VStack(spacing: 14) {
                if let icon = Self.icon {
                    Image(nsImage: icon).resizable().frame(width: 132, height: 132)
                        .scaleEffect(0.7 + 0.3 * iconP).opacity(clamp(iconP * 2))
                        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                }
                Text("Perch").font(.system(size: 52, weight: .heavy)).foregroundStyle(.white).opacity(line(0.35))
                Text("A Dynamic Island for your Mac,\nbuilt for Claude Code").font(.system(size: 19, weight: .medium))
                    .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.72)).opacity(line(0.55))
                Text("Free download  ·  macOS 14+")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(Capsule().fill(LinearGradient(colors: [Color(red: 0.55, green: 0.45, blue: 0.98), Color(red: 0.92, green: 0.50, blue: 0.72)],
                                                              startPoint: .leading, endPoint: .trailing)))
                    .padding(.top, 8).opacity(line(0.8)).scaleEffect(0.9 + 0.1 * spring((t - o - 0.8) / 0.6))
                Text("github.com/KhubaibKhan4/Perch").font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75)).opacity(line(2.0))
            }
        }
        .frame(width: format.size.width, height: format.size.height)
    }
}

// MARK: - YouTube thumbnails (1280 × 720), three variants for A/B testing

extension Promo {
    static func writeThumbnails(_ scene: Scene, to dir: URL) {
        func save<V: View>(_ view: V, scale: CGFloat, _ name: String) {
            let r = ImageRenderer(content: view)
            r.scale = scale
            guard let cg = r.cgImage else { print("Couldn't render \(name)"); return }
            try? NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.9])?
                .write(to: dir.appendingPathComponent(name))
            print("Wrote \(name) (\(cg.width)×\(cg.height))")
        }
        // A: the video's own frame at the Allow card.
        save(PromoFrame(scene: scene, format: .landscape, t: 10.6), scale: 1280 / 960, "thumbnail-A-product.jpg")
        // B: the problem and the payoff, in big type.
        save(ThumbAllow(scene: scene), scale: 2, "thumbnail-B-allow.jpg")
        // C: curiosity, the notch itself.
        save(ThumbNotch(scene: scene), scale: 2, "thumbnail-C-notch.jpg")
    }
}

private enum Thumb {
    static let gradient = LinearGradient(colors: [Color(red: 0.66, green: 0.55, blue: 1.0), Color(red: 1.0, green: 0.55, blue: 0.75)],
                                         startPoint: .leading, endPoint: .trailing)
    static let yellow = Color(red: 1.0, green: 0.85, blue: 0.2)

    static var background: some View {
        ZStack {
            Color(red: 0.035, green: 0.035, blue: 0.06)
            RadialGradient(colors: [Color(red: 0.45, green: 0.28, blue: 0.9).opacity(0.5), .clear],
                           center: UnitPoint(x: 0.5, y: 0.75), startRadius: 0, endRadius: 380)
        }
        .frame(width: 640, height: 360)
    }

    static var wallpaper: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.36), Color(red: 0.36, green: 0.18, blue: 0.52),
                                    Color(red: 0.93, green: 0.52, blue: 0.40)], startPoint: .top, endPoint: .bottom)
            Color.black.opacity(0.3).frame(height: 22)
        }
    }

    static var badge: some View {
        HStack(spacing: 7) {
            if let icon = PromoFrame.icon { Image(nsImage: icon).resizable().frame(width: 26, height: 26) }
            Text("Perch").font(.system(size: 19, weight: .heavy)).foregroundStyle(.white)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

/// "Claude asks. You click Allow." over the real permission card.
private struct ThumbAllow: View {
    let scene: Promo.Scene

    var body: some View {
        ZStack(alignment: .top) {
            Thumb.background
            VStack(spacing: -6) {
                Text("Claude asks.").foregroundStyle(.white)
                Text("You click Allow.").foregroundStyle(Thumb.gradient)
            }
            .font(.system(size: 52, weight: .heavy))
            .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
            .padding(.top, 16)
            screen.offset(y: 150)
            Thumb.badge.frame(width: 640, height: 360, alignment: .bottomLeading).offset(x: 14, y: -12)  // bottom-right is where YouTube shows the length
        }
        .frame(width: 640, height: 360)
        .clipped()
    }

    @ViewBuilder var screen: some View {
        if let card = scene.islands["approve"], let image = card.image {
            let k = 560 / card.shape.width
            ZStack(alignment: .top) {
                Thumb.wallpaper
                ZStack(alignment: .top) {
                    Image(nsImage: image).frame(width: card.canvas.width, height: card.canvas.height)
                    if let r = scene.allow {
                        // A ring around Allow, and the pointer on it.
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: (r.height + 16) / 2)
                                .strokeBorder(Thumb.yellow, lineWidth: 5)
                                .frame(width: r.width + 16, height: r.height + 16)
                                .offset(x: r.minX - 8, y: r.minY - 8)
                            CursorArrow().fill(Color.black)
                                .overlay(CursorArrow().stroke(Color.white, lineWidth: 3))
                                .frame(width: 40, height: 58)
                                .offset(x: r.midX + 6, y: r.midY)
                        }
                        .frame(width: card.canvas.width, height: card.canvas.height, alignment: .topLeading)
                    }
                }
                .scaleEffect(k, anchor: .top)
                .frame(width: 600, alignment: .top)
            }
            .frame(width: 600, height: 240, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 1))
        }
    }
}

/// "I turned my notch into a Dynamic Island", with the live island up top.
private struct ThumbNotch: View {
    let scene: Promo.Scene

    var body: some View {
        ZStack(alignment: .top) {
            Thumb.background
            screen.offset(y: 14)
            arrow
            VStack(spacing: -4) {
                Text("I turned my notch into").font(.system(size: 34, weight: .heavy)).foregroundStyle(.white)
                Text("a Dynamic Island").font(.system(size: 58, weight: .heavy)).foregroundStyle(Thumb.gradient)
            }
            .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
            .offset(y: 196)
            Thumb.badge.frame(width: 640, height: 360, alignment: .bottomLeading).offset(x: 14, y: -12)  // bottom-right is where YouTube shows the length
        }
        .frame(width: 640, height: 360)
        .clipped()
    }

    @ViewBuilder var screen: some View {
        if let island = scene.islands["live3"], let image = island.image {
            let k = 590 / island.shape.width
            ZStack(alignment: .top) {
                Thumb.wallpaper
                RadialGradient(colors: [Color.white.opacity(0.25), .clear], center: .top, startRadius: 0, endRadius: 260)
                Image(nsImage: image).frame(width: island.canvas.width, height: island.canvas.height)
                    .scaleEffect(k, anchor: .top)
                    .frame(width: 610, alignment: .top)
            }
            .frame(width: 610, height: 120, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 1))
        }
    }

    /// Hand-drawn-style arrow from the headline up to the island.
    var arrow: some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 470, y: 198))
                p.addQuadCurve(to: CGPoint(x: 430, y: 74), control: CGPoint(x: 500, y: 120))
            }
            .stroke(Thumb.yellow, style: StrokeStyle(lineWidth: 6, lineCap: .round))
            Path { p in
                p.move(to: CGPoint(x: 412, y: 92))
                p.addLine(to: CGPoint(x: 430, y: 72))
                p.addLine(to: CGPoint(x: 449, y: 90))
            }
            .stroke(Thumb.yellow, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 640, height: 360)
        .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
    }
}

/// The classic macOS pointer.
private struct CursorArrow: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width / 26, h = r.height / 38
        var p = Path()
        let pts: [(CGFloat, CGFloat)] = [(1, 1), (1, 30), (8, 23.5), (12.5, 34), (17, 32), (12.6, 22), (22, 22)]
        p.move(to: CGPoint(x: r.minX + pts[0].0 * w, y: r.minY + pts[0].1 * h))
        for (x, y) in pts.dropFirst() { p.addLine(to: CGPoint(x: r.minX + x * w, y: r.minY + y * h)) }
        p.closeSubpath()
        return p
    }
}
