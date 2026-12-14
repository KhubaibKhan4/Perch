import AppKit
import SwiftUI
import WebKit

/// Keeps one live web view per pinned app so each stays signed in and keeps its state
/// while the notch is closed.
final class WebPool: NSObject, ObservableObject {
    static let shared = WebPool()
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    @Published private(set) var loading: Set<UUID> = []
    /// Unread counts read from each web app's page title, e.g. "(3) WhatsApp" or "Inbox (12)".
    @Published private(set) var badges: [UUID: Int] = [:]
    private var views: [UUID: WKWebView] = [:]
    private var titleObservers: [UUID: NSKeyValueObservation] = [:]

    func webView(for app: PinnedApp) -> WKWebView {
        if let existing = views[app.id] { return existing }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // cookies persist, so you stay signed in
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true

        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = Self.userAgent
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        view.navigationDelegate = self
        view.uiDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        if let url = app.url { view.load(URLRequest(url: url)) }
        views[app.id] = view
        let id = app.id
        titleObservers[id] = view.observe(\.title, options: [.new]) { [weak self] web, _ in
            DispatchQueue.main.async { self?.titleChanged(id: id, title: web.title ?? "") }
        }
        return view
    }

    /// For renders only.
    func setPreviewBadges(_ badges: [UUID: Int]) { self.badges = badges }

    /// Loads a specific address in an app's panel (used by the quick-ask bar).
    func load(_ url: URL, in app: PinnedApp) {
        webView(for: app).load(URLRequest(url: url))
    }

    /// Loads pinned web apps quietly in the background so their unread counts stay current.
    func preloadForBadges() {
        guard UserDefaults.standard.bool(forKey: Prefs.unreadBadges),
              UserDefaults.standard.bool(forKey: Prefs.keepAppsLoaded) else { return }
        for app in AppStore.shared.apps where app.kind == .web && !app.opensMacApp {
            _ = webView(for: app)
        }
    }

    static func unreadCount(in title: String) -> Int {
        let patterns = [#"^\((\d+)\+?\)"#, #"\((\d+)\+?\)"#, #"^(\d+) (new|unread)"#]
        for p in patterns {
            if let r = title.range(of: p, options: .regularExpression) {
                let digits = title[r].filter(\.isNumber)
                if let n = Int(digits) { return n }
            }
        }
        return 0
    }

    private func titleChanged(id: UUID, title: String) {
        let count = Self.unreadCount(in: title)
        let old = badges[id] ?? 0
        guard count != old else { return }
        withAnimation(Theme.spring) { badges[id] = count > 0 ? count : nil }
        let visible: Bool = {
            if case .app(let shown) = NotchModel.shared.page, NotchModel.shared.isExpanded { return shown == id }
            return false
        }()
        if count > old, !visible, UserDefaults.standard.bool(forKey: Prefs.unreadBadges) {
            ActivityCenter.shared.show(IslandAlert(kind: .newMessage(id, count)), for: 4)
        }
    }

    func reload(_ id: UUID) { views[id]?.reload() }

    func goHome(_ id: UUID) {
        guard let app = AppStore.shared.app(id), let url = app.url else { return }
        views[id]?.load(URLRequest(url: url))
    }

    func currentURL(_ id: UUID) -> URL? { views[id]?.url ?? AppStore.shared.app(id)?.url }

    func unload(_ id: UUID) {
        views[id]?.removeFromSuperview()
        views[id] = nil
        titleObservers[id] = nil
        badges[id] = nil
        loading.remove(id)
    }

    func unloadAll() {
        let visible: UUID? = {
            if case .app(let id) = NotchModel.shared.page, NotchModel.shared.isExpanded { return id }
            return nil
        }()
        for id in views.keys where id != visible { unload(id) }
    }

    private func id(of view: WKWebView) -> UUID? { views.first { $0.value === view }?.key }
}

extension WebPool: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let id = id(of: webView) { loading.insert(id) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let id = id(of: webView) else { return }
        loading.remove(id)
        // Ask the page for its best icon (apple-touch-icon first, then the largest icon).
        let js = """
        (() => { const l=[...document.querySelectorAll('link[rel*="icon"]')].map(e=>({h:e.href,
          s:parseInt(((e.sizes&&e.sizes.value)||'0').split('x')[0])||0, a:e.rel.includes('apple')?1:0}));
          l.sort((a,b)=>(b.a-a.a)||(b.s-a.s)); return l.length?l[0].h:null })()
        """
        webView.evaluateJavaScript(js) { result, _ in
            guard let href = result as? String, let url = URL(string: href),
                  let app = AppStore.shared.app(id), app.kind == .web else { return }
            IconLoader.shared.offer(iconURL: url, for: app.iconKey)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let id = id(of: webView) { loading.remove(id) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let id = id(of: webView) { loading.remove(id) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // ⌘-click opens links in the default browser.
        if action.modifierFlags.contains(.command), let url = action.request.url, action.navigationType == .linkActivated {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}

extension WebPool: WKUIDelegate {
    // Links that open new windows (target=_blank, sign-in pop-ups) load in the same panel.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    // File uploads (e.g. attaching a file in Claude or ChatGPT).
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        NotchController.shared.lowerForModal(true)
        panel.begin { response in
            completionHandler(response == .OK ? panel.urls : nil)
            NotchController.shared.lowerForModal(false)
        }
    }

    // Microphone / camera: macOS asks the user the first time.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.prompt)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        NotchController.shared.lowerForModal(true)
        alert.runModal()
        NotchController.shared.lowerForModal(false)
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        NotchController.shared.lowerForModal(true)
        let ok = alert.runModal() == .alertFirstButtonReturn
        NotchController.shared.lowerForModal(false)
        completionHandler(ok)
    }
}

/// Hosts the pooled web view for one app inside the SwiftUI notch layout.
struct WebAppContainer: NSViewRepresentable {
    let app: PinnedApp

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) { attach(to: container) }

    private func attach(to container: NSView) {
        let web = WebPool.shared.webView(for: app)
        guard web.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        web.removeFromSuperview()
        web.frame = container.bounds
        web.autoresizingMask = [.width, .height]
        container.addSubview(web)
        DispatchQueue.main.async { web.window?.makeFirstResponder(web) }
    }
}
