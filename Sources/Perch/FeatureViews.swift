import SwiftUI
import UniformTypeIdentifiers

// MARK: - AI agents

struct AgentGlyph: View {
    let kind: AgentSession.Kind
    var size: CGFloat = 20
    var active = false

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: size * 0.6, weight: .bold))
            .foregroundStyle(kind.color)
            .frame(width: size, height: size)
            .background(Circle().fill(kind.color.opacity(0.18)))
            .overlay {
                if active {
                    if LayerAnimations.stillFrames {
                        Circle().strokeBorder(kind.color.opacity(0.9), lineWidth: 1.2)
                            .shadow(color: kind.color.opacity(0.8), radius: 5)
                    } else {
                        BreathingRing(color: kind.color.opacity(0.9))
                    }
                }
            }
    }
}

struct AgentsPageView: View {
    @EnvironmentObject var agents: AgentMonitor
    @State private var hookError: String?

    var body: some View {
        VStack(spacing: 0) {
            TopStrip { IslandTabs() } trailing: {
                Text(summary).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
            }

            VStack(spacing: 6) {
                if agents.sessions.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles").foregroundStyle(Theme.secondary)
                        Text("No coding agents running. Start Claude Code, Codex or another agent in a terminal.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                } else {
                    ForEach(agents.sessions.prefix(4)) { AgentRow(session: $0) }
                }
                hookCard.padding(.top, 4)
                AgentConnectStrip()
                ClaudeUsageRow()
            }
            .padding(.horizontal, 28)
            Spacer(minLength: 0)
        }
    }

    private var summary: String {
        let w = agents.waiting.count, r = agents.working.count
        if w > 0 { return "\(w) waiting for you" }
        if r > 0 { return "\(r) working" }
        return agents.sessions.isEmpty ? "" : "All idle"
    }

    @ViewBuilder private var hookCard: some View {
        let on = agents.hooksInstalled && !agents.hooksOutdated
        HStack(spacing: 10) {
            Image(systemName: on ? "hand.raised.fill" : "hand.raised")
                .foregroundStyle(on ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(on ? "Approve, answer and reply from the notch is on"
                        : agents.hooksOutdated ? "Update Perch's Claude Code hooks"
                                               : "Approve Claude Code requests right from the notch")
                    .font(.system(size: 12, weight: .medium))
                Text(hookError ?? (on
                     ? "Perch's hooks are in ~/.claude/settings.json."
                     : agents.hooksOutdated ? "They point to an older Perch. Updating keeps your own hooks."
                                            : "Allow/Deny, questions and replies. Adds hooks to ~/.claude/settings.json; a backup is saved first."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(hookError == nil ? Theme.secondary : .red)
                    .lineLimit(2)
            }
            Spacer()
            if on {
                PillButton(title: "Remove") { run { try agents.removeHooks() } }
            } else {
                PillButton(title: agents.hooksOutdated ? "Update" : "Turn On", symbol: "bolt.fill", prominent: true) {
                    run { try agents.installHooks() }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 56)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); hookError = nil }
        catch { hookError = "Couldn't update settings.json: \(error.localizedDescription)" }
    }
}

private struct AgentRow: View {
    @EnvironmentObject var agents: AgentMonitor
    let session: AgentSession
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            AgentGlyph(kind: session.kind, size: 30, active: session.state == .working)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if session.live?.title != nil {
                        Text(session.project).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                    }
                }
                Text(session.activity.map { "\($0) · \(session.kind.name)" }
                     ?? "\(session.kind.name) · running \(Self.duration(Date().timeIntervalSince(session.startedAt)))")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
                if let live = session.live, let progress = live.progress {
                    HStack(spacing: 8) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.12))
                                Capsule().fill(session.kind.color).frame(width: max(4, geo.size.width * progress))
                            }
                        }
                        .frame(width: 120, height: 4)
                        Text("\(live.doneCount) of \(live.steps.count)\(live.currentStep.map { " · \($0)" } ?? "")")
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                    .animation(.spring(response: 0.5), value: progress)
                }
            }
            Spacer()
            StatePill(state: session.state)
            CircleButton(symbol: "folder.fill", help: "Show folder in Finder") { agents.reveal(session) }
            CircleButton(symbol: "arrow.up.forward.app.fill", help: "Jump to its terminal") { agents.jump(to: session) }
        }
        .padding(.horizontal, 10)
        .frame(height: session.live?.progress != nil ? 62 : 50)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Theme.surface : .clear))
        .contentShape(Rectangle())
        .onTapGesture { agents.jump(to: session) }
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }

    static func duration(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        return m < 60 ? "\(max(m, 1))m" : "\(m / 60)h \(m % 60)m"
    }
}

