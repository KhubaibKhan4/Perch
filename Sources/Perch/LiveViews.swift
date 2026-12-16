import SwiftUI

// MARK: - Compact island (beside the closed notch)

/// Left and right halves of the closed island while a live activity runs.
struct CompactActivityView: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var activity: ActivityCenter
    @EnvironmentObject var agents: AgentMonitor
    @EnvironmentObject var calendar: CalendarWatcher
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var icons: IconLoader
    @AppStorage(Prefs.agentDetails) private var agentDetails = true
    @EnvironmentObject var requests: AgentRequests
    @ObservedObject private var tasks = ScriptTasks.shared
    let kind: ActivityCenter.Compact

    var body: some View {
        let wing = model.wingWidth
        Button {
            if case .timerDone = activity.alert?.kind { activity.dismissAlert() }
            NotchController.shared.open(page: activity.preferredPage, activate: false, sticky: true)
        } label: {
            HStack(spacing: 0) {
                leading
                    .frame(width: wing - 12, alignment: .leading)
                    .padding(.leading, 12)
                Color.clear.frame(width: model.notchSize.width)
                trailing
                    .frame(width: wing - 12, alignment: .trailing)
                    .padding(.trailing, 12)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var leading: some View {
        switch kind {
        case .music:
            if let np = activity.nowPlaying { ArtworkView(image: np.artwork, size: 22, radius: 6) }
        case .timer:
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                TimerRing(progress: activity.timerProgress(at: ctx.date), lineWidth: 2.5)
                    .frame(width: 18, height: 18)
            }
        case .request:
            if let r = requests.current { RequestWingLeading(request: r) }
        case .alert:
            alertLeading
        case .meeting:
            if let m = calendar.soon {
                HStack(spacing: 6) {
                    Circle().fill(m.color).frame(width: 8, height: 8)
                    Text(m.shortStatus())
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(m.isOngoing ? .green : .white)
                }
            }
        case .agentWaiting:
            if let s = agents.waiting.first {
                AgentWingTitle(session: s, detailed: agentDetails)
            }
        case .task:
            if let t = tasks.current { TaskWingLeading(task: t) }
        case .agentWorking:
            if agentDetails, let s = agents.working.first {
                AgentWingTitle(session: s, detailed: true)
            } else {
                HStack(spacing: -6) {
                    ForEach(agents.working.prefix(3)) { AgentGlyph(kind: $0.kind, size: 20, active: true) }
                }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch kind {
        case .music:
            Waveform(isPlaying: activity.nowPlaying?.isPlaying ?? false, color: Color(red: 0.98, green: 0.45, blue: 0.6))
                .frame(width: 22, height: 14)
        case .timer:
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(Self.clock(activity.timerRemaining(at: ctx.date)))
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.orange)
                    .contentTransition(.numericText(countsDown: true))
            }
        case .request:
            if let r = requests.current { RequestWingTrailing(request: r) }
        case .alert:
            alertTrailing
        case .meeting:
            if let m = calendar.soon {
                if m.joinURL != nil {
                    JoinButton(compact: true) { calendar.join(m) }
                } else {
                    Text(m.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1).foregroundStyle(Theme.secondary)
                }
            }
        case .agentWaiting:
            HStack(spacing: 5) {
                if agentDetails, let a = agents.waiting.first?.activity {
                    Text(a).font(.system(size: 11, weight: .medium)).foregroundStyle(.orange.opacity(0.85))
                        .lineLimit(1).truncationMode(.tail)
                } else {
                    Text("Needs you").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
                }
                Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(.orange)
                    .symbolEffect(.pulse)
            }
        case .task:
            if let t = tasks.current { TaskWingTrailing(task: t) }
        case .agentWorking:
            if agentDetails, let s = agents.working.first {
                AgentWingProgress(session: s, others: agents.working.count - 1)
            } else {
                HStack(spacing: 5) {
                    WorkingSpinner()
                    if agents.working.count > 1 {
                        Text("\(agents.working.count)").font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                }
            }
        }
    }

    @ViewBuilder private var alertLeading: some View {
        switch activity.alert?.kind {
        case .charging:
            Label("Charging", systemImage: "bolt.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.green)
                .labelStyle(.titleAndIcon)
        case .onBattery:
            Text("On Battery").font(.system(size: 12.5, weight: .semibold))
        case .volume(let v, let muted):
            LevelIcon(symbol: SystemHUD.volumeSymbol(v, muted: muted))
        case .brightness(let v):
            LevelIcon(symbol: SystemHUD.brightnessSymbol(v))
        case .agentDone(let agent, _):
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("\(agent) is done").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
        case .agentNeedsYou(let agent, _):
            HStack(spacing: 5) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange).symbolEffect(.pulse)
                Text("\(agent) needs you").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
        case .newMessage(let id, _):
            if let app = store.app(id) {
                AppIconView(name: app.name, image: icons.image(for: app), size: 20, tint: app.presetTint,
                            isMacIcon: app.macAppURL != nil)
            }
        case .taskDone(let title, let success):
            HStack(spacing: 5) {
                Image(systemName: success ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(success ? .green : .red)
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
            }
        case .note(let text):
            HStack(spacing: 5) {
                Image(systemName: "terminal.fill").foregroundStyle(AgentSession.Kind.script.color)
                Text(text).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
            }
        case .timerDone:
            Image(systemName: "bell.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
                .symbolEffect(.pulse)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private var alertTrailing: some View {
        switch activity.alert?.kind {
        case .charging(let pct), .onBattery(let pct):
            HStack(spacing: 4) {
                Text("\(pct)%").font(.system(size: 12.5, weight: .semibold, design: .rounded))
                Image(systemName: BatteryInfo(percent: pct, charging: false, onAC: false).symbol)
                    .font(.system(size: 15))
            }
            .foregroundStyle(isCharging ? .green : (pct < 20 ? .red : .white))
        case .timerDone:
            Text("Time's up").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.orange)
        case .volume(let v, let muted):
            LevelBar(value: muted ? 0 : v)
        case .brightness(let v):
            LevelBar(value: v, tint: Color(red: 1, green: 0.85, blue: 0.35))
        case .agentDone(_, let project), .agentNeedsYou(_, let project):
            Text(project).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
        case .newMessage(_, let count):
            Text("\(count) new").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.red)
        case .taskDone(_, let success):
            Text(success ? "Done" : "Failed").font(.system(size: 12, weight: .semibold)).foregroundStyle(success ? .green : .red)
        case .note:
            EmptyView()
        case nil:
            EmptyView()
        }
    }

    private var isCharging: Bool { if case .charging = activity.alert?.kind { return true } else { return false } }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Small building blocks

struct ArtworkView: View {
    let image: NSImage?
    var size: CGFloat
    var radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.98, green: 0.36, blue: 0.5), Color(red: 0.55, green: 0.3, blue: 0.95)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
    }
}

/// Animated equalizer bars, like the iPhone's Now Playing indicator.
/// While music plays they run in Core Animation (no SwiftUI redraw per frame); paused, or in renders, they're still.
struct Waveform: View {
    let isPlaying: Bool
    var color: Color = .white

    var body: some View {
        if isPlaying && !LayerAnimations.stillFrames {
            LayerWaveform(color: color)
        } else {
            StillWaveform(isPlaying: isPlaying, color: color)
        }
    }
}

private struct StillWaveform: View {
    let isPlaying: Bool
    var color: Color = .white
    private let bars = 4

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !isPlaying)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                HStack(alignment: .center, spacing: geo.size.width * 0.12) {
                    ForEach(0..<bars, id: \.self) { i in
                        let phase = Double(i) * 1.7
                        let level = isPlaying ? 0.3 + 0.7 * abs(sin(t * (3.1 + Double(i) * 0.9) + phase)) : 0.18
                        Capsule()
                            .fill(color)
                            .frame(height: max(2, geo.size.height * level))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}

struct TimerRing: View {
    let progress: Double
    var lineWidth: CGFloat = 4

    var body: some View {
        ZStack {
            Circle().stroke(Color.orange.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, 1 - progress))
                .stroke(Color.orange, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: progress)
        }
    }
}

/// Tabs at the top-left of the open island: Apps, Music (when something plays), Timer.
struct IslandTabs: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var activity: ActivityCenter
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(NotchModel.Page.swipePages(activity), id: \.symbol) { page in
                let selected = model.page == page
                Button { NotchController.shared.show(page: page) } label: {
                    Image(systemName: page.symbol)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(selected ? 1 : 0.55))
                        .frame(width: 28, height: 24)
                        .overlay(alignment: .topTrailing) {
                            if page == .agents, !AgentMonitor.shared.waiting.isEmpty {
                                Circle().fill(.orange).frame(width: 6, height: 6).offset(x: -3, y: 3)
                            } else if page == .shelf, !Shelf.shared.items.isEmpty {
                                Circle().fill(Color.white.opacity(0.8)).frame(width: 5, height: 5).offset(x: -4, y: 4)
                            }
                        }
                        .background {
                            if selected {
                                Capsule().fill(Color.white.opacity(0.16)).matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(page.title)
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.surface))
        .animation(Theme.spring, value: model.page)
    }
}

extension NotchModel.Page {
    var symbol: String {
        switch self {
        case .home: "square.grid.2x2.fill"
        case .music: "music.note"
        case .timer: "timer"
        case .add: "plus"
        case .settings: "gearshape.fill"
        case .app: "globe"
        case .agents: "sparkles"
        case .shelf: "tray.full.fill"
        case .clipboard: "doc.on.clipboard"
        case .requests: "hand.raised.fill"
        case .calendar: "calendar"
        }
    }

    var title: String {
        switch self {
        case .home: "Apps"
        case .music: "Now Playing"
        case .timer: "Timer"
        case .add: "Add an App"
        case .settings: "Settings"
        case .app: "App"
        case .agents: "AI Agents"
        case .shelf: "File Shelf"
        case .clipboard: "Clipboard"
        case .requests: "Claude needs you"
        case .calendar: "Calendar"
        }
    }

    /// The pages you can swipe between.
    static func swipePages(_ activity: ActivityCenter) -> [NotchModel.Page] {
        var pages: [NotchModel.Page] = [.home]
        if activity.nowPlaying != nil { pages.append(.music) }
        if !AgentMonitor.shared.sessions.isEmpty || AgentMonitor.shared.hooksInstalled { pages.append(.agents) }
        pages += [.shelf, .clipboard, .calendar, .timer]
        return pages
    }
}

// MARK: - Expanded: Now Playing

struct MusicPageView: View {
    @EnvironmentObject var activity: ActivityCenter

    var body: some View {
        VStack(spacing: 0) {
            TopStrip {
                IslandTabs()
            } trailing: {
                if let np = activity.nowPlaying {
                    Button { activity.openPlayerApp() } label: {
                        Text("Open \(np.source.appName)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let np = activity.nowPlaying {
                HStack(spacing: 16) {
                    ArtworkView(image: np.artwork, size: 78, radius: 16)
                        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
                        .scaleEffect(np.isPlaying ? 1 : 0.92)
                        .animation(.spring(response: 0.4, dampingFraction: 0.65), value: np.isPlaying)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(np.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Text(np.artist).font(.system(size: 12.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Waveform(isPlaying: np.isPlaying, color: Color(red: 0.98, green: 0.45, blue: 0.6))
                                .frame(width: 24, height: 16)
                                .padding(.top, 4)
                        }
                        ProgressScrubber(np: np)
                        HStack(spacing: 26) {
                            Spacer()
                            ControlButton(symbol: "backward.fill", size: 17) { activity.previousTrack() }
                            ControlButton(symbol: np.isPlaying ? "pause.fill" : "play.fill", size: 24) {
                                activity.togglePlayPause()
                            }
                            ControlButton(symbol: "forward.fill", size: 17) { activity.nextTrack() }
                            Spacer()
                        }
                    }
                }
                .padding(.horizontal, 30)
                .padding(.top, 4)
            } else {
                EmptyActivity(symbol: "music.note", text: "Play something in Music or Spotify")
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ProgressScrubber: View {
    @EnvironmentObject var activity: ActivityCenter
    let np: NowPlaying
    @State private var dragValue: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let elapsed = dragValue ?? np.elapsed(at: ctx.date)
            let fraction = np.duration > 0 ? elapsed / np.duration : 0
            VStack(spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(Color.white).frame(width: max(0, geo.size.width * fraction))
                    }
                    .frame(height: hovering || dragValue != nil ? 7 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in dragValue = min(max(0, v.location.x / geo.size.width), 1) * np.duration }
                        .onEnded { _ in
                            if let d = dragValue { activity.seek(to: d) }
                            dragValue = nil
                        })
                }
                .frame(height: 12)
                .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }

                HStack {
                    Text(CompactActivityView.clock(elapsed))
                    Spacer()
                    Text("-" + CompactActivityView.clock(max(0, np.duration - elapsed)))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.secondary)
            }
        }
    }
}

private struct ControlButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false
    @State private var pressed = false

    var body: some View {
        Button(action: {
            withAnimation(.spring(response: 0.2, dampingFraction: 0.5)) { pressed = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { pressed = false }
            }
            action()
        }) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 18, height: size + 18)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.12 : 0)))
                .scaleEffect(pressed ? 0.82 : 1)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}

