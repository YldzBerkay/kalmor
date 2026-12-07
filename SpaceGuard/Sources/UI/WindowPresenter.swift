import AppKit
import SwiftUI

/// Hosts SwiftUI content in a reusable NSWindow (an accessory app has no main window).
final class WindowPresenter: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let title: String
    private let makeContent: () -> AnyView

    init(title: String, content: @escaping () -> AnyView) {
        self.title = title
        self.makeContent = content
    }

    func show() {
        NotificationCenter.default.post(name: .spaceGuardWillShowOwnUI, object: title)
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: makeContent()))
            w.title = title
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
}
