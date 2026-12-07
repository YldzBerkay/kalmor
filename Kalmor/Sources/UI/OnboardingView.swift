import SwiftUI
import Combine

/// Kalmor — Bilingual (EN / TR) onboarding & live permission checklist.
struct OnboardingView: View {
    let controller: ProtectionController
    var onDone: () -> Void

    @ObservedObject private var settings = Settings.shared
    @State private var accessibility = Permissions.accessibility
    @State private var inputMonitoring = Permissions.inputMonitoring
    @State private var shortcuts: ShortcutStatus?
    @State private var autoRearrange = Permissions.spacesAutoRearrange
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let _ = settings.appLanguage
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.tint)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("Kalmor'a Hoş Geldiniz", en: "Welcome to Kalmor"))
                        .font(.title2.bold())
                    Text(L10n.t("Masaüstü & odak koruması, harici ekran kontrolü, pencere hizalama ve pano geçmişi — tek yerde.",
                                en: "Space & focus guard, external monitor control, window snapping, and clipboard history — all in one."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 10) {
                checklistCard(
                    ok: accessibility,
                    title: L10n.t("Erişilebilirlik İzni", en: "Accessibility Permission"),
                    why: L10n.t("Pencere hizalama, akıllı yeşil buton, son pencerede kapatma, harici fare/klavye düzeltmeleri ve odak koruması için gereklidir.",
                                en: "Required for window snapping, smart green button, auto-quit, external mouse/keyboard fixes, and focus guard."),
                    button: L10n.t("İzin Ver…", en: "Grant…")
                ) {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }

                checklistCard(
                    ok: inputMonitoring,
                    title: L10n.t("Giriş İzleme İzni", en: "Input Monitoring Permission"),
                    why: L10n.t("Kendi masaüstü geçişlerinizi arka planda otomatik açılan uygulamalardan ayırır. Yazdığınız hiçbir metin kaydedilmez.",
                                en: "Distinguishes your own Space switches from background apps. Nothing you type is ever logged or stored."),
                    button: L10n.t("İzin Ver…", en: "Grant…")
                ) {
                    Permissions.requestInputMonitoring()
                }

                checklistCard(
                    ok: shortcuts?.allGood ?? false,
                    title: L10n.t("Mission Control Kısayolları", en: "Mission Control Shortcuts"),
                    why: shortcutText,
                    button: L10n.t("Klavye Ayarları…", en: "Keyboard Settings…")
                ) {
                    Permissions.openKeyboardShortcutsSettings()
                }

                checklistCard(
                    ok: !autoRearrange,
                    title: L10n.t("Masaüstlerini Sabit Sırada Tut (Önerilen)", en: "Keep Spaces in Fixed Order (Recommended)"),
                    why: L10n.t("Masaüstü ve Dock › Mission Control altında “Alanları en son kullanıma göre otomatik olarak yeniden düzenle” seçeneğini kapatın.",
                                en: "In Desktop & Dock › Mission Control, turn OFF “Automatically rearrange Spaces based on most recent use”."),
                    button: L10n.t("Masaüstü & Dock…", en: "Desktop & Dock…")
                ) {
                    Permissions.openDesktopAndDockSettings()
                }
            }

            HStack {
                Button(L10n.t("Masaüstü & Dock Ayarları…", en: "Desktop & Dock Settings…")) {
                    Permissions.openDesktopAndDockSettings()
                }
                Spacer()
                if !inputMonitoring || !accessibility {
                    Button(L10n.t("Kalmor'u Yeniden Başlat", en: "Relaunch Kalmor")) { Permissions.relaunch() }
                        .help(L10n.t("Giriş İzleme izni genellikle uygulama yeniden başlatılınca etkinleşir.",
                                     en: "Input Monitoring often only takes effect after a relaunch."))
                }
                Button(L10n.t("Başla", en: "Get Started")) { onDone() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 580)
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private var shortcutText: String {
        guard let s = shortcuts else { return "" }
        if s.allGood {
            return L10n.t("İstenmeyen masaüstü geçişlerinde anında geri dönmek için kullanılır. Tümü hazır.",
                          en: "Used as a reliable fallback to return to your previous Space. All set.")
        }
        var items: [String] = []
        if !s.arrowsEnabled {
            items.append(L10n.t("“Sol/Sağ alana geç” (⌃← / ⌃→)", en: "“Move left/right a space” (⌃← / ⌃→)"))
        }
        if s.desktopShortcutsEnabled < min(s.desktopsNeeded, 16) {
            let need = min(s.desktopsNeeded, 16)
            items.append(L10n.t("“Masaüstü 1…\(need) geçişi” (⌃1…, şu an \(s.desktopShortcutsEnabled) aktif)",
                                en: "“Switch to Desktop 1…\(need)” (⌃1…, \(s.desktopShortcutsEnabled) active)"))
        }
        let path = L10n.t("Klavye Kısayolları… › Mission Control › ▸ okunu genişletin ve işaretleyin: ",
                          en: "Keyboard Shortcuts… › Mission Control › expand ▸ and check: ")
        return path + items.joined(separator: " + ")
    }

    private func refresh() {
        accessibility = Permissions.accessibility
        inputMonitoring = Permissions.inputMonitoring
        autoRearrange = Permissions.spacesAutoRearrange
        shortcuts = controller.switcher.status(for: controller.watcher.current)
        if accessibility && inputMonitoring { controller.startInputMonitor() }
    }

    @ViewBuilder
    private func checklistCard(ok: Bool, title: String, why: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
                .font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(why)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !ok {
                Button(button, action: action)
            }
        }
        .padding(12)
        .controlCenterCard()
    }
}
