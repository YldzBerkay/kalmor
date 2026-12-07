import Foundation
import Combine

enum FilterMode: String, CaseIterable, Identifiable {
    /// Every app is blocked from moving you, except apps on the list (allowlist).
    case protectAllExceptListed
    /// Only apps on the list are blocked from moving you (blocklist).
    case protectOnlyListed

    var id: String { rawValue }
    var title: String {
        switch self {
        case .protectAllExceptListed: return "Block all apps except the listed ones (allowlist)"
        case .protectOnlyListed: return "Block only the listed apps (blocklist)"
        }
    }
}

/// User preferences, persisted in UserDefaults. Observable so SwiftUI windows can bind to it.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var protectionEnabled: Bool { didSet { d.set(protectionEnabled, forKey: "protectionEnabled") } }
    /// Detect and log, but never switch back. Use it to calibrate before relying on the app.
    @Published var logOnly: Bool { didSet { d.set(logOnly, forKey: "logOnly") } }
    /// Only explicit navigation input (Space shortcuts, swipes, Dock/Mission Control clicks, ⌘Tab) counts
    /// as intentional. When false, ANY click/keypress within the window also counts (fewer reverts).
    @Published var strictInput: Bool { didSet { d.set(strictInput, forKey: "strictInput") } }
    /// Navigation input (swipe, ⌃arrow, Dock click…) counts as intentional for this long. The Space
    /// notification only arrives after the switch animation ends (~0.95 s after a swipe, measured), so
    /// this must be longer than the animation.
    @Published var navWindowMs: Int { didSet { d.set(navWindowMs, forKey: "navWindowMs") } }
    /// Generic input (any click/keypress) window, used only when strict mode is off.
    @Published var inputWindowMs: Int { didSet { d.set(inputWindowMs, forKey: "inputWindowMs") } }
    /// Wait this long after the Space notification to collect the activation notification.
    @Published var decisionDelayMs: Int { didSet { d.set(decisionDelayMs, forKey: "decisionDelayMs") } }
    @Published var filterMode: FilterMode { didSet { d.set(filterMode.rawValue, forKey: "filterMode") } }
    @Published var listedBundleIDs: [String] { didSet { d.set(listedBundleIDs, forKey: "listedBundleIDs") } }
    /// Preemptive focus guard: keep focus on your current app when another app/window/tab activates automatically.
    @Published var blockAutoFocus: Bool { didSet { d.set(blockAutoFocus, forKey: "blockAutoFocus") } }
    /// Immediately hide newly auto-launched background apps (e.g. scripts/helpers) before macOS slides Spaces.
    @Published var hideAutoLaunchedApps: Bool { didSet { d.set(hideAutoLaunchedApps, forKey: "hideAutoLaunchedApps") } }
    /// Try high-velocity synthetic DockSwipe first for instant zero-animation Space switch-back.
    @Published var instantSwitchBack: Bool { didSet { d.set(instantSwitchBack, forKey: "instantSwitchBack") } }
    /// Intercept macOS brightness/volume media keys for external monitors.
    @Published var monitorMediaKeys: Bool { didSet { d.set(monitorMediaKeys, forKey: "monitorMediaKeys") } }
    /// Keep all displays' brightness synchronized when dragging sliders or pressing media keys.
    @Published var syncMonitorBrightness: Bool { didSet { d.set(syncMonitorBrightness, forKey: "syncMonitorBrightness") } }
    /// Show hardware contrast slider on DDC external monitors.
    @Published var showContrastSlider: Bool { didSet { d.set(showContrastSlider, forKey: "showContrastSlider") } }
    /// Rectangle / Magnet–style drag-to-edge & ⌃⌥ keyboard window snapping.
    @Published var windowSnappingEnabled: Bool { didSet { d.set(windowSnappingEnabled, forKey: "windowSnappingEnabled") } }
    /// Gap in pixels between snapped windows and screen edges.
    @Published var windowSnapGap: Int { didSet { d.set(windowSnapGap, forKey: "windowSnapGap") } }
    /// Target percentage for "Neredeyse Tamamını Kapla" (default 90%).
    @Published var almostMaximizePercent: Int { didSet { d.set(almostMaximizePercent, forKey: "almostMaximizePercent") } }
    /// Percentage step for "Küçült" / "Büyüt" (default 10%).
    @Published var resizeStepPercent: Int { didSet { d.set(resizeStepPercent, forKey: "resizeStepPercent") } }
    /// Default tab opened in the menu bar popover ("windows", "protection", "monitors", "tools").
    @Published var defaultPopoverTab: String { didSet { d.set(defaultPopoverTab, forKey: "defaultPopoverTab") } }
    /// UI language ("system", "en", "tr", or community ISO code).
    @Published var appLanguage: String { didSet { d.set(appLanguage, forKey: "appLanguage") } }
    /// Clicking the green traffic-light button maximizes the window instead of entering a Fullscreen Space.
    @Published var smartGreenButtonEnabled: Bool { didSet { d.set(smartGreenButtonEnabled, forKey: "smartGreenButtonEnabled") } }
    /// Windows-style auto-quit when an app's last window is closed.
    @Published var autoQuitOnLastWindowClosed: Bool { didSet { d.set(autoQuitOnLastWindowClosed, forKey: "autoQuitOnLastWindowClosed") } }
    /// Apps excluded from Auto-Quit (keep running in background after last window closes).
    @Published var autoQuitExcludedBundleIDs: [String] { didSet { d.set(autoQuitExcludedBundleIDs, forKey: "autoQuitExcludedBundleIDs") } }
    /// Keep searchable history of recent clipboard text items (ignores password managers).
    @Published var clipboardHistoryEnabled: Bool { didSet { d.set(clipboardHistoryEnabled, forKey: "clipboardHistoryEnabled") } }
    /// Delete unpinned clipboard items older than this many days (0 = keep until the 40-item limit).
    @Published var clipboardRetentionDays: Int { didSet { d.set(clipboardRetentionDays, forKey: "clipboardRetentionDays") } }
    /// Reverse discrete external mouse wheel scroll while keeping Apple Trackpad natural scroll.
    @Published var reverseMouseScroll: Bool { didSet { d.set(reverseMouseScroll, forKey: "reverseMouseScroll") } }
    /// Map external mouse side buttons (Button 3/4) to Back/Forward (`⌘[` / `⌘]`).
    @Published var mouseSideButtonsNav: Bool { didSet { d.set(mouseSideButtonsNav, forKey: "mouseSideButtonsNav") } }
    /// Enable Windows-style `⌘X` → `⌘V` Cut & Paste in Finder.
    @Published var finderCutPaste: Bool { didSet { d.set(finderCutPaste, forKey: "finderCutPaste") } }
    /// Remap Home / End to line start / line end (with Shift selection; skips terminals).
    @Published var windowsHomeEnd: Bool { didSet { d.set(windowsHomeEnd, forKey: "windowsHomeEnd") } }
    /// Show a 4-second CablePeek-style link speed HUD when plugging in USB-C / Thunderbolt devices.
    @Published var usbSpeedPeekEnabled: Bool { didSet { d.set(usbSpeedPeekEnabled, forKey: "usbSpeedPeekEnabled") } }
    /// Show a 4-second Liquid Glass HUD when plugging or unplugging a charger (wattage + battery time).
    @Published var powerPeekEnabled: Bool { didSet { d.set(powerPeekEnabled, forKey: "powerPeekEnabled") } }
    /// Strategy B: try to pull newly created windows onto the current Space (private API, may be ignored).
    @Published var pullNewWindows: Bool { didSet { d.set(pullNewWindows, forKey: "pullNewWindows") } }
    /// Last-resort switch-back via CGSManagedDisplaySetCurrentSpace (glitchy; off by default).
    @Published var allowCGSSwitchFallback: Bool { didSet { d.set(allowCGSSwitchFallback, forKey: "allowCGSSwitchFallback") } }
    @Published var onboardingCompleted: Bool { didSet { d.set(onboardingCompleted, forKey: "onboardingCompleted") } }

    private init() {
        d.register(defaults: [
            "protectionEnabled": true,
            "logOnly": false,
            "strictInput": true,
            "navWindowMs": 1300,
            "inputWindowMs": 500,
            "decisionDelayMs": 60,
            "filterMode": FilterMode.protectAllExceptListed.rawValue,
            "listedBundleIDs": [String](),
            "blockAutoFocus": true,
            "hideAutoLaunchedApps": true,
            "instantSwitchBack": true,
            "monitorMediaKeys": true,
            "syncMonitorBrightness": false,
            "showContrastSlider": true,
            "windowSnappingEnabled": true,
            "windowSnapGap": 0,
            "almostMaximizePercent": 90,
            "resizeStepPercent": 10,
            "defaultPopoverTab": "windows",
            "appLanguage": "system",
            "smartGreenButtonEnabled": true,
            "autoQuitOnLastWindowClosed": true,
            "autoQuitExcludedBundleIDs": [String](),
            "clipboardHistoryEnabled": true,
            "clipboardRetentionDays": 0,
            "reverseMouseScroll": true,
            "mouseSideButtonsNav": true,
            "finderCutPaste": true,
            "windowsHomeEnd": true,
            "usbSpeedPeekEnabled": true,
            "powerPeekEnabled": true,
            "pullNewWindows": true,
            "allowCGSSwitchFallback": false,
            "onboardingCompleted": false,
        ])
        protectionEnabled = d.bool(forKey: "protectionEnabled")
        logOnly = d.bool(forKey: "logOnly")
        strictInput = d.bool(forKey: "strictInput")
        navWindowMs = d.integer(forKey: "navWindowMs")
        inputWindowMs = d.integer(forKey: "inputWindowMs")
        decisionDelayMs = d.integer(forKey: "decisionDelayMs")
        filterMode = FilterMode(rawValue: d.string(forKey: "filterMode") ?? "") ?? .protectAllExceptListed
        listedBundleIDs = d.stringArray(forKey: "listedBundleIDs") ?? []
        blockAutoFocus = d.bool(forKey: "blockAutoFocus")
        hideAutoLaunchedApps = d.bool(forKey: "hideAutoLaunchedApps")
        instantSwitchBack = d.bool(forKey: "instantSwitchBack")
        monitorMediaKeys = d.bool(forKey: "monitorMediaKeys")
        syncMonitorBrightness = d.bool(forKey: "syncMonitorBrightness")
        showContrastSlider = d.bool(forKey: "showContrastSlider")
        windowSnappingEnabled = d.bool(forKey: "windowSnappingEnabled")
        windowSnapGap = d.integer(forKey: "windowSnapGap")
        almostMaximizePercent = d.integer(forKey: "almostMaximizePercent")
        resizeStepPercent = d.integer(forKey: "resizeStepPercent")
        defaultPopoverTab = d.string(forKey: "defaultPopoverTab") ?? "windows"
        appLanguage = d.string(forKey: "appLanguage") ?? "system"
        smartGreenButtonEnabled = d.bool(forKey: "smartGreenButtonEnabled")
        autoQuitOnLastWindowClosed = d.bool(forKey: "autoQuitOnLastWindowClosed")
        autoQuitExcludedBundleIDs = d.stringArray(forKey: "autoQuitExcludedBundleIDs") ?? []
        clipboardHistoryEnabled = d.bool(forKey: "clipboardHistoryEnabled")
        clipboardRetentionDays = d.integer(forKey: "clipboardRetentionDays")
        reverseMouseScroll = d.bool(forKey: "reverseMouseScroll")
        mouseSideButtonsNav = d.bool(forKey: "mouseSideButtonsNav")
        finderCutPaste = d.bool(forKey: "finderCutPaste")
        windowsHomeEnd = d.bool(forKey: "windowsHomeEnd")
        usbSpeedPeekEnabled = d.bool(forKey: "usbSpeedPeekEnabled")
        powerPeekEnabled = d.bool(forKey: "powerPeekEnabled")
        pullNewWindows = d.bool(forKey: "pullNewWindows")
        allowCGSSwitchFallback = d.bool(forKey: "allowCGSSwitchFallback")
        onboardingCompleted = d.bool(forKey: "onboardingCompleted")
    }

    var navWindow: TimeInterval { TimeInterval(navWindowMs) / 1000 }
    var inputWindow: TimeInterval { TimeInterval(inputWindowMs) / 1000 }
    var decisionDelay: TimeInterval { TimeInterval(decisionDelayMs) / 1000 }

    /// Should a Space switch caused by this app be undone?
    func isProtected(against bundleID: String?) -> Bool {
        if bundleID == Bundle.main.bundleIdentifier { return false }
        let listed = bundleID.map { listedBundleIDs.contains($0) } ?? false
        switch filterMode {
        case .protectAllExceptListed: return !listed
        case .protectOnlyListed: return listed
        }
    }

    func addListed(_ bundleID: String) {
        if !listedBundleIDs.contains(bundleID) { listedBundleIDs.append(bundleID) }
    }

    func addAutoQuitExcluded(_ bundleID: String) {
        if !autoQuitExcludedBundleIDs.contains(bundleID) { autoQuitExcludedBundleIDs.append(bundleID) }
    }
}
