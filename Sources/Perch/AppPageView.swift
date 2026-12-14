import SwiftUI

/// A pinned web app running inside the notch.
struct AppPageView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var icons: IconLoader
    @EnvironmentObject var pool: WebPool
    let app: PinnedApp

    var body: some View {
        VStack(spacing: 0) {
            TopStrip {
                CircleButton(symbol: "square.grid.2x2.fill", help: "All apps") {
                    NotchController.shared.show(page: .home)
                }
                ForEach(store.apps.prefix(5)) { other in
                    Button { Launcher.open(other) } label: {
                        AppIconView(name: other.name, image: icons.image(for: other), size: 22, tint: other.presetTint, isMacIcon: other.macAppURL != nil)
                            .padding(2)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(other.id == app.id ? Color.white.opacity(0.85) : .clear, lineWidth: 1.5)
                            )
                            .opacity(other.id == app.id ? 1 : 0.7)
                    }
                    .buttonStyle(.plain)
                    .hoverLift()
                    .help(other.name)
                }
            } trailing: {
                if pool.loading.contains(app.id) {
                    ProgressView().controlSize(.small).scaleEffect(0.75)
                }
                CircleButton(symbol: "arrow.clockwise", help: "Reload (⌘R)") { WebPool.shared.reload(app.id) }
                CircleButton(symbol: "house.fill", help: "Back to \(app.name) start page") { WebPool.shared.goHome(app.id) }
                if let mac = app.macAppURL {
                    CircleButton(symbol: "arrow.up.forward.app.fill", help: "Open the \(app.name) Mac app") {
                        NotchController.shared.collapse(restoreFocus: false)
                        NativeApps.open(mac)
                    }
                }
                CircleButton(symbol: "safari.fill", help: "Open in browser") {
                    if let url = WebPool.shared.currentURL(app.id) { NSWorkspace.shared.open(url) }
                }
                SizeMenu(app: app)
            }

            WebAppContainer(app: app)
                .id(app.id)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
    }
}

private struct SizeMenu: View {
    @EnvironmentObject var store: AppStore
    let app: PinnedApp

    var body: some View {
        Menu {
            ForEach(PanelSize.allCases) { size in
                Button { store.setSize(size, for: app.id) } label: {
                    if app.size == size { Label(size.title, systemImage: "checkmark") } else { Text(size.title) }
                }
            }
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.surface))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Panel size")
    }
}
