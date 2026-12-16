import AppKit
import Combine
import SwiftUI

/// A borderless panel that sits above the menu bar, exactly over the notch.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // Allow the window to sit in the menu bar area without being pushed down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Owns the notch window and decides when it opens, peeks and closes.
final class NotchController: NSObject {
    static let shared = NotchController()

    private let model = NotchModel.shared
    private var panel: NotchPanel!
    private var geometry = NotchGeometry.current()
    private var tracker: Timer?
    private var hoverStart: Date?
    private var leaveStart: Date?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var previousApp: NSRunningApplication?
    private var shrinkWork: DispatchWorkItem?
    private var appsObserver: AnyCancellable?
    private var activityObserver: AnyCancellable?
    private var scrollMonitor: Any?
    private var swipeAccumulator: CGFloat = 0
    private var swipeLocked = false

    /// A live activity wins; otherwise reopen the last web app, or the home screen.
    private func pageForOpening() -> NotchModel.Page {
        let live = ActivityCenter.shared.preferredPage
        if live != .home { return live }
        if case .app = model.page { return model.page }
        return .home
    }

    /// Pauses auto-close, e.g. while a file picker is open.
    var suspendAutoCollapse = false

    private let shadowPad: CGFloat = 36
    private let spring = Animation.spring(response: 0.42, dampingFraction: 0.8)

    // MARK: Setup

    func start() {
        Prefs.register()
        applyGeometry()

        panel = NotchPanel(contentRect: collapsedFrame(),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let root = NotchRootView()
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
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()

        tracker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.track() }
        RunLoop.main.add(tracker!, forMode: .common)

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.model.isExpanded, !self.suspendAutoCollapse else { return }
            self.collapse(restoreFocus: false)
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            switch self.model.mode {
            case .collapsed:
                // Clicks on the app icons beside the notch are handled by the icons themselves.
                let mid = self.panel.frame.width / 2
                let x = event.locationInWindow.x
                let compact = ActivityCenter.shared.compact
                // With live activity beside the notch, the whole island opens it, except the Join button.
                let onActivity = compact != nil && !((compact == .meeting || compact == .request) && x > mid)
                if onActivity || abs(x - mid) <= self.model.notchSize.width / 2 {
                    self.open(page: self.pageForOpening(), activate: true, sticky: true)
                }
            case .peek: self.makeSticky()
            case .open: break
            }
            return event
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.keyCode == 53, self.model.isExpanded else { return event }
            if case .app = self.model.page { return event } // let Esc reach the web app
            self.collapse(restoreFocus: true)
            return nil
        }

