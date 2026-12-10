import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = Settings.shared
    private lazy var controller = ProtectionController(settings: settings)
    private let monitorManager = MonitorManager()
    private lazy var mediaKeys = MediaKeyMonitor(manager: monitorManager, settings: settings)
    private lazy var snapMonitor = SnapEventMonitor(settings: settings, monitorManager: monitorManager)
    private lazy var autoQuit = AutoQuitManager(settings: settings)
    private lazy var inputTweaks = InputTweaksMonitor(settings: settings)
    private var statusItem: StatusItemController?
    private var pauseHotKey: GlobalHotKey?
    private var onboarding: WindowPresenter?
    private var appList: WindowPresenter?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Bound all AX IPC calls process-wide to 1.0 s instead of Apple's 6 s default.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        Log.app.info("Kalmor \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?", privacy: .public) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString, privacy: .public)")
        Permissions.logStatus()

        guard CGSPrivate.shared.isCoreHealthy else {
            let alert = NSAlert()
            alert.messageText = "Kalmor can’t read Spaces on this macOS version"
            alert.informativeText = "The private CoreGraphics Space API is unavailable. Check Diagnostics in the menu and the logs."
            alert.runModal()
            return
        }

        controller.start()
        monitorManager.start()
        mediaKeys.start()
        snapMonitor.start()
        autoQuit.start()
        inputTweaks.start()
        ClipboardManager.shared.start()
        BatteryMonitor.shared.start()
        USBMonitor.shared.start()
        ReminderManager.shared.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            UpdateChecker.shared.checkSilentlyIfNeeded()
        }

        onboarding = WindowPresenter(title: L10n.t("Kalmor — Kurulum", en: "Kalmor — Setup")) { [unowned self] in
            AnyView(OnboardingView(controller: controller) { [weak self] in
                self?.settings.onboardingCompleted = true
                self?.onboarding?.close()
                self?.controller.startInputMonitor()
                self?.controller.restartPullManager()
                self?.mediaKeys.start()
                self?.snapMonitor.start()
                self?.autoQuit.start()
                self?.inputTweaks.start()
                self?.statusItem?.updateIcon()
            })
        }
        appList = WindowPresenter(title: L10n.t("Kalmor — Özelleştir & Ayarlar", en: "Kalmor — Settings & Customize")) { [unowned self] in
            AnyView(AppListView(settings: settings))
        }

        statusItem = StatusItemController(controller: controller, monitorManager: monitorManager, settings: settings,
                                          showOnboarding: { [weak self] in self?.onboarding?.show() },
                                          showApps: { [weak self] in self?.appList?.show() })

        pauseHotKey = GlobalHotKey { [weak self] in
            guard let self else { return }
            if self.controller.isPaused { self.controller.resume() } else { self.controller.pause(for: 30) }
            self.statusItem?.updateIcon()
        }

        let shortcuts = controller.switcher.status(for: controller.watcher.current)
        if !Permissions.allGranted || !settings.onboardingCompleted || !shortcuts.allGood {
            onboarding?.show()
        }
    }
}
