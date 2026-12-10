import AppKit
import ApplicationServices
import SwiftUI

enum SnapAction: String, CaseIterable, Identifiable {
    // Halves
    case leftHalf
    case rightHalf
    case centerHalf
    case topHalf
    case bottomHalf
    // Quarters
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    // Thirds
    case firstThird
    case centerThird
    case lastThird
    case firstTwoThirds
    case lastTwoThirds
    // Size & Position
    case maximize
    case almostMaximize
    case maximizeHeight
    case makeSmaller
    case makeLarger
    case center
    case restore
    // Displays
    case nextDisplay
    case previousDisplay

    var id: String { rawValue }

    var title: String {
        ShortcutActionID(rawValue: rawValue)?.title ?? rawValue
    }

    var shortcutHint: String {
        ShortcutStore.shared.display(for: self)
    }

    var symbol: String {
        switch self {
        case .leftHalf:        return "rectangle.lefthalf.filled"
        case .rightHalf:       return "rectangle.righthalf.filled"
        case .centerHalf:      return "rectangle.center.inset.filled"
        case .topHalf:         return "rectangle.tophalf.filled"
        case .bottomHalf:      return "rectangle.bottomhalf.filled"
        case .topLeft:         return "rectangle.inset.topleft.filled"
        case .topRight:        return "rectangle.inset.topright.filled"
        case .bottomLeft:      return "rectangle.inset.bottomleft.filled"
        case .bottomRight:     return "rectangle.inset.bottomright.filled"
        case .firstThird:      return "rectangle.leadingthird.inset.filled"
        case .centerThird:     return "rectangle.center.inset.filled"
        case .lastThird:       return "rectangle.trailingthird.inset.filled"
        case .firstTwoThirds:  return "rectangle.leftthird.inset.filled"
        case .lastTwoThirds:   return "rectangle.rightthird.inset.filled"
        case .maximize:        return "rectangle.inset.filled"
        case .almostMaximize:  return "macwindow"
        case .maximizeHeight:  return "arrow.up.and.down.square"
        case .makeSmaller:     return "minus.square"
        case .makeLarger:      return "plus.square"
        case .center:          return "align.horizontal.center"
        case .restore:         return "arrow.uturn.backward.square"
        case .nextDisplay:     return "arrow.right.to.line.compact"
        case .previousDisplay: return "arrow.left.to.line.compact"
        }
    }
}

/// Translucent non-activating overlay shown while dragging a window to a screen edge/corner.
final class SnapPreviewOverlay {
    static let shared = SnapPreviewOverlay()
    private var panel: NSPanel?
    private var currentRect: CGRect = .zero

    func show(appKitRect: CGRect) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let insetRect = appKitRect.insetBy(dx: 4, dy: 4)
            if self.panel == nil {
                let p = NSPanel(contentRect: insetRect,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
                p.isOpaque = false
                p.backgroundColor = .clear
                p.level = .floating
                p.hasShadow = false
                p.ignoresMouseEvents = true
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
                let host = NSHostingView(rootView: SnapOverlayView())
                host.autoresizingMask = [.width, .height]
                p.contentView = host
                self.panel = p
            }
            guard let panel = self.panel else { return }
            if !panel.isVisible {
                panel.setFrame(insetRect, display: true)
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    panel.animator().alphaValue = 1
                }
            } else if self.currentRect != insetRect {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(insetRect, display: true)
                }
            }
            self.currentRect = insetRect
        }
    }

    func hide() {
        DispatchQueue.main.async { [weak self] in
            guard let panel = self?.panel, panel.isVisible else { return }
            self?.currentRect = .zero
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.1
                panel.animator().alphaValue = 0
            } completionHandler: {
                panel.orderOut(nil)
            }
        }
    }
}

private struct SnapOverlayView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let strong = contrast == .increased
        shape
            .fill(UIStyle.accent.opacity(reduceTransparency || strong ? 0.34 : 0.18))
            .overlay(shape.strokeBorder(ReadableTint(UIStyle.accent).opacity(strong ? 1 : 0.75), lineWidth: strong ? 3 : 2))
            .background {
                // The blurred backdrop is decoration; without transparency the tinted fill and edge carry it.
                if !reduceTransparency { shape.fill(.ultraThinMaterial.opacity(0.55)) }
            }
    }
}

