import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @EnvironmentObject var model: NotchModel
    @AppStorage(Prefs.hoverToOpen) private var hoverToOpen = true
    @AppStorage(Prefs.hoverDelay) private var hoverDelay = 0.15
    @AppStorage(Prefs.showFakeNotch) private var showFakeNotch = true
    @AppStorage(Prefs.keepAppsLoaded) private var keepAppsLoaded = true
    @AppStorage(Prefs.showAppsInNotch) private var showAppsInNotch = true
    @AppStorage(Prefs.wingAppCount) private var wingAppCount = 4
    @AppStorage(Prefs.showMeetings) private var showMeetings = false
    @AppStorage(Prefs.unreadBadges) private var unreadBadges = true
    @AppStorage(Prefs.agentAlerts) private var agentAlerts = true
    @AppStorage(Prefs.agentDetails) private var agentDetails = true
    @AppStorage(Prefs.clipboardHistory) private var clipboardHistory = true
    @AppStorage(Prefs.systemHUD) private var systemHUD = true
    @AppStorage(Prefs.dropDownMacApps) private var dropDownMacApps = false
    @State private var axTrusted = AXIsProcessTrusted()
    @AppStorage(Prefs.approveInNotch) private var approveInNotch = true
    @AppStorage(Prefs.approvalWait) private var approvalWait = 60.0
    @AppStorage(Prefs.replyWindow) private var replyWindow = 12.0
    @ObservedObject private var calendar = CalendarWatcher.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TopStrip {
                CircleButton(symbol: "chevron.left", help: "Back") { NotchController.shared.show(page: .home) }
                Text("Settings").font(.system(size: 14, weight: .semibold))
            } trailing: {
                EmptyView()
            }

            ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 10) {
                SettingsCard {
                    SettingRow(symbol: "cursorarrow.motionlines", title: "Open on hover",
                               detail: "Move the pointer to the notch to peek at your apps.") {
                        Toggle("", isOn: $hoverToOpen).labelsHidden()
                    }
                    if hoverToOpen {
                        Divider().overlay(Theme.stroke)
                        SettingRow(symbol: "timer", title: "Hover delay",
                                   detail: hoverDelay < 0.05 ? "Instant" : String(format: "%.2f seconds", hoverDelay)) {
                            Slider(value: $hoverDelay, in: 0...0.6).frame(width: 150)
                        }
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "keyboard", title: "Keyboard shortcut",
                               detail: "Open or close Perch from anywhere.") {
                        Text("⌃ ⌥ Space")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Theme.surface))
                    }
                }

                SettingsCard {
                    SettingRow(symbol: "sparkles", title: "AI agent alerts",
                               detail: "Bounce the island when Claude Code or Codex finishes or needs you.") {
                        Toggle("", isOn: $agentAlerts).labelsHidden()
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "hand.raised.fill", title: "Approve from the notch",
                               detail: "Allow or deny Claude Code's requests and answer its questions in the island.") {
                        Toggle("", isOn: $approveInNotch).labelsHidden()
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "hourglass", title: "Wait for an answer",
                               detail: "Then Claude asks in its own window as usual.") {
                        Picker("", selection: $approvalWait) {
                            Text("30 s").tag(30.0); Text("1 min").tag(60.0); Text("5 min").tag(300.0)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "arrowshape.turn.up.left.fill", title: "Reply when Claude finishes",
                               detail: "Keeps the reply box open briefly; Claude's turn ends after it closes.") {
                        Picker("", selection: $replyWindow) {
                            Text("Off").tag(0.0); Text("12 s").tag(12.0); Text("30 s").tag(30.0)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "text.below.photo", title: "Live task names",
                               detail: "Show what Claude is working on and its progress beside the notch.") {
                        Toggle("", isOn: $agentDetails).labelsHidden()
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "calendar", title: "Upcoming meetings",
                               detail: calendar.status == .denied ? "Calendar access is off in System Settings."
                                                                  : "Show meetings 10 minutes before they start, with Join.") {
                        Toggle("", isOn: Binding(get: { showMeetings && calendar.isAuthorized }, set: { on in
                            if on && !calendar.isAuthorized {
                                calendar.status == .denied ? calendar.openPrivacySettings() : calendar.requestAccess()
                            } else { showMeetings = on }
                        })).labelsHidden()
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "app.badge", title: "Unread badges",
                               detail: "Keep pinned web apps loaded to show unread counts and alerts.") {
                        Toggle("", isOn: $unreadBadges).labelsHidden()
                            .onChange(of: unreadBadges) { _, on in if on { WebPool.shared.preloadForBadges() } }
                    }
                }

                SettingsCard {
                    SettingRow(symbol: "doc.on.clipboard", title: "Clipboard history",
                               detail: "Press ⌃⌥V to paste something you copied earlier. Kept in memory only.") {
                        Toggle("", isOn: $clipboardHistory).labelsHidden()
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "speaker.wave.2.fill", title: "Volume & brightness",
                               detail: "Show the level in the island when you change it.") {
                        Toggle("", isOn: $systemHUD).labelsHidden()
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "macwindow.badge.plus", title: "Drop Mac apps from the notch",
                               detail: dropDownMacApps && !axTrusted
                                    ? "Allow Perch in Accessibility settings, then come back."
                                    : "The real Claude app slides down under the notch; click again to tuck it away.") {
                        HStack(spacing: 8) {
                            if dropDownMacApps && !axTrusted {
                                PillButton(title: "Allow") {
                                    WindowDocker.shared.requestPermission()
                                    WindowDocker.shared.openAccessibilitySettings()
                                }
                            }
                            Toggle("", isOn: Binding(get: { dropDownMacApps }, set: { on in
                                dropDownMacApps = on
                                if on && !AXIsProcessTrusted() { WindowDocker.shared.requestPermission() }
                            })).labelsHidden()
                        }
                    }
                    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                        if dropDownMacApps { axTrusted = AXIsProcessTrusted() }
                    }
                }

                SettingsCard {
                    SettingRow(symbol: "square.grid.3x1.below.line.grid.1x2", title: "Show apps beside the notch",
                               detail: "Click an icon next to the notch to open that app right away.") {
                        Toggle("", isOn: $showAppsInNotch).labelsHidden()
                            .onChange(of: showAppsInNotch) { _, _ in NotchController.shared.refreshSize() }
                    }
                    if showAppsInNotch {
                        Divider().overlay(Theme.stroke)
                        SettingRow(symbol: "number", title: "Apps beside the notch",
                                   detail: "Fewer icons leave more room for menu bar items.") {
                            Picker("", selection: $wingAppCount) {
                                ForEach([2, 4, 6], id: \.self) { Text("\($0)").tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 120)
                        }
                    }
                }

                SettingsCard {
                    if !model.hasPhysicalNotch {
                        SettingRow(symbol: "capsule.fill", title: "Show virtual notch",
                                   detail: "This Mac has no notch. Show a small pill at the top of the screen.") {
                            Toggle("", isOn: $showFakeNotch).labelsHidden()
                        }
                        Divider().overlay(Theme.stroke)
                    }
                    SettingRow(symbol: "bolt.horizontal.circle", title: "Keep apps running",
                               detail: "Apps stay loaded when Perch closes. Turn off to save memory.") {
                        Toggle("", isOn: $keepAppsLoaded).labelsHidden()
                    }
                    Divider().overlay(Theme.stroke)
                    SettingRow(symbol: "power", title: "Launch at login",
                               detail: loginError ?? "Start Perch when you log in to your Mac.") {
                        Toggle("", isOn: $launchAtLogin).labelsHidden()
                            .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                    }
                }

                HStack {
                    Text("Perch \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                    Spacer()
                    PillButton(title: "Quit Perch", symbol: "power") { NSApp.terminate(nil) }
                }
                .padding(.top, 2)
            }
            .toggleStyle(.switch)
            .tint(Color(red: 0.6, green: 0.45, blue: 1))
            .controlSize(.small)
            .padding(.horizontal, 32)
            .padding(.top, 6)
            .padding(.bottom, 18)
            }

            Spacer(minLength: 0)
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't change this. Move Perch to Applications and try again."
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 10) { content }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke))
    }
}

private struct SettingRow<Control: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(2)
            }
            Spacer(minLength: 12)
            control
        }
    }
}