        // Re-fit the closed notch when pinned apps or the wing settings change.
        // Re-fit the closed island when an activity starts, ends or an alert appears.
        activityObserver = ActivityCenter.shared.objectWillChange
            .merge(with: AgentMonitor.shared.objectWillChange, CalendarWatcher.shared.objectWillChange,
                   ClipboardHistory.shared.objectWillChange, AgentRequests.shared.objectWillChange,
                   ScriptTasks.shared.objectWillChange)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    // The root view reads these through ActivityCenter, so nudge it to redraw too.
                    NotchModel.shared.objectWillChange.send()
                    self?.refitCollapsed()
                    self?.refitExpanded()
                }
            }
        // Two-finger horizontal swipe on the open island switches Apps / Music / Timer.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self, event.window === self.panel, self.model.isExpanded else { return event }
            let swipeable = NotchModel.Page.swipePages(ActivityCenter.shared)
            guard let index = swipeable.firstIndex(of: self.model.page) else { return event }
            if event.phase == .began { self.swipeAccumulator = 0; self.swipeLocked = false }
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return event }
            self.swipeAccumulator += event.scrollingDeltaX
            if !self.swipeLocked && abs(self.swipeAccumulator) > 45 {
                self.swipeLocked = true
                let step = self.swipeAccumulator < 0 ? 1 : -1
                let next = min(max(index + step, 0), swipeable.count - 1)
                if next != index { self.show(page: swipeable[next]) }
            }
            if event.phase == .ended || event.phase == .cancelled { self.swipeAccumulator = 0; self.swipeLocked = false }
            return nil
        }
        appsObserver = AppStore.shared.$apps.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.refitCollapsed() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refitCollapsed),
                                               name: UserDefaults.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appResigned),
                                               name: NSApplication.didResignActiveNotification, object: nil)
    }

    private func applyGeometry() {
        geometry = NotchGeometry.current()
        model.notchSize = geometry.size
        model.hasPhysicalNotch = geometry.hasPhysicalNotch
        model.maxHeight = geometry.screen.frame.height - 80
    }

    @objc private func screensChanged() {
        applyGeometry()
        panel.setFrame(model.isExpanded ? frame(for: model.shapeSize) : collapsedFrame(), display: true)
    }

    private var lastCollapsedWidth: CGFloat = 0

    @objc private func refitCollapsed() {
        let width = model.collapsedSize.width
        guard width != lastCollapsedWidth else { return }
        lastCollapsedWidth = width
        withAnimation(spring) { model.objectWillChange.send() }
        if !model.isExpanded { resizeWindow(to: model.collapsedSize, collapsing: true) }
    }

    private var lastExpandedSize: CGSize = .zero

    /// Pages like Agents and Calendar grow or shrink as their lists change.
    private func refitExpanded() {
        guard model.isExpanded else { return }
        let size = model.expandedSize(for: model.page)
        guard size != lastExpandedSize else { return }
        lastExpandedSize = size
        resizeWindow(to: size)
    }

    /// Re-measures the open page (e.g. when the request card changes).
    func refitForContent() {
        lastExpandedSize = .zero
        refitExpanded()
    }

    /// Opens (or switches) to a page without taking keyboard focus, e.g. while dragging files over the notch.
    func peek(page: NotchModel.Page) {
        if model.isExpanded {
            resizeWindow(to: model.expandedSize(for: page))
            withAnimation(spring) { model.page = page }
        } else {
            open(page: page, activate: false, sticky: false)
        }
    }

    @objc private func appResigned() {
        if model.mode == .open && !suspendAutoCollapse { collapse(restoreFocus: false) }
    }

    // MARK: Frames

    private func frame(for size: CGSize) -> NSRect {
        let s = geometry.screen.frame
        let w = size.width + shadowPad * 2
        let h = size.height + shadowPad
        return NSRect(x: (s.midX - w / 2).rounded(), y: s.maxY - h, width: w, height: h)
    }

    private func collapsedFrame() -> NSRect {
        let s = geometry.screen.frame
        let w = model.collapsedSize.width + 40
        let h = geometry.size.height
        return NSRect(x: (s.midX - w / 2).rounded(), y: s.maxY - h, width: w, height: h)
    }

    /// The visible black shape in screen coordinates.
    private func shapeRect(margin: CGFloat = 0) -> NSRect {
        let s = geometry.screen.frame
        let size = model.shapeSize
        return NSRect(x: s.midX - size.width / 2 - margin, y: s.maxY - size.height - margin,
                      width: size.width + margin * 2, height: size.height + margin + 2)
    }

    private func hotZone() -> NSRect {
        let s = geometry.screen.frame
        let size = geometry.size
        return NSRect(x: s.midX - size.width / 2 - 8, y: s.maxY - size.height - 2,
                      width: size.width + 16, height: size.height + 4)
    }

    /// Grow the window before animating bigger; shrink it after animating smaller.
    private func resizeWindow(to size: CGSize, collapsing: Bool = false) {
        shrinkWork?.cancel()
        let target = collapsing ? collapsedFrame() : frame(for: size)
        if target.width >= panel.frame.width && target.height >= panel.frame.height {
            panel.setFrame(target, display: true)
        } else {
            let work = DispatchWorkItem { [weak self] in self?.panel.setFrame(target, display: true) }
            shrinkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }

    // MARK: Hover tracking

    private func track() {
        let p = NSEvent.mouseLocation
        let defaults = UserDefaults.standard
        switch model.mode {
        case .collapsed:
            guard defaults.bool(forKey: Prefs.hoverToOpen), hotZone().contains(p) else { hoverStart = nil; return }
            if let start = hoverStart {
                if Date().timeIntervalSince(start) >= defaults.double(forKey: Prefs.hoverDelay) {
                    hoverStart = nil
                    open(page: ActivityCenter.shared.preferredPage, activate: false, sticky: false)
                }
            } else {
                hoverStart = Date()
            }
        case .peek:
            if shapeRect(margin: 14).contains(p) {
                leaveStart = nil
            } else if let start = leaveStart {
                if Date().timeIntervalSince(start) > 0.3 { collapse(restoreFocus: false) }
            } else {
                leaveStart = Date()
            }
        case .open:
            break
        }
    }

    // MARK: Opening and closing

    func open(page: NotchModel.Page, activate: Bool, sticky: Bool) {
        leaveStart = nil
        if activate || sticky, let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }
        let size = model.expandedSize(for: page)
        resizeWindow(to: size)
        withAnimation(spring) {
            model.page = page
            model.mode = sticky ? .open : .peek
        }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func makeSticky() {
        guard model.mode == .peek else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }
        model.mode = .open
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func show(page: NotchModel.Page) {
        if model.mode == .peek { makeSticky() }
        let size = model.expandedSize(for: page)
        resizeWindow(to: size)
        withAnimation(spring) { model.page = page }
        if case .app = page {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Re-layout after the current app's panel size changes.
    func refreshSize() {
        guard model.isExpanded else { return }
        resizeWindow(to: model.expandedSize(for: model.page))
        withAnimation(spring) { model.objectWillChange.send() }
    }

    func collapse(restoreFocus: Bool) {
        guard model.isExpanded else { return }
        withAnimation(spring) { model.mode = .collapsed }
        if model.page == .add || model.page == .settings { model.page = .home }
        resizeWindow(to: model.notchSize, collapsing: true)
        if panel.isKeyWindow { panel.resignKey() }
        if !UserDefaults.standard.bool(forKey: Prefs.keepAppsLoaded) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { WebPool.shared.unloadAll() }
        }
        if restoreFocus, let previousApp, !previousApp.isTerminated {
            previousApp.activate()
        }
    }

    func toggleFromKeyboard() {
        if model.mode == .open {
            collapse(restoreFocus: true)
        } else if model.mode == .peek {
            makeSticky()
        } else {
            open(page: pageForOpening(), activate: true, sticky: true)
        }
    }

    /// Temporarily drop below normal windows (e.g. so a file picker is visible).
    func lowerForModal(_ lowered: Bool) {
        suspendAutoCollapse = lowered
        panel.level = lowered ? .floating : NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
    }
}
