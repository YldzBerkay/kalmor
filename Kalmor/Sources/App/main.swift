import AppKit

let app = NSApplication.shared
LegacyMigration.runIfNeeded() // before Settings.shared is created by AppDelegate
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // menu-bar only (LSUIElement is also set in Info.plist)
app.run()
