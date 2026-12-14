import AppKit

// Perch runs as a menu bar accessory app: no Dock icon, one notch panel.
let app = NSApplication.shared
SelfTest.runIfRequested()
Snapshot.runIfRequested()
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
