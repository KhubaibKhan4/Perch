import AppKit
import SwiftUI

struct PinnedApp: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case web, native }

    var id = UUID()
    var name: String
    var kind: Kind
    /// A web address for web apps, a file path for Mac apps.
    var location: String
    var size: PanelSize = .medium
    /// nil = automatic: use the Mac app when it's installed.
    var preferMacApp: Bool? = nil

    var url: URL? { kind == .web ? URL(string: location) : URL(fileURLWithPath: location) }
    var iconKey: String { kind == .web ? (url?.host ?? location) : location }
    /// The installed Mac version of this web app (e.g. Claude.app for claude.ai), if any.
    var macAppURL: URL? {
        if kind == .native { return URL(fileURLWithPath: location) }
        return NativeApps.installedURL(forHost: url?.host)
    }
    /// True when clicking this app should open a Mac app rather than the notch panel.
    var opensMacApp: Bool { kind == .native || ((preferMacApp ?? true) && macAppURL != nil) }
    var presetTint: Color? { Preset.all.first { URL(string: $0.url)?.host == url?.host }?.tint }
}

struct Preset: Identifiable {
    let name: String
    let url: String
    let tint: Color
    var id: String { url }
    var host: String { URL(string: url)?.host ?? url }

    static let all: [Preset] = [
        Preset(name: "Claude", url: "https://claude.ai", tint: Color(red: 0.85, green: 0.47, blue: 0.34)),
        Preset(name: "ChatGPT", url: "https://chatgpt.com", tint: Color(red: 0.1, green: 0.65, blue: 0.5)),
        Preset(name: "Gemini", url: "https://gemini.google.com", tint: Color(red: 0.3, green: 0.5, blue: 0.95)),
        Preset(name: "Perplexity", url: "https://www.perplexity.ai", tint: Color(red: 0.13, green: 0.55, blue: 0.6)),
        Preset(name: "WhatsApp", url: "https://web.whatsapp.com", tint: Color(red: 0.15, green: 0.75, blue: 0.4)),
        Preset(name: "Gmail", url: "https://mail.google.com", tint: Color(red: 0.9, green: 0.3, blue: 0.25)),
        Preset(name: "Notion", url: "https://www.notion.so", tint: Color(white: 0.55)),
        Preset(name: "YouTube Music", url: "https://music.youtube.com", tint: Color(red: 0.95, green: 0.2, blue: 0.25)),
    ]
}

/// Known Mac apps for popular websites, matched by bundle identifier.
enum NativeApps {
    static let bundleIDs: [String: String] = [
        "claude.ai": "com.anthropic.claudefordesktop",
        "chatgpt.com": "com.openai.chat",
        "chat.openai.com": "com.openai.chat",
        "www.perplexity.ai": "ai.perplexity.mac",
        "perplexity.ai": "ai.perplexity.mac",
        "web.whatsapp.com": "net.whatsapp.WhatsApp",
        "www.notion.so": "notion.id",
        "notion.so": "notion.id",
        "app.slack.com": "com.tinyspeck.slackmacgap",
        "open.spotify.com": "com.spotify.client",
        "discord.com": "com.hnc.Discord",
        "web.telegram.org": "ru.keepcoder.Telegram",
        "teams.microsoft.com": "com.microsoft.teams2",
        "teams.live.com": "com.microsoft.teams2",
        "www.figma.com": "com.figma.Desktop",
        "linear.app": "com.linear",
    ]

    private static var cache: [String: URL?] = [:]
    private static var cachedAt = Date.distantPast

    static func installedURL(forHost host: String?) -> URL? {
        guard let host, let bundleID = bundleIDs[host] else { return nil }
        if Date().timeIntervalSince(cachedAt) > 30 { cache.removeAll(); cachedAt = Date() }
        if let hit = cache[bundleID] { return hit }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        cache[bundleID] = url
        return url
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

final class AppStore: ObservableObject {
    static let shared = AppStore()

    @Published private(set) var apps: [PinnedApp] = []

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("apps.json")
    }()

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([PinnedApp].self, from: data) {
            apps = saved
        } else {
            // First launch: start with Claude and ChatGPT pinned.
            apps = Preset.all.prefix(2).map { PinnedApp(name: $0.name, kind: .web, location: $0.url) }
            save()
        }
    }

