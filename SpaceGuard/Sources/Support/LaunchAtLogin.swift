import ServiceManagement

/// Launch at login via SMAppService (macOS 13+). Works best when the app lives in /Applications.
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            Log.app.info("launch at login → \(enabled, privacy: .public) (status \(SMAppService.mainApp.status.rawValue))")
        } catch {
            Log.app.error("launch at login failed: \(error.localizedDescription, privacy: .public)")
        }
        if requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
