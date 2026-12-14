import SwiftUI

struct NotchRootView: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var activity: ActivityCenter
    @EnvironmentObject var agents: AgentMonitor
    @EnvironmentObject var calendar: CalendarWatcher
    @AppStorage(Prefs.showFakeNotch) private var showFakeNotch = true
    @State private var dropTargeted = false

    var body: some View {
        let size = model.shapeSize
        let open = model.isExpanded
        let shape = NotchShape(topRadius: open ? 16 : 7, bottomRadius: open ? 30 : 11)
        // Shape width includes the two top "ears".
        let shapeWidth = size.width + (open ? 32 : 14)

        ZStack(alignment: .top) {
            shape
                .fill(Color.black)
                .frame(width: shapeWidth, height: size.height)
                .shadow(color: .black.opacity(open ? 0.5 : 0), radius: 22, y: 10)
                .opacity(collapsedVisible || open ? 1 : 0)

            if !open {
                Group {
                    if let kind = activity.compact {
                        CompactActivityView(kind: kind).id(kind)
                    } else {
                        NotchWings()
                    }
                }
                .frame(width: size.width, height: size.height)
                .transition(.opacity.animation(.easeOut(duration: 0.18)))
            }

            if open {
                NotchContent()
                    .frame(width: size.width, height: size.height)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
                            .animation(.easeOut(duration: 0.22).delay(0.08)),
                        removal: .opacity.animation(.easeIn(duration: 0.1))))
            }
        }
        .frame(width: shapeWidth, height: size.height)
        .clipShape(shape)
        // Drag files onto the notch to park them on the shelf.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Shelf.load(providers) { urls in
                Shelf.shared.add(urls)
                NotchController.shared.show(page: .shelf)
            }
            return true
        }
        .onChange(of: dropTargeted) { _, targeted in
            if targeted { NotchController.shared.peek(page: .shelf) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Bouncy morph when an activity starts, ends or an alert pops in, like the iPhone island.
        .animation(.spring(response: 0.42, dampingFraction: 0.62), value: activity.compact)
        .environment(\.colorScheme, .dark)
    }

    /// On Macs without a notch the collapsed pill is optional.
    private var collapsedVisible: Bool { model.hasPhysicalNotch || showFakeNotch }
}

/// App icons that sit to the left and right of the closed notch. Click one to open it.
struct NotchWings: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var icons: IconLoader

    var body: some View {
        let wings = model.wingApps
        let wing = model.wingWidth
        HStack(spacing: 0) {
            icons(wings.left)
                .frame(width: wing, alignment: .trailing)
                .padding(.trailing, 0)
            Color.clear.frame(width: model.notchSize.width)
            icons(wings.right)
                .frame(width: wing, alignment: .leading)
        }
    }

    private func icons(_ apps: [PinnedApp]) -> some View {
        HStack(spacing: NotchModel.wingSpacing) {
            ForEach(apps) { app in WingIcon(app: app) }
        }
        .padding(.horizontal, 10)
    }
}

private struct WingIcon: View {
    @EnvironmentObject var icons: IconLoader
    @EnvironmentObject var pool: WebPool
    let app: PinnedApp
    @State private var hovering = false

    var body: some View {
        Button { Launcher.open(app) } label: {
            AppIconView(name: app.name, image: icons.image(for: app), size: NotchModel.wingIconSize, tint: app.presetTint, isMacIcon: app.macAppURL != nil)
                .overlay(alignment: .topTrailing) { UnreadDot(count: pool.badges[app.id] ?? 0, small: true) }
                .scaleEffect(hovering ? 1.18 : 1)
                .shadow(color: .white.opacity(hovering ? 0.25 : 0), radius: 4)
        }
        .buttonStyle(.plain)
        .help(app.opensMacApp ? "Open the \(app.name) app" : "Open \(app.name) in the notch")
        .onHover { h in withAnimation(Theme.spring) { hovering = h } }
    }
}

/// Red unread badge for pinned web apps.
struct UnreadDot: View {
    let count: Int
    var small = false
    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: small ? 8 : 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, small ? 3 : 5)
                .frame(minWidth: small ? 12 : 18, minHeight: small ? 12 : 18)
                .background(Capsule().fill(Color.red))
                .overlay(Capsule().strokeBorder(Color.black, lineWidth: small ? 1 : 1.5))
                .offset(x: small ? 5 : 7, y: small ? -5 : -7)
                .transition(.scale.combined(with: .opacity))
        }
    }
}

struct NotchContent: View {
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var store: AppStore

    var body: some View {
        Group {
            switch model.page {
            case .home: HomeView()
            case .add: AddAppView()
            case .settings: SettingsView()
            case .music: MusicPageView()
            case .timer: TimerPageView()
            case .agents: AgentsPageView()
            case .shelf: ShelfPageView()
            case .calendar: CalendarPageView()
            case .clipboard: ClipboardPageView()
            case .requests: RequestsPageView()
            case .app(let id):
                if let app = store.app(id) { AppPageView(app: app) } else { HomeView() }
            }
        }
        .foregroundStyle(.white)
    }
}
