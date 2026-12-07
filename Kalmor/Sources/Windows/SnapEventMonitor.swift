import AppKit
import ApplicationServices
import CoreGraphics

/// Handles:
/// 1. Rectangle / Magnet keyboard shortcuts (`⌃⌥` + arrows / Return / C / U,I,J,K / D,E,F / Delete)
/// 2. Windows-style Drag-to-Edge Snapping with translucent preview overlay
/// 3. Smart Green Button (clicking the green traffic light maximizes instead of entering a Fullscreen Space)
final class SnapEventMonitor {
    private let settings: Settings
    private let monitorManager: MonitorManager
    private let snapper = WindowSnapper.shared

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var wsObserver: NSObjectProtocol?

    // Drag-to-edge state
    private var mouseDownActive = false
    private var draggedWindow: AXUIElement?
    private var draggedWindowID: CGWindowID?
    private var dragStartOrigin: CGPoint?
    private var isDraggingWindow = false
    private var lastDragCheck: TimeInterval = 0
    private var activeZone: (action: SnapAction, screen: NSScreen)?

    // Cached top-left rect of frontmost window for 0.001 ms fast-path on Smart Green Button
    private var cachedTrafficLightRect: CGRect?

    var isRunning: Bool { tap != nil }

    init(settings: Settings, monitorManager: MonitorManager) {
        self.settings = settings
        self.monitorManager = monitorManager
    }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }

        wsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.snapper.noteFrontmostApp(app)
            self?.refreshTrafficLightCache()
        }
        snapper.noteFrontmostApp(NSWorkspace.shared.frontmostApplication)
        refreshTrafficLightCache()

        var mask: CGEventMask = 0
        for t: CGEventType in [.keyDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            mask |= CGEventMask(1) << CGEventMask(t.rawValue)
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: snapTapCallback,
                                          userInfo: refcon) else {
            Log.windows.error("SnapEventMonitor tap creation failed")
            return false
        }
        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        Log.windows.info("SnapEventMonitor started")
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        if let wsObserver { NSWorkspace.shared.notificationCenter.removeObserver(wsObserver) }
        tap = nil; runLoopSource = nil; wsObserver = nil
        SnapPreviewOverlay.shared.hide()
    }

    /// Returns `true` if the event was consumed.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if event.getIntegerValueField(.eventSourceUserData) == UserInputMonitor.syntheticMarker {
            return false
        }

        switch type {
        case .keyDown:
            return handleKeyDown(event)
        case .leftMouseDown:
            return handleMouseDown(event)
        case .leftMouseDragged:
            handleMouseDragged(event)
            return false
        case .leftMouseUp:
            handleMouseUp()
            return false
        default:
            return false
        }
    }

    // MARK: - 1. Customizable Keyboard Shortcuts (via ShortcutStore)

    private func handleKeyDown(_ event: CGEvent) -> Bool {
        guard !ShortcutStore.shared.isRecording else { return false }
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        guard let matched = ShortcutStore.shared.match(keyCode: keyCode, flags: event.flags) else {
            return false
        }

        switch matched {
        case .brightnessUp:
            DispatchQueue.main.async { [weak self] in
                guard let self, let target = self.monitorManager.displayUnderCursor() else { return }
                let v = self.monitorManager.stepBrightness(delta: 1.0 / 16.0, for: target, syncOthers: self.settings.syncMonitorBrightness)
                MonitorOSD.shared.show(symbol: "sun.max.fill", title: target.name, value: v, on: target.id)
            }
            return true
        case .brightnessDown:
            DispatchQueue.main.async { [weak self] in
                guard let self, let target = self.monitorManager.displayUnderCursor() else { return }
                let v = self.monitorManager.stepBrightness(delta: -1.0 / 16.0, for: target, syncOthers: self.settings.syncMonitorBrightness)
                MonitorOSD.shared.show(symbol: "sun.min.fill", title: target.name, value: v, on: target.id)
            }
            return true
        case .clipboardHistory:
            guard settings.clipboardHistoryEnabled else { return false }
            DispatchQueue.main.async {
                ClipboardPopupController.shared.toggle()
            }
            return true
        default:
            guard settings.windowSnappingEnabled, let snap = matched.snapAction else { return false }
            let gap = CGFloat(settings.windowSnapGap)
            DispatchQueue.main.async { [weak self] in
                self?.snapper.snapFrontmostWindow(snap, gap: gap)
                self?.refreshTrafficLightCache()
            }
            return true
        }
    }

    // MARK: - 2. Smart Green Button + Drag-to-Edge Tracking

    private func handleMouseDown(_ event: CGEvent) -> Bool {
        let point = event.location

        // Smart Green Button: fast-path check against cached traffic-light zone (<0.001 ms).
        if settings.smartGreenButtonEnabled,
           !event.flags.contains(.maskAlternate), // hold ⌥ to still use native Fullscreen
           let tlRect = cachedTrafficLightRect,
           tlRect.contains(point),
           isGreenZoomButton(at: point) {
            let gap = CGFloat(settings.windowSnapGap)
            DispatchQueue.main.async { [weak self] in
                self?.snapper.toggleMaximizeFrontmost(gap: gap)
                self?.refreshTrafficLightCache()
            }
            return true // consume click so macOS doesn't enter Fullscreen Space
        }

        // Start tracking potential window drag asynchronously (zero blocking in CGEventTap).
        mouseDownActive = true
        isDraggingWindow = false
        activeZone = nil
        draggedWindow = nil
        draggedWindowID = nil
        dragStartOrigin = nil

        if settings.windowSnappingEnabled {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.mouseDownActive else { return }
                if let (win, wid) = self.snapper.focusedWindow(),
                   let frame = self.snapper.axFrame(of: win) {
                    self.draggedWindow = win
                    self.draggedWindowID = wid
                    self.dragStartOrigin = frame.origin
                    self.cachedTrafficLightRect = CGRect(x: frame.minX - 6, y: frame.minY - 6, width: 120, height: 48)
                }
            }
        }
        return false
    }

    private func handleMouseDragged(_ event: CGEvent) {
        guard settings.windowSnappingEnabled, mouseDownActive else { return }
        let t = now()
        guard t - lastDragCheck > 0.03 else { return } // throttle to ~33 Hz
        lastDragCheck = t

        let point = event.location
        DispatchQueue.main.async { [weak self] in
            guard let self, self.mouseDownActive,
                  let win = self.draggedWindow,
                  let startOrigin = self.dragStartOrigin else { return }

            if !self.isDraggingWindow {
                guard let current = self.snapper.axFrame(of: win) else { return }
                // Only enter drag-snap mode if the window itself actually moved (not text selection!).
                let moved = hypot(current.origin.x - startOrigin.x, current.origin.y - startOrigin.y)
                guard moved > 6 else { return }
                self.isDraggingWindow = true
            }

            if let zone = self.snapper.snapZone(at: point) {
                self.activeZone = zone
                let previewRect = self.snapper.targetAppKitRect(for: zone.action, on: zone.screen, gap: CGFloat(self.settings.windowSnapGap))
                SnapPreviewOverlay.shared.show(appKitRect: previewRect)
            } else if self.activeZone != nil {
                self.activeZone = nil
                SnapPreviewOverlay.shared.hide()
            }
        }
    }

    private func handleMouseUp() {
        let zone = activeZone
        let win = draggedWindow
        let wid = draggedWindowID
        let wasDragging = isDraggingWindow

        mouseDownActive = false
        isDraggingWindow = false
        activeZone = nil
        draggedWindow = nil
        draggedWindowID = nil
        dragStartOrigin = nil
        SnapPreviewOverlay.shared.hide()

        if wasDragging, let zone, let win {
            let gap = CGFloat(settings.windowSnapGap)
            DispatchQueue.main.async { [weak self] in
                self?.snapper.snap(window: win, windowID: wid, action: zone.action, gap: gap, onScreen: zone.screen)
                self?.refreshTrafficLightCache()
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.refreshTrafficLightCache()
            }
        }
    }

    // MARK: - Helpers

    private func refreshTrafficLightCache() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let (win, _) = self.snapper.focusedWindow(), let f = self.snapper.axFrame(of: win) {
                self.cachedTrafficLightRect = CGRect(x: f.minX - 6, y: f.minY - 6, width: 120, height: 48)
            } else {
                self.cachedTrafficLightRect = nil
            }
        }
    }

    private func isGreenZoomButton(at point: CGPoint) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var elemRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &elemRef) == .success,
              let elem = elemRef else { return false }
        var subroleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXSubroleAttribute as CFString, &subroleRef) == .success,
              let subrole = subroleRef as? String else { return false }
        return subrole == (kAXFullScreenButtonSubrole as String) || subrole == (kAXZoomButtonSubrole as String)
    }
}

private func snapTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                             refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        let monitor = Unmanaged<SnapEventMonitor>.fromOpaque(refcon).takeUnretainedValue()
        if monitor.handle(type: type, event: event) {
            return nil // consumed
        }
    }
    return Unmanaged.passUnretained(event)
}
