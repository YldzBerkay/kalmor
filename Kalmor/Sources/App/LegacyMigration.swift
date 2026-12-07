import AppKit

/// One-time migration from the pre-rebrand build (bundle ID `dev.spaceguard.SpaceGuard`).
///
/// Changing the bundle ID gives the app a fresh `UserDefaults` domain, so on first launch we copy the
/// old domain's keys (settings, shortcuts, reminders, clipboard history, screen time) into the new one.
/// Keys the new domain already has are never overwritten. Clipboard images already live in
/// `~/Library/Application Support/Kalmor/` and need no move.
///
/// What cannot be migrated (macOS ties these to the bundle ID):
/// - Accessibility / Input Monitoring grants: onboarding opens automatically while they are missing.
/// - Launch at Login: the user turns it on again in Customize › General.
///
/// Must run before `Settings.shared` is first touched (see `main.swift`).
enum LegacyMigration {
    static let legacyBundleID = "dev.spaceguard.SpaceGuard"
    private static let doneKey = "migratedFromLegacyBundleV1"

    static func runIfNeeded() {
        terminateLegacyInstances()

        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }

        guard Bundle.main.bundleIdentifier != legacyBundleID,
              let old = defaults.persistentDomain(forName: legacyBundleID), !old.isEmpty else { return }

        let current = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        var copied = 0
        for (key, value) in old where current[key] == nil {
            defaults.set(value, forKey: key)
            copied += 1
        }
        // Permission grants do not carry over, so walk the user through setup again.
        defaults.set(false, forKey: "onboardingCompleted")
        Log.app.notice("Migrated \(copied, privacy: .public) settings from \(legacyBundleID, privacy: .public)")
    }

    /// Two copies running at once would install duplicate event taps (double snapping, double paste).
    private static func terminateLegacyInstances() {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: legacyBundleID) {
            Log.app.notice("Terminating legacy instance pid \(app.processIdentifier, privacy: .public)")
            if !app.terminate() { app.forceTerminate() }
        }
    }
}
