import AppKit

/// Recognises web browsers, so a browser coming forward right after the user opens a link
/// in another app (chat, terminal, editor) is treated as intentional rather than a focus steal.
enum BrowserApps {
    private static let known: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.vivaldi.Vivaldi",
        "app.zen-browser.zen", "org.chromium.Chromium", "com.kagi.kagimacOS", "net.imput.helium",
    ]

    /// The user's default https handler, looked up once per minute (it rarely changes).
    private static var cachedDefault: (id: String?, at: TimeInterval) = (nil, -.infinity)

    private static var defaultBrowserID: String? {
        let t = now()
        if t - cachedDefault.at > 60 {
            let id = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
                .flatMap { Bundle(url: $0)?.bundleIdentifier }
            cachedDefault = (id, t)
        }
        return cachedDefault.id
    }

    static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return known.contains(bundleID) || bundleID == defaultBrowserID
    }
}
