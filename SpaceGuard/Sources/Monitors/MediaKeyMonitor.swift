import AppKit
import CoreGraphics

/// Intercepts macOS brightness (F1/F2) and volume (F10/F11/F12) media keys (`NX_SYSDEFINED`)
/// when the active display is an external monitor (or when Sync Brightness is enabled).
/// Built-in display keys pass straight through to macOS unless Sync Brightness is active.
final class MediaKeyMonitor {
    private let manager: MonitorManager
    private let settings: Settings
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private static let nxSysDefined: UInt32 = 14
    private static let keySoundUp: Int32 = 0
    private static let keySoundDown: Int32 = 1
    private static let keyBrightnessUp: Int32 = 2
    private static let keyBrightnessDown: Int32 = 3
    private static let keyMute: Int32 = 7

    var isRunning: Bool { tap != nil }

    init(manager: MonitorManager, settings: Settings) {
        self.manager = manager
        self.settings = settings
    }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }

        let mask: CGEventMask = CGEventMask(1) << CGEventMask(Self.nxSysDefined)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: mediaKeyCallback,
                                          userInfo: refcon) else {
            Log.monitors.error("MediaKeyMonitor tap creation failed")
            return false
        }
        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        Log.monitors.info("MediaKeyMonitor started")
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        tap = nil; runLoopSource = nil
    }

    /// Returns `true` if the media key event was consumed by SpaceGuard, `false` to pass through to macOS.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard settings.monitorMediaKeys else { return false }
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .systemDefined, nsEvent.subtype.rawValue == 8 else {
            return false
        }

        let data1 = nsEvent.data1
        let keyCode = Int32((data1 & 0xFFFF_0000) >> 16)
        let keyFlags = data1 & 0x0000_FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isKeyDown = (keyState == 0x0A)
        guard isKeyDown else {
            // If we'd consume keyDown for this key, also consume keyUp so macOS doesn't act on it.
            return shouldConsume(keyCode: keyCode) != nil
        }

        guard let target = shouldConsume(keyCode: keyCode) else { return false }

        // Fine step when Shift+Option are held (matches macOS quarter-step behavior).
        let flags = event.flags
        let fine = flags.contains(.maskShift) && flags.contains(.maskAlternate)
        let step = fine ? (1.0 / 64.0) : (1.0 / 16.0)

        switch keyCode {
        case Self.keyBrightnessUp:
            let v = manager.stepBrightness(delta: step, for: target, syncOthers: settings.syncMonitorBrightness)
            MonitorOSD.shared.show(symbol: "sun.max.fill", title: target.name, value: v, on: target.id)
            return true
        case Self.keyBrightnessDown:
            let v = manager.stepBrightness(delta: -step, for: target, syncOthers: settings.syncMonitorBrightness)
            MonitorOSD.shared.show(symbol: "sun.min.fill", title: target.name, value: v, on: target.id)
            return true
        case Self.keySoundUp:
            let v = manager.stepVolume(delta: step, for: target)
            MonitorOSD.shared.show(symbol: "speaker.wave.3.fill", title: target.name, value: v, on: target.id)
            return true
        case Self.keySoundDown:
            let v = manager.stepVolume(delta: -step, for: target)
            MonitorOSD.shared.show(symbol: "speaker.wave.1.fill", title: target.name, value: v, on: target.id)
            return true
        case Self.keyMute:
            let muted = manager.toggleMute(for: target)
            MonitorOSD.shared.show(symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   title: target.name, value: muted ? 0 : target.volume, on: target.id)
            return true
        default:
            return false
        }
    }

    private func shouldConsume(keyCode: Int32) -> ManagedDisplay? {
        guard let target = manager.displayUnderCursor() else { return nil }
        switch keyCode {
        case Self.keyBrightnessUp, Self.keyBrightnessDown:
            // Intercept if the active display is external, OR if user turned on Sync Brightness with an external display attached.
            if target.controlMode != .native { return target }
            if settings.syncMonitorBrightness && manager.hasExternalDisplay { return target }
            return nil
        case Self.keySoundUp, Self.keySoundDown, Self.keyMute:
            // Only intercept volume keys when the display under cursor is an external DDC monitor with speakers.
            return (target.controlMode == .ddc && target.supportsVolume) ? target : nil
        default:
            return nil
        }
    }
}

private func mediaKeyCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        let monitor = Unmanaged<MediaKeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
        if monitor.handle(type: type, event: event) {
            return nil // consumed
        }
    }
    return Unmanaged.passUnretained(event)
}
