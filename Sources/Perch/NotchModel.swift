import AppKit
import SwiftUI

enum Prefs {
    static let hoverToOpen = "hoverToOpen"
    static let hoverDelay = "hoverDelay"
    static let showFakeNotch = "showFakeNotch"
    static let keepAppsLoaded = "keepAppsLoaded"
    static let didOnboard = "didOnboard"
    static let didSetup = "didSetup"
    static let showAppsInNotch = "showAppsInNotch"
    static let wingAppCount = "wingAppCount"
    static let showMeetings = "showMeetings"
    static let unreadBadges = "unreadBadges"
    static let agentAlerts = "agentAlerts"
    static let agentDetails = "agentDetails"
    static let clipboardHistory = "clipboardHistory"
    static let systemHUD = "systemHUD"
    static let dropDownMacApps = "dropDownMacApps"
    static let approveInNotch = "approveInNotch"
    static let approvalWait = "approvalWait"
    static let replyWindow = "replyWindow"

    static func register() {
        UserDefaults.standard.register(defaults: [
            hoverToOpen: true,
            hoverDelay: 0.15,
            showFakeNotch: true,
            keepAppsLoaded: true,
            showAppsInNotch: true,
            wingAppCount: 4,
            showMeetings: false,
            unreadBadges: true,
            agentAlerts: true,
            agentDetails: true,
            clipboardHistory: true,
            systemHUD: true,
            dropDownMacApps: false,
            approveInNotch: true,
            approvalWait: 60.0,
            replyWindow: 12.0,
        ])
    }
}

/// Where the notch is on screen, or where a "virtual notch" goes on Macs without one.
struct NotchGeometry {
    let screen: NSScreen
    let hasPhysicalNotch: Bool
    let size: CGSize

    static func current() -> NotchGeometry {
        let screens = NSScreen.screens
        let notched = screens.first { $0.safeAreaInsets.top > 0 }
        let screen = notched ?? NSScreen.main ?? screens[0]

        if let notched, let left = notched.auxiliaryTopLeftArea, let right = notched.auxiliaryTopRightArea {
            let width = notched.frame.width - left.width - right.width
            return NotchGeometry(screen: notched, hasPhysicalNotch: true,
                                 size: CGSize(width: width, height: notched.safeAreaInsets.top))
        }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let height = min(max(menuBar, 24), 32)
        return NotchGeometry(screen: screen, hasPhysicalNotch: false, size: CGSize(width: 186, height: height))
    }
}

enum PanelSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var dimensions: CGSize {
        switch self {
        case .small: CGSize(width: 600, height: 540)
        case .medium: CGSize(width: 740, height: 680)
        case .large: CGSize(width: 920, height: 820)
        }
    }
}

final class NotchModel: ObservableObject {
    static let shared = NotchModel()

    enum Mode: Equatable { case collapsed, peek, open }
    enum Page: Equatable { case home, app(UUID), add, settings, music, timer, agents, shelf, calendar, clipboard, requests }

    @Published var mode: Mode = .collapsed
    @Published var page: Page = .home
    @Published var notchSize = CGSize(width: 186, height: 32)
    @Published var hasPhysicalNotch = false
    @Published var maxHeight: CGFloat = 900

    var isExpanded: Bool { mode != .collapsed }

    func expandedSize(for page: Page) -> CGSize {
        let size: CGSize
        switch page {
        case .home:
            size = CGSize(width: 700, height: notchSize.height + 162)
        case .agents:
            let shown = AgentMonitor.shared.sessions.prefix(4)
            let rowsHeight = shown.isEmpty ? 54 : shown.reduce(CGFloat(0)) { $0 + ($1.live?.progress != nil ? 68 : 56) }
            size = CGSize(width: 720, height: notchSize.height + 24 + rowsHeight + 64 + 34 + 28) // + "Also connect" and usage rows
        case .requests:
            size = CGSize(width: 720, height: notchSize.height + RequestCardMetrics.height(for: AgentRequests.shared.current))
        case .clipboard:
            let rows = CGFloat(min(max(ClipboardHistory.shared.filtered.count, 1), 7))
            size = CGSize(width: 700, height: notchSize.height + 34 + rows * 42 + 16)
        case .shelf:
            size = CGSize(width: 700, height: notchSize.height + 146)
        case .calendar:
            let rows = CGFloat(min(max((CalendarWatcher.shared.overrideMeetings ?? CalendarWatcher.shared.meetings).count, 1), 4))
            size = CGSize(width: 700, height: notchSize.height + 30 + rows * 50)
        case .music:
            size = CGSize(width: 700, height: notchSize.height + 150)
        case .timer:
            size = CGSize(width: 700, height: notchSize.height + 100)
        case .add:
            size = CGSize(width: 700, height: 372)
        case .settings:
            size = CGSize(width: 700, height: 520)
        case .app(let id):
            size = (AppStore.shared.app(id)?.size ?? .medium).dimensions
        }
        return CGSize(width: max(size.width, notchSize.width + 360, collapsedSize.width + 40), height: min(size.height, maxHeight))
    }

    /// Apps shown beside the closed notch: first half on the left, the rest on the right.
    var wingApps: (left: [PinnedApp], right: [PinnedApp]) {
        let d = UserDefaults.standard
        guard d.bool(forKey: Prefs.showAppsInNotch) else { return ([], []) }
        let apps = Array(AppStore.shared.apps.prefix(max(0, min(d.integer(forKey: Prefs.wingAppCount), 8))))
        let half = (apps.count + 1) / 2
        return (Array(apps[..<half]), Array(apps[half...]))
    }

    static let wingIconSize: CGFloat = 20
    static let wingSpacing: CGFloat = 8

    var wingWidth: CGFloat {
        switch ActivityCenter.shared.compact {
        case .request: return 176
        case .alert:
            switch ActivityCenter.shared.alert?.kind {
            case .newMessage: return 92
            case .volume, .brightness: return 112
            case .taskDone, .note: return 170
            case .agentDone, .agentNeedsYou:
                return UserDefaults.standard.bool(forKey: Prefs.agentDetails) ? 170 : 124
            default: return 124
            }
        case .meeting: return 104
        case .agentWaiting:
            return UserDefaults.standard.bool(forKey: Prefs.agentDetails) ? 170 : 104
        case .agentWorking:
            return UserDefaults.standard.bool(forKey: Prefs.agentDetails) ? 170 : 66
        case .timer: return 70
        case .music: return 58
        case .task: return 170
        case nil: break
        }
        let w = wingApps
        let n = CGFloat(max(w.left.count, w.right.count))
        return n == 0 ? 0 : n * Self.wingIconSize + (n - 1) * Self.wingSpacing + 20
    }

    var collapsedSize: CGSize { CGSize(width: notchSize.width + wingWidth * 2, height: notchSize.height) }

    var shapeSize: CGSize { isExpanded ? expandedSize(for: page) : collapsedSize }
}
