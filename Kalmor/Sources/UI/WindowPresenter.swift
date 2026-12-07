import AppKit
import SwiftUI

/// Hosts SwiftUI content in a reusable NSWindow (an accessory app has no main window).
final class WindowPresenter: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let titleProvider: () -> String
    private let makeContent: () -> AnyView

    init(title: @escaping @autoclosure () -> String, content: @escaping () -> AnyView) {
        self.titleProvider = title
        self.makeContent = content
    }

    func show() {
        let currentTitle = titleProvider()
        NotificationCenter.default.post(name: .kalmorWillShowOwnUI, object: currentTitle)
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: makeContent().tint(UIStyle.accent)))
            w.title = currentTitle
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        } else {
            window?.title = currentTitle
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
}
