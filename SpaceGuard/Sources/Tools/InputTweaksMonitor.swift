import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

/// Daily-driver macOS input fixes in one lightweight CGEventTap:
/// 1. Reverse external mouse wheel scroll ONLY (leaves Apple Trackpad natural scroll untouched!)
/// 2. External mouse side buttons (Button 3 / 4) → Back (`⌘[`) / Forward (`⌘]`)
/// 3. Finder Windows-style `⌘X` → `⌘V` Cut & Paste (auto-converts to `⌘C` then `⌘⌥V` Move!)
/// 4. Windows-style `Home` / `End` keys (line start/end, with Shift selection; skips terminals)
final class InputTweaksMonitor {
    private let settings: Settings
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private var finderCutPending = false
    private var finderCutPasteboardCount = 0

    private static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
    ]

    var isRunning: Bool { tap != nil }

    init(settings: Settings) {
        self.settings = settings
    }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }

        var mask: CGEventMask = 0
        for t: CGEventType in [.scrollWheel, .otherMouseDown, .keyDown] {
            mask |= CGEventMask(1) << CGEventMask(t.rawValue)
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: inputTweaksCallback,
                                          userInfo: refcon) else {
            Log.tools.error("InputTweaksMonitor tap creation failed")
            return false
        }
        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        Log.tools.info("InputTweaksMonitor started")
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        tap = nil; runLoopSource = nil
    }

    /// Returns `true` if event was consumed (replaced by a synthetic event), `false` to pass through (possibly modified).
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if event.getIntegerValueField(.eventSourceUserData) == UserInputMonitor.syntheticMarker {
            return false
        }

        switch type {
        case .scrollWheel:
            handleScrollWheel(event)
            return false
        case .otherMouseDown:
            return handleOtherMouseDown(event)
        case .keyDown:
            return handleKeyDown(event)
        default:
            return false
        }
    }

    // MARK: - 1. Reverse External Mouse Wheel Only (Trackpad untouched)

    private func handleScrollWheel(_ event: CGEvent) {
        guard settings.reverseMouseScroll else { return }
        // 0 = discrete mouse scroll wheel, 1 = continuous (Apple Trackpad / Magic Mouse)
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        guard isContinuous == 0 else { return }

        let d1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let p1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let f1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)

        if d1 != 0 { event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -d1) }
        if p1 != 0 { event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -p1) }
        if f1 != 0 { event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -f1) }
    }

    // MARK: - 2. External Mouse Side Buttons (Back / Forward)

    private func handleOtherMouseDown(_ event: CGEvent) -> Bool {
        guard settings.mouseSideButtonsNav else { return false }
        let btn = event.getIntegerValueField(.mouseEventButtonNumber)
        if btn == 3 { // Back
            postKey(CGKeyCode(kVK_ANSI_LeftBracket), flags: .maskCommand)
            return true
        }
        if btn == 4 { // Forward
            postKey(CGKeyCode(kVK_ANSI_RightBracket), flags: .maskCommand)
            return true
        }
        return false
    }

    // MARK: - 3. Finder ⌘X → ⌘V Cut-Paste & 4. Windows Home / End

    private func handleKeyDown(_ event: CGEvent) -> Bool {
        guard !ShortcutStore.shared.isRecording else { return false }
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let mods = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])

        // Finder Cut & Paste (⌘X → ⌘C + flag; ⌘V → ⌘⌥V Move)
        if settings.finderCutPaste,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
            if mods == .maskCommand && keyCode == CGKeyCode(kVK_ANSI_X) {
                if !isEditingTextInFrontApp() {
                    finderCutPending = true
                    postKey(CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                        self?.finderCutPasteboardCount = NSPasteboard.general.changeCount
                    }
                    Log.tools.debug("Finder ⌘X → marked cut & copied")
                    return true
                }
            } else if mods == .maskCommand && keyCode == CGKeyCode(kVK_ANSI_C) {
                finderCutPending = false
            } else if keyCode == CGKeyCode(kVK_Escape) {
                finderCutPending = false
            } else if mods == .maskCommand && keyCode == CGKeyCode(kVK_ANSI_V), finderCutPending {
                if !isEditingTextInFrontApp() {
                    let currentCC = NSPasteboard.general.changeCount
                    finderCutPending = false
                    if finderCutPasteboardCount == 0 || currentCC == finderCutPasteboardCount {
                        postKey(CGKeyCode(kVK_ANSI_V), flags: [.maskCommand, .maskAlternate])
                        Log.tools.debug("Finder ⌘V → moved cut items (⌘⌥V)")
                        return true
                    }
                }
            }
        }

        // Windows-style Home / End (line start/end instead of document top/bottom)
        if settings.windowsHomeEnd, (keyCode == CGKeyCode(kVK_Home) || keyCode == CGKeyCode(kVK_End)) {
            if let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
               Self.terminalBundleIDs.contains(bid) {
                return false
            }
            let isHome = (keyCode == CGKeyCode(kVK_Home))
            if mods == [] {
                postKey(CGKeyCode(isHome ? kVK_LeftArrow : kVK_RightArrow), flags: .maskCommand)
                return true
            } else if mods == .maskShift {
                postKey(CGKeyCode(isHome ? kVK_LeftArrow : kVK_RightArrow), flags: [.maskCommand, .maskShift])
                return true
            } else if mods == .maskControl {
                postKey(CGKeyCode(isHome ? kVK_UpArrow : kVK_DownArrow), flags: .maskCommand)
                return true
            } else if mods == [.maskControl, .maskShift] {
                postKey(CGKeyCode(isHome ? kVK_UpArrow : kVK_DownArrow), flags: [.maskCommand, .maskShift])
                return true
            }
        }

        return false
    }

    private func isEditingTextInFrontApp() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var elemRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &elemRef) == .success,
              let elem = elemRef else { return false }
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem as! AXUIElement, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String else { return false }
        return role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String) || role == (kAXComboBoxRole as String)
    }

    private func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else { return }
        for e in [down, up] {
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: UserInputMonitor.syntheticMarker)
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

private func inputTweaksCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        let monitor = Unmanaged<InputTweaksMonitor>.fromOpaque(refcon).takeUnretainedValue()
        if monitor.handle(type: type, event: event) {
            return nil // consumed
        }
    }
    return Unmanaged.passUnretained(event)
}
