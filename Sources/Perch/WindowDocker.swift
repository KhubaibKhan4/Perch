import AppKit
import ApplicationServices

/// Brings a real Mac app's window (e.g. the Claude app) down from the notch, centred under it,
/// and tucks it away again on the next click. Uses the Accessibility API, which needs the
/// user's permission (System Settings → Privacy & Security → Accessibility).
final class WindowDocker {
    static let shared = WindowDocker()

    /// Where each app's window was before Perch moved it, so it can be put back.
    private var originalFrames: [pid_t: CGRect] = [:]
    private var docked: Set<pid_t> = []

    var enabled: Bool { UserDefaults.standard.bool(forKey: Prefs.dropDownMacApps) }
    var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the macOS permission prompt (once) and opens the Accessibility settings pane.
    func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens `app` as a drop-down under the notch; if it's already down and in front, tucks it away.
    func toggle(appURL: URL, size: CGSize) {
        guard let bundleID = Bundle(url: appURL)?.bundleIdentifier else { NativeApps.open(appURL); return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first

        if let running, running.isActive, docked.contains(running.processIdentifier) {
            tuckAway(running)
            return
        }
        guard isTrusted else { NativeApps.open(appURL); return }

        if let running, !running.isTerminated {
            running.unhide()
            drop(running, size: size, attempt: 0)
        } else {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { [weak self] app, _ in
                guard let app else { return }
                DispatchQueue.main.async { self?.drop(app, size: size, attempt: 0) }
            }
        }
    }

    private func drop(_ app: NSRunningApplication, size: CGSize, attempt: Int) {
        guard let window = Self.mainWindow(of: app.processIdentifier) else {
            // The app may still be opening its window.
            if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.drop(app, size: size, attempt: attempt + 1) }
            } else {
                app.activate()
            }
            return
        }
        let pid = app.processIdentifier
        if !docked.contains(pid), let frame = Self.frame(of: window) { originalFrames[pid] = frame }

        let target = Self.targetFrame(size: size)
        // Start slightly smaller right under the notch, then settle, for a "drops out of the notch" feel.
        let start = CGRect(x: target.midX - target.width * 0.46, y: target.minY,
                           width: target.width * 0.92, height: target.height * 0.92)
        Self.setFrame(window, start)
        app.activate()
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { Self.setFrame(window, target) }
        docked.insert(pid)
    }

    private func tuckAway(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        app.hide()
        docked.remove(pid)
        // Put the window back where it was once it's hidden, so the Dock opens it as before.
        if let original = originalFrames.removeValue(forKey: pid) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if let window = Self.mainWindow(of: pid) { Self.setFrame(window, original) }
            }
        }
    }

    // MARK: Geometry (Accessibility uses top-left origin coordinates of the main display)

    static func targetFrame(size: CGSize) -> CGRect {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
        let primaryHeight = NSScreen.screens[0].frame.height
        let menuBar = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
        let w = min(size.width, screen.visibleFrame.width - 40)
        let h = min(size.height, screen.visibleFrame.height - 30)
        let x = screen.frame.midX - w / 2
        let topInCocoa = screen.frame.maxY - menuBar - 6
        let y = primaryHeight - topInCocoa
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: AX helpers

    static func mainWindow(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success, let value {
                return (value as! AXUIElement)
            }
        }
        var windows: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
           let list = windows as? [AXUIElement], let first = list.first {
            return first
        }
        return nil
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    static func setFrame(_ window: AXUIElement, _ frame: CGRect) {
        var size = frame.size
        var origin = frame.origin
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) }
        // Some apps clamp size until they've moved; set size again after the move.
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
    }
}