private struct EmptyActivity: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Theme.secondary)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }
}

// MARK: - Expanded: Timer

struct TimerPageView: View {
    @EnvironmentObject var activity: ActivityCenter
    @State private var customMinutes = ""

    private let presets: [(String, TimeInterval)] = [("1m", 60), ("5m", 300), ("10m", 600), ("15m", 900), ("25m", 1500), ("45m", 2700)]

    var body: some View {
        VStack(spacing: 0) {
            TopStrip {
                IslandTabs()
            } trailing: {
                EmptyView()
            }

            if activity.timerActive {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    HStack(spacing: 18) {
                        ZStack {
                            TimerRing(progress: activity.timerProgress(at: ctx.date), lineWidth: 6)
                            Image(systemName: activity.timerRunning ? "timer" : "pause.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.orange)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .frame(width: 64, height: 64)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(CompactActivityView.clock(activity.timerRemaining(at: ctx.date)))
                                .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.orange)
                                .contentTransition(.numericText(countsDown: true))
                            Text(activity.timerRunning ? "Timer" : "Paused")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        HStack(spacing: 10) {
                            RoundAction(symbol: "plus", label: "1 min", tint: .white) { activity.addToTimer(60) }
                            RoundAction(symbol: activity.timerRunning ? "pause.fill" : "play.fill",
                                        label: activity.timerRunning ? "Pause" : "Resume", tint: .orange) {
                                activity.timerRunning ? activity.pauseTimer() : activity.resumeTimer()
                            }
                            RoundAction(symbol: "xmark", label: "Stop", tint: .red) { activity.stopTimer() }
                        }
                    }
                    .padding(.horizontal, 30)
                    .padding(.top, 6)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.0) { preset in
                            Button { activity.startTimer(seconds: preset.1) } label: {
                                Text(preset.0)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .frame(width: 52, height: 34)
                                    .background(Capsule().fill(Color.orange.opacity(0.18)))
                                    .foregroundStyle(.orange)
                            }
                            .buttonStyle(.plain)
                            .hoverLift()
                        }
                        Spacer(minLength: 8)
                        DarkField(placeholder: "Minutes", text: $customMinutes, onSubmit: startCustom)
                            .frame(width: 84)
                        PillButton(title: "Start", prominent: true, action: startCustom)
                    }
                    Text("The countdown appears beside the notch. You'll hear a chime when it's done.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                .padding(.horizontal, 30)
                .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
    }

    private func startCustom() {
        guard let m = Double(customMinutes.replacingOccurrences(of: ",", with: ".")), m > 0, m <= 24 * 60 else { return }
        customMinutes = ""
        activity.startTimer(seconds: m * 60)
    }
}

private struct RoundAction: View {
    let symbol: String
    let label: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(tint.opacity(0.18)))
                Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.secondary)
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}
