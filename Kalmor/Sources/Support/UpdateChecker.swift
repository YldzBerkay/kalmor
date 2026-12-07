import AppKit
import Combine
import Foundation

struct AppReleaseInfo: Equatable {
    let version: String
    let releaseURL: URL
    let dmgDownloadURL: URL?
}

/// Lightweight, privacy-respecting GitHub Releases update checker (no analytics, no background polling spam).
/// Queries `https://api.github.com/repos/YldzBerkay/kalmor/releases/latest` on demand or once per 24 hours.
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case updateAvailable(AppReleaseInfo)
        case error(String)
    }

    @Published private(set) var status: Status = .idle

    private let repoAPIURL = URL(string: "https://api.github.com/repos/YldzBerkay/kalmor/releases/latest")!
    private let lastCheckKey = "kalmor.lastUpdateCheckTimestamp"

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var availableUpdate: AppReleaseInfo? {
        if case let .updateAvailable(info) = status { return info }
        return nil
    }

    /// Checks silently at most once every 24 hours.
    func checkSilentlyIfNeeded() {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        if Date().timeIntervalSince1970 - last < 86_400 { return }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        DispatchQueue.main.async {
            if userInitiated { self.status = .checking }
        }

        var req = URLRequest(url: repoAPIURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Kalmor/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async {
                    if userInitiated { self.status = .error(error.localizedDescription) }
                }
                return
            }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String,
                  let htmlStr = json["html_url"] as? String,
                  let htmlURL = URL(string: htmlStr) else {
                DispatchQueue.main.async {
                    if userInitiated { self.status = .error(L10n.t("Sürüm bilgisi alınamadı", en: "Could not fetch release info")) }
                }
                return
            }

            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.lastCheckKey)

            var dmgURL: URL?
            if let assets = json["assets"] as? [[String: Any]] {
                for a in assets {
                    if let name = a["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                       let dl = a["browser_download_url"] as? String, let u = URL(string: dl) {
                        dmgURL = u
                        break
                    }
                }
            }

            let remote = tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            let isNewer = Self.isVersion(remote, newerThan: self.currentVersion)
            DispatchQueue.main.async {
                if isNewer {
                    self.status = .updateAvailable(AppReleaseInfo(version: remote, releaseURL: htmlURL, dmgDownloadURL: dmgURL))
                } else if userInitiated {
                    self.status = .upToDate
                } else {
                    self.status = .idle
                }
            }
        }.resume()
    }

    func openDownload() {
        guard let info = availableUpdate else { return }
        NSWorkspace.shared.open(info.dmgDownloadURL ?? info.releaseURL)
    }

    static func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let r = remote.split(separator: ".").compactMap { Int($0) }
        let l = local.split(separator: ".").compactMap { Int($0) }
        let count = max(r.count, l.count, 3)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