private struct StatePill: View {
    let state: AgentSession.State
    var body: some View {
        let (text, color): (String, Color) = switch state {
        case .working: ("Working", .blue)
        case .waiting: ("Needs you", .orange)
        case .idle: ("Idle", .gray)
        }
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(color == .gray ? Theme.secondary : color)
        .padding(.horizontal, 9).frame(height: 22)
        .background(Capsule().fill(color.opacity(0.15)))
    }
}

// MARK: - File shelf

struct ShelfPageView: View {
    @EnvironmentObject var shelf: Shelf

    var body: some View {
        VStack(spacing: 0) {
            TopStrip { IslandTabs() } trailing: {
                if !shelf.items.isEmpty {
                    CircleButton(symbol: "dot.radiowaves.left.and.right", help: "AirDrop all") { shelf.airDrop(shelf.items) }
                    CircleButton(symbol: "folder.fill", help: "Show all in Finder") { shelf.reveal(shelf.items) }
                    CircleButton(symbol: "trash.fill", help: "Clear shelf (files stay where they are)") { shelf.clear() }
                }
            }

            if shelf.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 22)).foregroundStyle(Theme.secondary)
                    Text("Drag files onto the notch to keep them here").font(.system(size: 12.5, weight: .medium))
                    Text("Then drag them out into any app, or AirDrop them.").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: 96)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 5]))
                    .foregroundStyle(Color.white.opacity(0.22)))
                .padding(.horizontal, 28)
                .padding(.top, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(shelf.items) { ShelfTile(item: $0) }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 8)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ShelfTile: View {
    @EnvironmentObject var shelf: Shelf
    let item: Shelf.Item
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: shelf.thumbnail(for: item))
                .resizable().aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        Button { shelf.remove(item.id) } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 15))
                                .foregroundStyle(.white, Color(white: 0.3))
                        }
                        .buttonStyle(.plain).offset(x: 6, y: -6)
                    }
                }
            Text(item.name)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(2).multilineTextAlignment(.center)
                .frame(width: 76, height: 28, alignment: .top)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Theme.surface : .clear))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { shelf.open(item) }
        .contextMenu {
            Button("Open") { shelf.open(item) }
            Button("Show in Finder") { shelf.reveal([item]) }
            Button("AirDrop") { shelf.airDrop([item]) }
            Divider()
            Button("Remove from Shelf") { shelf.remove(item.id) }
        }
        .help("Drag out to use · double-click to open")
    }
}

// MARK: - Calendar

struct CalendarPageView: View {
    @EnvironmentObject var calendar: CalendarWatcher

    var body: some View {
        VStack(spacing: 0) {
            TopStrip { IslandTabs() } trailing: {
                Text(Date(), format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondary)
            }

            Group {
                if !calendar.isAuthorized && calendar.overrideMeetings == nil {
                    HStack(spacing: 12) {
                        Image(systemName: "calendar").font(.system(size: 20)).foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("See your next meeting in the notch").font(.system(size: 13, weight: .semibold))
                            Text(calendar.status == .denied
                                 ? "Calendar access is off. Turn it on for Perch in System Settings."
                                 : "With a Join button for Zoom, Meet and Teams links.")
                                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        if calendar.status == .denied {
                            PillButton(title: "Open Settings") { calendar.openPrivacySettings() }
                        } else {
                            PillButton(title: "Connect Calendar", symbol: "calendar.badge.plus", prominent: true) {
                                calendar.requestAccess()
                            }
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
                } else if (calendar.overrideMeetings ?? calendar.meetings).isEmpty {
                    Text("Nothing else scheduled for today 🎉")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 50)
                } else {
                    VStack(spacing: 4) {
                        ForEach((calendar.overrideMeetings ?? calendar.meetings).prefix(4)) { MeetingRow(meeting: $0) }
                    }
                }
            }
            .padding(.horizontal, 28)
            Spacer(minLength: 0)
        }
    }
}

private struct MeetingRow: View {
    @EnvironmentObject var calendar: CalendarWatcher
    let meeting: Meeting

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(meeting.color).frame(width: 4, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("\(meeting.start.formatted(date: .omitted, time: .shortened)) – \(meeting.end.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Text(meeting.shortStatus())
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(meeting.isOngoing ? .green : Theme.secondary)
            if meeting.joinURL != nil {
                JoinButton { calendar.join(meeting) }
            }
        }
        .frame(height: 46)
    }
}

struct JoinButton: View {
    var compact = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "video.fill").font(.system(size: compact ? 9 : 10, weight: .bold))
                Text("Join").font(.system(size: compact ? 11 : 12, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 8 : 12)
            .frame(height: compact ? 20 : 28)
            .background(Capsule().fill(Color.green))
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}

// MARK: - Quick ask

struct QuickAskBar: View {
    @EnvironmentObject var store: AppStore
    @State private var text = ""
    @AppStorage("quickAskTarget") private var target = "Claude"

