import SwiftUI
import UniformTypeIdentifiers

struct AddAppView: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var icons: IconLoader
    @State private var name = ""
    @State private var address = ""
    @State private var error: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TopStrip {
                CircleButton(symbol: "chevron.left", help: "Back") { NotchController.shared.show(page: .home) }
                Text("Add an App").font(.system(size: 14, weight: .semibold))
            } trailing: {
                EmptyView()
            }

            VStack(alignment: .leading, spacing: 16) {
                SectionTitle("Popular")
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(Preset.all) { preset in
                        PresetCard(preset: preset, pinned: store.isPinned(preset)) {
                            let app = store.add(PinnedApp(name: preset.name, kind: .web, location: preset.url))
                            if app.opensMacApp { NotchController.shared.show(page: .home) } else { Launcher.open(app) }
                        }
                    }
                }

                SectionTitle("Any website")
                HStack(spacing: 8) {
                    DarkField(placeholder: "Name (optional)", text: $name, onSubmit: addCustom)
                        .frame(width: 150)
                    DarkField(placeholder: "example.com", text: $address, onSubmit: addCustom)
                    PillButton(title: "Add", symbol: "plus", prominent: true, action: addCustom)
                }
                if let error {
                    Text(error).font(.system(size: 11.5)).foregroundStyle(Color(red: 1, green: 0.5, blue: 0.5))
                }

                HStack {
                    SectionTitle("Mac apps")
                    Spacer()
                    PillButton(title: "Choose a Mac App…", symbol: "macwindow", action: chooseMacApp)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 8)

            Spacer(minLength: 0)
        }
    }

    private func addCustom() {
        guard let url = AppStore.normalizedURL(address) else {
            error = "Enter a website address, like notion.so"
            return
        }
        error = nil
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        let fallback = host.split(separator: ".").first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? host
        let app = store.add(PinnedApp(name: name.isEmpty ? fallback : name, kind: .web, location: url.absoluteString))
        name = ""
        address = ""
        Launcher.open(app)
    }

    private func chooseMacApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Pin to Notch"
        NotchController.shared.lowerForModal(true)
        panel.begin { response in
            NotchController.shared.lowerForModal(false)
            guard response == .OK else { return }
            for url in panel.urls {
                let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                store.add(PinnedApp(name: name, kind: .native, location: url.path))
            }
            NotchController.shared.show(page: .home)
        }
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.secondary)
    }
}

private struct PresetCard: View {
    @EnvironmentObject var icons: IconLoader
    let preset: Preset
    let pinned: Bool
    let action: () -> Void
    @State private var hovering = false

    private var macApp: URL? { NativeApps.installedURL(forHost: preset.host) }
    private var hasMacApp: Bool { macApp != nil }
    private var presetIcon: NSImage? {
        if let macApp { return icons.nativeIcon(path: macApp.path) }
        return icons.webIcon(host: preset.host)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AppIconView(name: preset.name, image: presetIcon, size: 30, tint: preset.tint, isMacIcon: hasMacApp)
                    .overlay(alignment: .bottomTrailing) {
                        if pinned {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white, .green)
                                .background(Circle().fill(.black).padding(1))
                                .offset(x: 4, y: 4)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(preset.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if hasMacApp {
                        Text("Mac app installed")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(hovering ? Theme.surfaceHover : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
        }
        .buttonStyle(.plain)
        .disabled(pinned)
        .opacity(pinned ? 0.55 : 1)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .help(pinned ? "\(preset.name) is already pinned" : "Pin \(preset.name)")
    }
}
