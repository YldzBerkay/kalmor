import AppKit
import Combine
import SwiftUI

/// Menu-bar icon that opens a modern Control Center–style SwiftUI `NSPopover`.
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let controller: ProtectionController
    private let monitorManager: MonitorManager
    private let settings: Settings
    private let showOnboarding: () -> Void
    private let showApps: () -> Void
    private var cancellables = Set<AnyCancellable>()
    private var outsideClickMonitor: Any?

    init(controller: ProtectionController, monitorManager: MonitorManager, settings: Settings,
         showOnboarding: @escaping () -> Void, showApps: @escaping () -> Void) {
        self.controller = controller
        self.monitorManager = monitorManager
        self.settings = settings
        self.showOnboarding = showOnboarding
        self.showApps = showApps
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Refresh the menu bar icon whenever protection state changes.
        settings.objectWillChange.merge(with: controller.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateIcon() } }
            .store(in: &cancellables)
        updateIcon()
    }

    func updateIcon() {
        let symbol: String
        let tip: String
        if !settings.protectionEnabled {
            symbol = "rectangle.stack"; tip = L10n.t("Kalmor: Koruma kapalı", en: "Kalmor: Protection off")
        } else if controller.isPaused {
            symbol = "pause.rectangle"; tip = L10n.t("Kalmor: Duraklatıldı", en: "Kalmor: Paused")
        } else if !Permissions.allGranted {
            symbol = "exclamationmark.triangle"; tip = L10n.t("Kalmor: İzin gerekiyor", en: "Kalmor: Permission needed")
        } else if settings.logOnly {
            symbol = "eye"; tip = L10n.t("Kalmor: Sadece kayıt", en: "Kalmor: Log only")
        } else {
            symbol = "lock.rectangle.stack"; tip = L10n.t("Kalmor: Koruma aktif", en: "Kalmor: Protection active")
        }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        statusItem.button?.toolTip = tip
    }

    @objc private func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        if popover.contentViewController == nil {
            let hosting = NSHostingController(
                rootView: MenuBarPopoverView(
                    controller: controller,
                    monitorManager: monitorManager,
                    settings: settings,
                    onOpenSettings: showApps,
                    onOpenSetup: showOnboarding,
                    onClose: { [weak self] in self?.closePopover() }
                )
            )
            // Report the SwiftUI layout size to the popover up front; otherwise AppKit can guess a
            // taller size on first show and flip the popover above the menu bar, off the screen.
            hosting.sizingOptions = [.preferredContentSize]
            popover.contentViewController = hosting
            popover.contentSize = hosting.view.fittingSize
        }
        monitorManager.syncNativeReadings()
        BatteryMonitor.shared.refresh(notifyChange: false)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        installOutsideClickMonitor()
    }

    private func closePopover() {
        popover.performClose(nil)
        removeOutsideClickMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
        // Release the SwiftUI hosting tree while closed so zero timers/subscriptions run in the background.
        popover.contentViewController = nil
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if self?.popover.isShown == true {
                self?.closePopover()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let m = outsideClickMonitor {
            NSEvent.removeMonitor(m)
            outsideClickMonitor = nil
        }
    }
}
