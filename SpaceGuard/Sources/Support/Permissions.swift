import AppKit
import ApplicationServices
import CoreGraphics

/// Accessibility = observe/act on other apps' windows (AXObserver) and post synthetic key events.
/// Input Monitoring = listen-only CGEventTap for keyboard/mouse/trackpad timestamps.
enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var inputMonitoring: Bool { CGPreflightListenEventAccess() }
    static var postEvents: Bool { CGPreflightPostEventAccess() }
    static var allGranted: Bool { accessibility && inputMonitoring }

    /// "Automatically rearrange Spaces based on most recent use" (com.apple.dock mru-spaces, default ON).
    /// When on, Space order changes behind our back, which makes ⌃←/⌃→ step counting less reliable.
    static var spacesAutoRearrange: Bool {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        let v = CFPreferencesCopyAppValue("mru-spaces" as CFString, "com.apple.dock" as CFString)
        return (v as? NSNumber)?.boolValue ?? true
    }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        _ = CGRequestPostEventAccess()
    }

    static func requestInputMonitoring() {
        if !CGRequestListenEventAccess() { openInputMonitoringSettings() }
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openInputMonitoringSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    static func openKeyboardShortcutsSettings() {
        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }

    static func openDesktopAndDockSettings() {
        open("x-apple.systempreferences:com.apple.Desktop-Settings.extension")
    }

    private static func open(_ url: String) {
        NotificationCenter.default.post(name: .spaceGuardWillShowOwnUI, object: "System Settings")
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    static func logStatus() {
        Log.app.info("permissions: accessibility=\(accessibility, privacy: .public) inputMonitoring=\(inputMonitoring, privacy: .public) postEvents=\(postEvents, privacy: .public)")
    }

    /// Relaunch — some TCC grants (Input Monitoring) only take effect for a fresh process.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}

extension Notification.Name {
    /// Posted right before SpaceGuard shows its own window or opens System Settings, so the
    /// resulting Space change is not treated as an unwanted jump.
    static let spaceGuardWillShowOwnUI = Notification.Name("SpaceGuardWillShowOwnUI")
}