/// Rectangle / Magnet–style window snapping engine using macOS Accessibility API.
final class WindowSnapper {
    static let shared = WindowSnapper()

    /// Previous frame per window (keyed by CGWindowID) for Restore / Maximize toggle.
    private var savedFrames: [CGWindowID: CGRect] = [:]
    /// Last active non-Kalmor app so popover snap buttons act on the window you were just using.
    private(set) var lastTargetPID: pid_t?

    func noteFrontmostApp(_ app: NSRunningApplication?) {
        guard let app, app.activationPolicy == .regular, app.processIdentifier != getpid() else { return }
        lastTargetPID = app.processIdentifier
    }

    /// Snap the frontmost (or last active) window using `action`.
    @discardableResult
    func snapFrontmostWindow(_ action: SnapAction, gap: CGFloat = 0, onScreen preferredScreen: NSScreen? = nil) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let (win, wid) = focusedWindow() else {
            Log.windows.debug("snap \(action.rawValue, privacy: .public): no focused window")
            return false
        }
        return snap(window: win, windowID: wid, action: action, gap: gap, onScreen: preferredScreen)
    }

    /// Toggle Maximize ↔ Restore for the frontmost window (used by Smart Green Button).
    @discardableResult
    func toggleMaximizeFrontmost(gap: CGFloat = 0) -> Bool {
        guard AXIsProcessTrusted(), let (win, wid) = focusedWindow(), let current = axFrame(of: win) else { return false }
        let screen = screenContaining(axRect: current) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return false }
        let maxRect = targetAXRect(for: .maximize, on: screen, gap: gap)
        let isAlreadyMaximized = abs(current.width - maxRect.width) <= 18 && abs(current.height - maxRect.height) <= 18
        if isAlreadyMaximized, let saved = savedFrames[wid] {
            applyAXFrame(saved, to: win)
            savedFrames.removeValue(forKey: wid)
            Log.windows.info("smart green button restored window #\(wid)")
            return true
        } else {
            savedFrames[wid] = current
            applyAXFrame(maxRect, to: win)
            Log.windows.info("smart green button maximized window #\(wid)")
            return true
        }
    }

    /// Snap a specific AX window element.
    @discardableResult
    func snap(window: AXUIElement, windowID: CGWindowID?, action: SnapAction,
              gap: CGFloat = 0, onScreen preferredScreen: NSScreen? = nil) -> Bool {
        guard let current = axFrame(of: window) else { return false }

        if action == .restore {
            if let wid = windowID, let saved = savedFrames.removeValue(forKey: wid) {
                applyAXFrame(saved, to: window)
                Log.windows.info("restored window #\(wid)")
                return true
            }
            return false
        }

        if action == .nextDisplay || action == .previousDisplay {
            let screens = NSScreen.screens
            guard screens.count > 1,
                  let curScreen = screenContaining(axRect: current) ?? NSScreen.main,
                  let idx = screens.firstIndex(of: curScreen) else { return false }
            let nextIdx = action == .nextDisplay
                ? (idx + 1) % screens.count
                : (idx - 1 + screens.count) % screens.count
            let targetScreen = screens[nextIdx]
            let destVF = targetScreen.visibleFrame
            let w = min(current.width, destVF.width - gap * 2)
            let h = min(current.height, destVF.height - gap * 2)
            let appKitRect = CGRect(x: destVF.midX - w / 2, y: destVF.midY - h / 2, width: w, height: h)
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            let axRect = CGRect(x: round(appKitRect.minX), y: round(primaryHeight - appKitRect.maxY),
                                width: round(w), height: round(h))
            applyAXFrame(axRect, to: window)
            Log.windows.info("moved window to '\(targetScreen.localizedName, privacy: .public)'")
            return true
        }

        if action == .makeSmaller || action == .makeLarger || action == .maximizeHeight {
            let screen = preferredScreen ?? screenContaining(axRect: current) ?? NSScreen.main ?? NSScreen.screens.first
            guard let screen else { return false }
            if let wid = windowID, savedFrames[wid] == nil { savedFrames[wid] = current }
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            let vf = screen.visibleFrame
            let axVF = CGRect(x: vf.minX, y: primaryHeight - vf.maxY, width: vf.width, height: vf.height)

            let target: CGRect
            if action == .maximizeHeight {
                target = CGRect(x: current.minX, y: axVF.minY + gap, width: current.width, height: axVF.height - gap * 2)
            } else {
                let step = CGFloat(Settings.shared.resizeStepPercent) / 100.0
                let dw = round(axVF.width * step) * (action == .makeLarger ? 1 : -1)
                let dh = round(axVF.height * step) * (action == .makeLarger ? 1 : -1)
                let newW = max(320, min(axVF.width - gap * 2, current.width + dw))
                let newH = max(240, min(axVF.height - gap * 2, current.height + dh))
                let newX = max(axVF.minX + gap, min(axVF.maxX - gap - newW, current.midX - newW / 2))
                let newY = max(axVF.minY + gap, min(axVF.maxY - gap - newH, current.midY - newH / 2))
                target = CGRect(x: round(newX), y: round(newY), width: round(newW), height: round(newH))
            }
            applyAXFrame(target, to: window)
            Log.windows.info("resized window (\(action.rawValue, privacy: .public))")
            return true
        }

        let screen = preferredScreen ?? screenContaining(axRect: current) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return false }

        if let wid = windowID, savedFrames[wid] == nil {
            savedFrames[wid] = current
        }

        let target = targetAXRect(for: action, on: screen, gap: gap)
        applyAXFrame(target, to: window)
        Log.windows.info("snapped window to \(action.rawValue, privacy: .public) on '\(screen.localizedName, privacy: .public)'")
        return true
    }

    /// Compute the AppKit-coordinate target frame (bottom-left origin) for preview overlay & snapping.
    func targetAppKitRect(for action: SnapAction, on screen: NSScreen, gap: CGFloat = 0) -> CGRect {
        let vf = screen.visibleFrame
        let g = max(0, gap)
        let halfW = (vf.width - g * 3) / 2
        let halfH = (vf.height - g * 3) / 2
        let thirdW = (vf.width - g * 4) / 3

        switch action {
        case .leftHalf:
            return CGRect(x: vf.minX + g, y: vf.minY + g, width: halfW, height: vf.height - g * 2)
        case .rightHalf:
            return CGRect(x: vf.minX + g * 2 + halfW, y: vf.minY + g, width: halfW, height: vf.height - g * 2)
        case .centerHalf:
            return CGRect(x: vf.midX - halfW / 2, y: vf.minY + g, width: halfW, height: vf.height - g * 2)
        case .topHalf:
            return CGRect(x: vf.minX + g, y: vf.minY + g * 2 + halfH, width: vf.width - g * 2, height: halfH)
        case .bottomHalf:
            return CGRect(x: vf.minX + g, y: vf.minY + g, width: vf.width - g * 2, height: halfH)
        case .maximize:
            return CGRect(x: vf.minX + g, y: vf.minY + g, width: vf.width - g * 2, height: vf.height - g * 2)
        case .almostMaximize:
            let pct = CGFloat(Settings.shared.almostMaximizePercent) / 100.0
            let w = round(vf.width * pct)
            let h = round(vf.height * pct)
            return CGRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h)
        case .center:
            let w = round(vf.width * 0.72)
            let h = round(vf.height * 0.80)
            return CGRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h)
        case .topLeft:
            return CGRect(x: vf.minX + g, y: vf.minY + g * 2 + halfH, width: halfW, height: halfH)
        case .topRight:
            return CGRect(x: vf.minX + g * 2 + halfW, y: vf.minY + g * 2 + halfH, width: halfW, height: halfH)
        case .bottomLeft:
            return CGRect(x: vf.minX + g, y: vf.minY + g, width: halfW, height: halfH)
        case .bottomRight:
            return CGRect(x: vf.minX + g * 2 + halfW, y: vf.minY + g, width: halfW, height: halfH)
        case .firstThird:
            return CGRect(x: vf.minX + g, y: vf.minY + g, width: thirdW, height: vf.height - g * 2)
        case .centerThird:
            return CGRect(x: vf.minX + g * 2 + thirdW, y: vf.minY + g, width: thirdW, height: vf.height - g * 2)
        case .lastThird:
            return CGRect(x: vf.minX + g * 3 + thirdW * 2, y: vf.minY + g, width: thirdW, height: vf.height - g * 2)
        case .firstTwoThirds:
            return CGRect(x: vf.minX + g, y: vf.minY + g, width: thirdW * 2 + g, height: vf.height - g * 2)
        case .lastTwoThirds:
            return CGRect(x: vf.minX + g * 2 + thirdW, y: vf.minY + g, width: thirdW * 2 + g, height: vf.height - g * 2)
        case .maximizeHeight, .makeSmaller, .makeLarger, .nextDisplay, .previousDisplay, .restore:
            return vf
        }
    }

    /// Convert AppKit rect (bottom-left origin) → Accessibility rect (top-left origin of primary display).
    func targetAXRect(for action: SnapAction, on screen: NSScreen, gap: CGFloat = 0) -> CGRect {
        let appKit = targetAppKitRect(for: action, on: screen, gap: gap)
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let axY = primaryHeight - appKit.maxY
        return CGRect(x: round(appKit.minX), y: round(axY), width: round(appKit.width), height: round(appKit.height))
    }

    /// Detect which snap zone (if any) a global CGEvent cursor point (top-left origin) hits during drag.
    func snapZone(at cgPoint: CGPoint) -> (action: SnapAction, screen: NSScreen)? {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let appKitPoint = CGPoint(x: cgPoint.x, y: primaryHeight - cgPoint.y)

        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(appKitPoint) }) else { return nil }
        let f = screen.frame
        let vf = screen.visibleFrame

        let edge: CGFloat = 14
        let corner: CGFloat = 110

        let nearLeft   = appKitPoint.x <= f.minX + edge
        let nearRight  = appKitPoint.x >= f.maxX - edge
        let nearTop    = appKitPoint.y >= vf.maxY - edge
        let nearBottom = appKitPoint.y <= vf.minY + edge

        if nearLeft {
            if appKitPoint.y >= vf.maxY - corner { return (.topLeft, screen) }
            if appKitPoint.y <= vf.minY + corner { return (.bottomLeft, screen) }
            return (.leftHalf, screen)
        }
        if nearRight {
            if appKitPoint.y >= vf.maxY - corner { return (.topRight, screen) }
            if appKitPoint.y <= vf.minY + corner { return (.bottomRight, screen) }
            return (.rightHalf, screen)
        }
        if nearTop {
            if appKitPoint.x <= f.minX + corner { return (.topLeft, screen) }
            if appKitPoint.x >= f.maxX - corner { return (.topRight, screen) }
            return (.maximize, screen)
        }
        if nearBottom {
            if appKitPoint.x <= f.minX + corner { return (.bottomLeft, screen) }
            if appKitPoint.x >= f.maxX - corner { return (.bottomRight, screen) }
            return (.bottomHalf, screen)
        }
        return nil
    }

    // MARK: - AX Helpers

    func focusedWindow() -> (AXUIElement, CGWindowID)? {
        let front = NSWorkspace.shared.frontmostApplication
        let pid: pid_t?
        if let front, front.processIdentifier != getpid(), front.activationPolicy == .regular {
            pid = front.processIdentifier
        } else {
            pid = lastTargetPID
        }
        guard let pid else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) != .success || winRef == nil {
            AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &winRef)
        }
        guard let ref = winRef else { return nil }
        let win = ref as! AXUIElement
        let wid = CGSPrivate.shared.windowID(of: win) ?? 0
        return (win, wid)
    }

    func axFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    /// Classic 3-step AX move (Position → Size → Position) for apps that clamp size before move.
    private func applyAXFrame(_ rect: CGRect, to window: AXUIElement) {
        var pos = rect.origin
        var size = rect.size
        if let p = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        }
        if let s = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        }
        if let p = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        }
    }

    private func screenContaining(axRect: CGRect) -> NSScreen? {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let center = CGPoint(x: axRect.midX, y: primaryHeight - axRect.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
    }
}