    private let targets: [(name: String, base: String, query: String)] = [
        ("Claude", "https://claude.ai", "https://claude.ai/new?q="),
        ("ChatGPT", "https://chatgpt.com", "https://chatgpt.com/?q="),
    ]

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(targets, id: \.name) { t in
                    Button(t.name) { target = t.name }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkle").font(.system(size: 10, weight: .bold))
                    Text(target).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()

            TextField("", text: $text, prompt: Text("Ask \(target) anything…").foregroundStyle(Color.white.opacity(0.35)))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onSubmit(send)

            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(text.isEmpty ? AnyShapeStyle(Theme.surfaceHover) : AnyShapeStyle(Theme.accent)))
            }
            .buttonStyle(.plain)
            .disabled(text.isEmpty)
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: 34)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().strokeBorder(Theme.stroke))
    }

    /// Opens the question in the notch, pre-filled in Claude or ChatGPT.
    private func send() {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, let t = targets.first(where: { $0.name == target }),
              let encoded = question.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: t.query + encoded), let host = URL(string: t.base)?.host else { return }
        let app = store.apps.first { $0.kind == .web && $0.url?.host == host }
            ?? store.add(PinnedApp(name: t.name, kind: .web, location: t.base))
        text = ""
        WebPool.shared.load(url, in: app)
        Launcher.openInNotch(app)
    }
}

// MARK: - Live agent status beside the notch

/// Left of the notch: agent icon + the session's real name.
struct AgentWingTitle: View {
    let session: AgentSession
    var detailed = true
    var body: some View {
        HStack(spacing: 6) {
            AgentGlyph(kind: session.kind, size: 18, active: session.state != .idle)
            Text(detailed ? session.title : session.kind.shortName)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1).truncationMode(.tail)
                .contentTransition(.opacity)
        }
        .animation(.easeOut(duration: 0.25), value: session.title)
    }
}

/// Right of the notch: what it's doing now, plus a ring showing finished / total steps.
struct AgentWingProgress: View {
    let session: AgentSession
    var others = 0
    var body: some View {
        HStack(spacing: 6) {
            Text(session.activity ?? "Working…")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1).truncationMode(.tail)
                .contentTransition(.opacity)
                .id(session.activity)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            if let live = session.live, let progress = live.progress {
                StepRing(progress: progress, color: session.kind.color, label: "\(live.doneCount)/\(live.steps.count)")
            } else {
                WorkingSpinner()
            }
            if others > 0 {
                Text("+\(others)").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(Theme.secondary)
            }
        }
        .animation(.easeOut(duration: 0.25), value: session.activity)
    }
}

struct StepRing: View {
    let progress: Double
    let color: Color
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
                Circle().trim(from: 0, to: max(progress, 0.04))
                    .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
            .animation(.spring(response: 0.5), value: progress)
            Text(label).font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .fixedSize()
    }
}


/// One row of chips to connect Perch to Codex, Cursor and Gemini CLI.
struct AgentConnectStrip: View {
    @State private var statuses: [String: AgentHooks.Status] = [:]
    @State private var message: String?
    @State private var messageIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Also connect").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
                ForEach(AgentHooks.all) { i in chip(i) }
                Spacer(minLength: 0)
            }
            if let message {
                Text(message).font(.system(size: 10.5))
                    .foregroundStyle(messageIsError ? .red : Theme.secondary).lineLimit(2)
            }
        }
        .onAppear(perform: refresh)
    }

    private func chip(_ i: AgentHooks.Integration) -> some View {
        let status = statuses[i.id] ?? .none
        let on = status == .current
        return Button {
            do {
                if on {
                    try AgentHooks.remove(i)
                    message = "\(i.kind.name) disconnected."
                } else {
                    try AgentHooks.install(i)
                    message = "\(i.kind.name): \(i.summary.lowercased())." + (i.note.map { " " + $0 } ?? "")
                }
                messageIsError = false
            } catch {
                message = "Couldn't update \(i.configPath): \(error.localizedDescription)"
                messageIsError = true
            }
            refresh()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: on ? "checkmark.circle.fill" : status == .outdated ? "arrow.triangle.2.circlepath" : "plus.circle")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(on ? i.kind.color : Theme.secondary)
                Text(i.kind.shortName).font(.system(size: 11.5, weight: .semibold))
            }
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(on ? i.kind.color.opacity(0.16) : Theme.surface))
            .overlay(Capsule().strokeBorder(on ? i.kind.color.opacity(0.5) : .clear, lineWidth: 1))
            .opacity(i.detected || on ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .help(on ? "Disconnect \(i.kind.name)"
                 : "\(i.summary). Adds hooks to ~/\(i.configPath); a backup is saved first."
                   + (i.detected ? "" : " (\(i.kind.name) doesn't seem to be set up on this Mac yet.)"))
    }

    private func refresh() {
        statuses = Dictionary(uniqueKeysWithValues: AgentHooks.all.map { ($0.id, AgentHooks.status($0)) })
    }
}
