import AppKit
import Carbon

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var hotKey: HotKey?
    private var clipboardHotKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        let controller = NotchController.shared
        controller.start()
        ActivityCenter.shared.start()
        AgentMonitor.shared.start()
        AgentRequests.shared.start()
        CalendarWatcher.shared.start()
        ClipboardHistory.shared.start()
        SystemHUD.shared.start()
        // Load pinned web apps quietly so unread badges work without opening them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { WebPool.shared.preloadForBadges() }
        buildStatusItem()
        Updater.shared.start()

        // ⌃⌥Space toggles the notch from anywhere.
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)) {
            NotchController.shared.toggleFromKeyboard()
        }
        // ⌃⌥V: clipboard history
        clipboardHotKey = HotKey(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey)) {
            let model = NotchModel.shared
            if model.isExpanded, model.page == .clipboard {
                NotchController.shared.collapse(restoreFocus: true)
            } else {
                NotchController.shared.open(page: .clipboard, activate: true, sticky: true)
            }
        }

        // First launch (or the first since setup was added): walk through permissions and connections.
        if !UserDefaults.standard.bool(forKey: Prefs.didSetup) {
            UserDefaults.standard.set(true, forKey: Prefs.didOnboard)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { SetupWindow.shared.show() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Any card still waiting goes back to Claude's own prompt when the socket closes.
        HookServer.shared.stop()
    }

    // MARK: perch:// links (sent by Claude Code hooks)

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "perch" && url.host == "agent" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let event = items.first { $0.name == "event" }?.value ?? "working"
            let project = items.first { $0.name == "project" }?.value.flatMap { $0.isEmpty ? nil : $0 }
            AgentMonitor.shared.handleHook(event: event, project: project)
        }
    }

    // MARK: Status item

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Perch")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Perch", action: #selector(openPerch), keyEquivalent: " ")
            .keyEquivalentModifierMask = [.control, .option]
        menu.addItem(withTitle: "Add an App…", action: #selector(openAdd), keyEquivalent: "")
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "Setup Guide…", action: #selector(openSetup), keyEquivalent: "")
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
        item.menu = menu
        statusItem = item
    }

    @objc private func openPerch() { NotchController.shared.open(page: .home, activate: true, sticky: true) }
    @objc private func openAdd() { NotchController.shared.open(page: .add, activate: true, sticky: true) }
    @objc private func openSetup() { SetupWindow.shared.show() }
    @objc private func checkForUpdates() { Updater.shared.checkForUpdates() }
    @objc private func openSettings() { NotchController.shared.open(page: .settings, activate: true, sticky: true) }

    // MARK: Main menu (needed so ⌘C / ⌘V / ⌘A work inside pinned web apps)

    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: "View")
        let reload = view.addItem(withTitle: "Reload", action: #selector(reloadCurrent), keyEquivalent: "r")
        reload.target = self
        let close = view.addItem(withTitle: "Close Perch", action: #selector(closePerch), keyEquivalent: "w")
        close.target = self
        viewItem.submenu = view
        main.addItem(viewItem)

        NSApp.mainMenu = main
    }

    @objc private func reloadCurrent() {
        if case .app(let id) = NotchModel.shared.page { WebPool.shared.reload(id) }
    }

    @objc private func closePerch() { NotchController.shared.collapse(restoreFocus: true) }
}
