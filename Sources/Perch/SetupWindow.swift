import AppKit
import EventKit
import ServiceManagement
import SwiftUI

/// First-run setup: every permission and connection Perch can use, in one place.
/// Shown once on first launch (and after updating from a version without it); reopen it from the menu bar.
final class SetupWindow {
    static let shared = SetupWindow()
    private var window: NSWindow?

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = SetupView { [weak self] in self?.close() }
            .environmentObject(AgentMonitor.shared)
            .environmentObject(CalendarWatcher.shared)
        let host = NSHostingView(rootView: view)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: SetupView.height),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(white: 0.07, alpha: 1)
        w.contentView = host
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func close() {
        UserDefaults.standard.set(true, forKey: Prefs.didSetup)
        window?.close()
        window = nil
        // Show where Perch lives.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NotchController.shared.open(page: .home, activate: false, sticky: false)
        }
    }
}

struct SetupView: View {
    static let height: CGFloat = 646
    /// The app icon (also when run outside the bundle, as in snapshots).
    static let icon: NSImage? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        ?? NSImage(contentsOfFile: FileManager.default.currentDirectoryPath + "/Resources/AppIcon.icns")
    @EnvironmentObject var agents: AgentMonitor
    @EnvironmentObject var calendar: CalendarWatcher
    var onDone: () -> Void = {}

    @State private var axTrusted = AXIsProcessTrusted()
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var error: String?
    @State private var cliLinked = PerchCLI.linkInstalled

    private var claudeDetected: Bool {
        FileManager.default.fileExists(atPath: AgentMonitor.settingsURL.deletingLastPathComponent().path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                if let icon = Self.icon {
                    Image(nsImage: icon).resizable().frame(width: 56, height: 56)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Perch").font(.system(size: 22, weight: .bold))
                    Text("Turn on what you'd like. You can change any of this later in Settings.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                }
            }
            .padding(.top, 34)
            .padding(.bottom, 18)

            VStack(spacing: 8) {
                step(symbol: "hand.raised.fill", tint: Color(red: 0.85, green: 0.47, blue: 0.34),
                     title: "Approve Claude Code from the notch",
                     detail: claudeHookDetail, done: agents.hooksInstalled && !agents.hooksOutdated) {
                    PillButton(title: agents.hooksOutdated ? "Update" : "Turn On", prominent: true) {
                        run { try agents.installHooks() }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Other coding agents").font(.system(size: 13, weight: .semibold))
                    AgentConnectStrip()
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))

                step(symbol: "doc.on.clipboard", tint: .blue,
                     title: "Paste from clipboard history",
                     detail: axTrusted ? "Allowed. Press ⌃⌥V to paste something you copied earlier."
                                       : "Perch needs Accessibility access to paste for you and to drop Mac apps under the notch.",
                     done: axTrusted) {
                    PillButton(title: "Allow", prominent: true) {
                        WindowDocker.shared.requestPermission()
                        WindowDocker.shared.openAccessibilitySettings()
                    }
                }
                step(symbol: "calendar", tint: .red,
                     title: "Show upcoming meetings",
                     detail: calendar.isAuthorized ? "Allowed. Meetings appear 10 minutes before they start, with Join."
                             : calendar.status == .denied ? "Calendar access is off. Turn it on in System Settings."
                                                          : "See your next meeting in the notch, with a Join button.",
                     done: calendar.isAuthorized) {
                    PillButton(title: calendar.status == .denied ? "Open Settings" : "Allow", prominent: true) {
                        calendar.status == .denied ? calendar.openPrivacySettings() : calendar.requestAccess()
                    }
                }
                step(symbol: "terminal.fill", tint: AgentSession.Kind.script.color,
                     title: "Use Perch from your scripts",
                     detail: cliLinked ? "Installed at ~/.local/bin/perch. Try: perch status \"Building\" --progress 40%"
                                       : "Adds a perch command: show progress, say done, or ask yes/no from any script.",
                     done: cliLinked) {
                    PillButton(title: "Install", prominent: true) {
                        do { _ = try PerchCLI.installLink(); cliLinked = PerchCLI.linkInstalled; error = nil }
                        catch { self.error = "Couldn't install the perch command: \(error.localizedDescription)" }
                    }
                }
                step(symbol: "power", tint: .green, title: "Open Perch at login",
                     detail: "So the notch is ready whenever your Mac is.", done: nil) {
                    Toggle("", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                        .labelsHidden().toggleStyle(.switch)
                }
            }

            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red).padding(.top, 8)
            }

            Spacer(minLength: 12)

            HStack(spacing: 14) {
                shortcut("⌃⌥Space", "open Perch")
                shortcut("⌃⌥V", "clipboard history")
                Spacer()
                PillButton(title: "Done", prominent: true, action: onDone)
            }
            .padding(.bottom, 22)
        }
        .padding(.horizontal, 28)
        .frame(width: 560, height: Self.height)
        .foregroundStyle(.white)
        .background(Color(white: 0.07))
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            // Permissions are granted in System Settings; pick them up when you come back.
            axTrusted = AXIsProcessTrusted()
            agents.refreshHookStatus()
        }
    }

    private var claudeHookDetail: String {
        if agents.hooksInstalled && !agents.hooksOutdated { return "On. Allow, Deny, answers and replies appear in the notch." }
        if agents.hooksOutdated { return "Perch's hooks point to an older copy of Perch. Updating keeps your own hooks." }
        return claudeDetected ? "Adds hooks to ~/.claude/settings.json; a backup is saved first."
                              : "Claude Code doesn't seem to be set up yet. You can turn this on later."
    }

    @ViewBuilder
    private func step<Action: View>(symbol: String, tint: Color, title: String, detail: String, done: Bool?,
                                    @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if done == true {
                Label("Done", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
            } else {
                action()
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
    }

    private func shortcut(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(keys).font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.surface))
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = "Couldn't change Open at Login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = "Couldn't update settings.json: \(error.localizedDescription)" }
    }
}
