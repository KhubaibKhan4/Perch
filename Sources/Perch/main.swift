import AppKit

// Perch runs as a menu bar accessory app: no Dock icon, one notch panel.
HookClient.runIfRequested() // Claude Code hook helper: answers and exits before any UI starts
let app = NSApplication.shared
SelfTest.runIfRequested()
Snapshot.runIfRequested()
MainActor.assumeIsolated { Promo.runIfRequested() }
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
