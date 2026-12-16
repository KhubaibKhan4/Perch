import AppKit
import Sparkle

/// Auto-updates through Sparkle: checks GitHub releases once a day and installs updates signed with Perch's key.
final class Updater {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?

    /// Only the real app updates itself (not tests, snapshots or a binary run outside its bundle).
    func start() {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var updater: SPUUpdater? { controller?.updater }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }
}
