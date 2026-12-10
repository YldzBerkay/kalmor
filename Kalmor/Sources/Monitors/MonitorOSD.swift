import AppKit
import SwiftUI

/// Non-activating translucent macOS-style OSD HUD shown when adjusting external monitor
/// brightness or volume with keyboard media keys. Never steals focus or switches Spaces.
final class MonitorOSD {
    static let shared = MonitorOSD()

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(symbol: String, title: String, value: Double, on displayID: CGDirectDisplayID) {
        DispatchQueue.main.async { [weak self] in
            self?.present(symbol: symbol, title: title, value: max(0, min(1, value)), on: displayID)
        }
    }

    private func present(symbol: String, title: String, value: Double, on displayID: CGDirectDisplayID) {
        let size = NSSize(width: 210, height: 185)
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .statusBar
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel = p
        }
        guard let panel else { return }

        let view = NSHostingView(rootView: OSDContentView(symbol: symbol, title: title, value: value))
        view.frame = NSRect(origin: .zero, size: size)
        panel.contentView = view

        let targetScreen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        } ?? NSScreen.main ?? NSScreen.screens.first

        if let screen = targetScreen {
            let f = screen.visibleFrame
            let x = f.midX - size.width / 2
            let y = f.minY + max(80, f.height * 0.14)
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }

        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak panel] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                panel?.animator().alphaValue = 0
            } completionHandler: {
                panel?.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }
}

private struct OSDContentView: View {
    let symbol: String
    let title: String
    let value: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.primary)
                .frame(height: 60)

            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            // 16-segment native macOS HUD bar
            HStack(spacing: 3) {
                let filled = Int((value * 16).rounded())
                ForEach(0..<16, id: \.self) { idx in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(idx < filled ? Color.primary : Color.primary.opacity(0.18))
                        .frame(height: 7)
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(width: 210, height: 185)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            if reduceTransparency || contrast == .increased {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : 0.22),
                                                lineWidth: contrast == .increased ? 1.5 : 0.75))
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
    }
}
