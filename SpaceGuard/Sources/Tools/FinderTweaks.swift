import Foundation

/// Reads and writes standard macOS Finder preferences (`com.apple.finder`).
enum FinderTweaks {
    private static let domain = "com.apple.finder" as CFString

    static var foldersFirst: Bool {
        get { readBool("_FXSortFoldersFirst") }
        set { writeBool("_FXSortFoldersFirst", newValue) }
    }

    static var showHiddenFiles: Bool {
        get { readBool("AppleShowAllFiles") }
        set { writeBool("AppleShowAllFiles", newValue) }
    }

    static var showPathBar: Bool {
        get { readBool("ShowPathbar") }
        set { writeBool("ShowPathbar", newValue) }
    }

    static var showStatusBar: Bool {
        get { readBool("ShowStatusBar") }
        set { writeBool("ShowStatusBar", newValue) }
    }

    private static func readBool(_ key: String) -> Bool {
        CFPreferencesAppSynchronize(domain)
        let val = CFPreferencesCopyAppValue(key as CFString, domain)
        return (val as? NSNumber)?.boolValue ?? false
    }

    private static func writeBool(_ key: String, _ value: Bool) {
        CFPreferencesSetAppValue(key as CFString, value as CFBoolean, domain)
        CFPreferencesAppSynchronize(domain)
        restartFinder()
    }

    static func restartFinder() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["Finder"]
        try? task.run()
    }
}
