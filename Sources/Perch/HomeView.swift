import SwiftUI

enum Launcher {
    /// Opens the installed Mac app when there is one (e.g. Claude.app), otherwise the web app in the notch.
    static func open(_ app: PinnedApp) {
        if app.opensMacApp, let url = app.macAppURL {
            NotchController.shared.collapse(restoreFocus: false)
            if WindowDocker.shared.enabled {
                WindowDocker.shared.toggle(appURL: url, size: app.size.dimensions)
            } else {
                NativeApps.open(url)
            }
        } else {
            openInNotch(app)
        }
    }

    static func openInNotch(_ app: PinnedApp) {
        NotchController.shared.open(page: .app(app.id), activate: true, sticky: true)
    }
}

struct HomeView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var icons: IconLoader

    var body: some View {
        VStack(spacing: 0) {
            TopStrip {
                IslandTabs()
            } trailing: {
                ClockLabel()
                BatteryLabel()
                CircleButton(symbol: "gearshape.fill", help: "Settings") {
                    NotchController.shared.show(page: .settings)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(store.apps) { app in
                        AppTile(app: app)
                    }
                    AddTile()
                }
                .padding(.horizontal, 32)
                .padding(.top, 12)
                .padding(.bottom, 10)
            }
            .frame(height: 104)

            QuickAskBar()
                .padding(.horizontal, 30)

            Spacer(minLength: 0)
        }
    }
}

private struct AppTile: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var icons: IconLoader
    @EnvironmentObject var pool: WebPool
    let app: PinnedApp

    var body: some View {
        Button { Launcher.open(app) } label: {
            VStack(spacing: 7) {
                AppIconView(name: app.name, image: icons.image(for: app), size: 54, tint: app.presetTint, isMacIcon: app.macAppURL != nil)
                    .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                    .overlay(alignment: .topTrailing) { UnreadDot(count: pool.badges[app.id] ?? 0) }
                Text(app.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .frame(width: 70)
            }
        }
        .buttonStyle(.plain)
        .hoverLift()
        .help(app.opensMacApp ? "Open the \(app.name) app (right-click for options)" : "Open \(app.name) in the notch")
        .contextMenu {
            if app.kind == .web, let mac = app.macAppURL {
                let appName = FileManager.default.displayName(atPath: mac.path).replacingOccurrences(of: ".app", with: "")
                Button { store.setPreferMacApp(true, for: app.id) } label: {
                    if app.opensMacApp { Label("Open the \(appName) App", systemImage: "checkmark") } else { Text("Open the \(appName) App") }
                }
                Button { store.setPreferMacApp(false, for: app.id) } label: {
                    if !app.opensMacApp { Label("Open in the Notch", systemImage: "checkmark") } else { Text("Open in the Notch") }
                }
                Divider()
            }
            if app.kind == .web {
                Menu("Panel Size") {
                    ForEach(PanelSize.allCases) { size in
                        Button { store.setSize(size, for: app.id) } label: {
                            if app.size == size { Label(size.title, systemImage: "checkmark") } else { Text(size.title) }
                        }
                    }
                }
                Button("Open in Browser") { if let url = app.url { NSWorkspace.shared.open(url) } }
                Divider()
            }
            Button("Move Left") { store.move(app.id, by: -1) }
            Button("Move Right") { store.move(app.id, by: 1) }
            Divider()
            Button("Remove from Perch", role: .destructive) { store.remove(app.id) }
        }
    }
}

private struct AddTile: View {
    @State private var hovering = false

    var body: some View {
        Button { NotchController.shared.show(page: .add) } label: {
            VStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                    .foregroundStyle(.white.opacity(hovering ? 0.6 : 0.3))
                    .frame(width: 54, height: 54)
                    .overlay(Image(systemName: "plus").font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.6)))
                Text("Add App")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .hoverLift()
    }
}

private struct ClockLabel: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            HStack(spacing: 6) {
                Text(context.date, format: .dateTime.hour().minute())
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
        }
    }
}

private struct BatteryLabel: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            if let battery = BatteryInfo.read() {
                HStack(spacing: 4) {
                    Text("\(battery.percent)%")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.secondary)
                    Image(systemName: battery.symbol)
                        .font(.system(size: 14))
                        .foregroundStyle(battery.charging ? .green : (battery.percent < 20 ? .red : .white.opacity(0.85)))
                }
            }
        }
    }
}