    func app(_ id: UUID) -> PinnedApp? { apps.first { $0.id == id } }

    /// For renders only: shows these apps without saving them.
    func setPreview(_ apps: [PinnedApp]) { self.apps = apps }

    func isPinned(_ preset: Preset) -> Bool {
        apps.contains { $0.kind == .web && $0.url?.host == preset.host }
    }

    @discardableResult
    func add(_ app: PinnedApp) -> PinnedApp {
        apps.append(app)
        save()
        return app
    }

    func remove(_ id: UUID) {
        apps.removeAll { $0.id == id }
        WebPool.shared.unload(id)
        save()
    }

    func move(_ id: UUID, by offset: Int) {
        guard let i = apps.firstIndex(where: { $0.id == id }) else { return }
        let j = min(max(i + offset, 0), apps.count - 1)
        guard i != j else { return }
        apps.swapAt(i, j)
        save()
    }

    func setSize(_ size: PanelSize, for id: UUID) {
        guard let i = apps.firstIndex(where: { $0.id == id }) else { return }
        apps[i].size = size
        save()
        NotchController.shared.refreshSize()
    }

    func setPreferMacApp(_ prefer: Bool, for id: UUID) {
        guard let i = apps.firstIndex(where: { $0.id == id }) else { return }
        apps[i].preferMacApp = prefer
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(apps) { try? data.write(to: fileURL, options: .atomic) }
    }

    /// Turns what the user typed ("claude.ai", "https://…") into a usable web address.
    static func normalizedURL(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let host = url.host, host.contains(".") else { return nil }
        return url
    }
}

/// Loads and caches app icons: Mac app icons from disk, web icons from the site itself.
final class IconLoader: ObservableObject {
    static let shared = IconLoader()

    @Published private(set) var images: [String: NSImage] = [:]
    private var requested: Set<String> = []
    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch/Icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func image(for app: PinnedApp) -> NSImage? {
        if let mac = app.macAppURL { return nativeIcon(path: mac.path) }
        return webIcon(host: app.iconKey)
    }

    func nativeIcon(path: String) -> NSImage? {
        if let img = images[path] { return img }
        let img = NSWorkspace.shared.icon(forFile: path)
        DispatchQueue.main.async { self.images[path] = img }
        return img
    }

    func webIcon(host: String) -> NSImage? {
        if let img = images[host] { return img }
        guard !requested.contains(host) else { return nil }
        requested.insert(host)
        let file = dir.appendingPathComponent(host + ".png")
        if let img = NSImage(contentsOf: file) {
            DispatchQueue.main.async { self.images[host] = img }
            return img
        }
        fetch(host: host, candidates: ["https://\(host)/apple-touch-icon.png",
                                       "https://\(host)/apple-touch-icon-precomposed.png"])
        return nil
    }

    /// Called by a web view once a page has loaded and told us its best icon.
    func offer(iconURL: URL, for host: String) {
        guard images[host] == nil else { return }
        fetch(host: host, candidates: [iconURL.absoluteString])
    }

    private func fetch(host: String, candidates: [String]) {
        guard let first = candidates.first, let url = URL(string: first) else { return }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(WebPool.userAgent, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            if ok, let data, let img = NSImage(data: data), img.size.width >= 16 {
                if let png = img.pngData() { try? png.write(to: self.dir.appendingPathComponent(host + ".png")) }
                DispatchQueue.main.async { self.images[host] = img }
            } else if candidates.count > 1 {
                self.fetch(host: host, candidates: Array(candidates.dropFirst()))
            }
        }.resume()
    }
}

extension NSImage {
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
