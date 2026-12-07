import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Kalmor — Bilingual (EN / TR) Tabbed Settings & Customization Window.
struct AppListView: View {
    @ObservedObject var settings: Settings
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @ObservedObject private var updater = UpdateChecker.shared
    @ObservedObject private var reminders = ReminderManager.shared
    @State private var selection = Set<String>()
    @State private var recordingAction: ShortcutActionID?
    @State private var keyMonitor: Any?
    @State private var launchAtLogin = LaunchAtLogin.isEnabled

    // New reminder form state
    @State private var newReminderTitle = ""
    @State private var newReminderKind: ReminderKind = .activeScreenTime
    @State private var newReminderMinutes = 45
    @State private var newReminderAppBundle = ""
    @State private var newReminderAppName = ""

    var body: some View {
        let _ = settings.appLanguage
        TabView {
            generalTab
                .tabItem { Label(L10n.t("Genel", en: "General"), systemImage: "gearshape") }
            shortcutsTab
                .tabItem { Label(L10n.t("Kısayollar", en: "Shortcuts"), systemImage: "keyboard") }
            windowsTab
                .tabItem { Label(L10n.t("Pencereler", en: "Windows"), systemImage: "macwindow.on.rectangle") }
            remindersTab
                .tabItem { Label(L10n.t("Hatırlatıcılar", en: "Reminders"), systemImage: "bell.badge") }
            appsTab
                .tabItem { Label(L10n.t("Uygulamalar", en: "Apps"), systemImage: "app.badge.checkmark") }
            protectionTab
                .tabItem { Label(L10n.t("Koruma", en: "Protection"), systemImage: "shield.lefthalf.filled") }
            monitorsTab
                .tabItem { Label(L10n.t("Ekranlar", en: "Displays"), systemImage: "display") }
        }
        .padding(18)
        .frame(width: 680, height: 550)
        .onAppear { launchAtLogin = LaunchAtLogin.isEnabled }
        .onChange(of: settings.appLanguage) { _, _ in
            NSApp.keyWindow?.title = L10n.t("Kalmor — Özelleştir & Ayarlar", en: "Kalmor — Settings & Customize")
        }
        .onDisappear { stopRecording() }
    }

    // MARK: - General & Tools Tab

    private var generalTab: some View {
        Form {
            Section(L10n.t("Dil & Başlangıç", en: "Language & Startup")) {
                Picker(L10n.t("Uygulama dili", en: "App language"), selection: $settings.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang.rawValue)
                    }
                }
                Toggle(L10n.t("Oturum açıldığında Kalmor'u otomatik başlat", en: "Launch Kalmor at login"), isOn: Binding(
                    get: { launchAtLogin },
                    set: { LaunchAtLogin.set($0); launchAtLogin = LaunchAtLogin.isEnabled }
                ))
                Picker(L10n.t("Menü açılış sekmesi", en: "Default menu tab"), selection: $settings.defaultPopoverTab) {
                    Text(L10n.t("Pencereler", en: "Windows")).tag("windows")
                    Text(L10n.t("Koruma", en: "Protection")).tag("protection")
                    Text(L10n.t("Ekranlar", en: "Displays")).tag("monitors")
                    Text(L10n.t("Araçlar", en: "Tools")).tag("tools")
                }
            }
            Section(L10n.t("Pano, Fare, Klavye & Finder", en: "Clipboard, Mouse, Keyboard & Finder")) {
                Toggle(L10n.t("Pano geçmişini kaydet (metin & görsel)", en: "Save clipboard history (text & images)"), isOn: $settings.clipboardHistoryEnabled)
                if settings.clipboardHistoryEnabled {
                    Picker(L10n.t("Pano geçmişini sakla", en: "Keep clipboard history for"), selection: $settings.clipboardRetentionDays) {
                        Text(L10n.t("1 gün", en: "1 day")).tag(1)
                        Text(L10n.t("7 gün", en: "7 days")).tag(7)
                        Text(L10n.t("30 gün", en: "30 days")).tag(30)
                        Text(L10n.t("Süresiz (son 40 öğe)", en: "Forever (last 40 items)")).tag(0)
                    }
                    .onChange(of: settings.clipboardRetentionDays) { _, _ in ClipboardManager.shared.purgeExpired() }
                }
                HStack {
                    Text(L10n.t("Pano geçmişi bu Mac'te şifrelenmeden saklanır ve hiçbir yere gönderilmez.", en: "Clipboard history is stored unencrypted on this Mac only and is never sent anywhere."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.t("Tüm Geçmişi Sil", en: "Delete All History"), role: .destructive) {
                        ClipboardManager.shared.clearAll()
                    }
                }
                Toggle(L10n.t("USB-C / Thunderbolt takılınca hızı göster (4 sn HUD)", en: "Show USB-C / Thunderbolt link speed HUD on plug-in"), isOn: $settings.usbSpeedPeekEnabled)
                Toggle(L10n.t("Şarj takılınca / çıkınca pil & watt HUD göster", en: "Show charger wattage & battery HUD on plug/unplug"), isOn: $settings.powerPeekEnabled)
                Toggle(L10n.t("Harici fare tekerleğini ters çevir (Trackpad doğal kalır)", en: "Reverse external mouse wheel only (keep Trackpad natural)"), isOn: $settings.reverseMouseScroll)
                Toggle(L10n.t("Harici fare yan tuşlarıyla İleri / Geri git", en: "Mouse side buttons for Back / Forward"), isOn: $settings.mouseSideButtonsNav)
                Toggle(L10n.t("Finder'da ⌘X → ⌘V ile kes-yapıştır", en: "Finder ⌘X → ⌘V cut & paste"), isOn: $settings.finderCutPaste)
                Toggle(L10n.t("Windows tarzı Home / End tuşları (Terminal hariç)", en: "Windows-style Home / End keys (skips terminals)"), isOn: $settings.windowsHomeEnd)
            }
            Section(L10n.t("Güncellemeler", en: "Updates")) {
                HStack {
                    Text(L10n.t("Mevcut sürüm: v\(updater.currentVersion)", en: "Current version: v\(updater.currentVersion)"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    switch updater.status {
                    case .checking:
                        ProgressView().controlSize(.small)
                    case .upToDate:
                        Label(L10n.t("Güncel", en: "Up to date"), systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.green)
                    case .updateAvailable(let info):
                        Button(L10n.t("v\(info.version) İndir", en: "Download v\(info.version)")) {
                            updater.openDownload()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    case .error(let msg):
                        Text(msg)
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    case .idle:
                        EmptyView()
                    }
                    Button(L10n.t("Güncellemeleri Denetle", en: "Check for Updates")) {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Shortcuts Customization Tab

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("Değiştirmek için kısayola tıklayın (⎋ iptal, ⌫ temizler).",
                            en: "Click any shortcut to rebind (⎋ cancel, ⌫ clear)."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button(L10n.t("Varsayılanlara Sıfırla", en: "Reset to Defaults")) {
                    stopRecording()
                    shortcuts.resetToDefaults()
                }
            }

            List {
                shortcutSection(L10n.t("Yarımlar", en: "Halves"), actions: [.leftHalf, .rightHalf, .centerHalf, .topHalf, .bottomHalf])
                shortcutSection(L10n.t("Çeyrekler", en: "Quarters"), actions: [.topLeft, .topRight, .bottomLeft, .bottomRight])
                shortcutSection(L10n.t("Üçte Birler", en: "Thirds"), actions: [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds])
                shortcutSection(L10n.t("Boyut & Konum", en: "Size & Position"), actions: [.maximize, .almostMaximize, .maximizeHeight, .makeSmaller, .makeLarger, .center, .restore])
                shortcutSection(L10n.t("Ekranlar & Araçlar", en: "Displays & Tools"), actions: [.nextDisplay, .previousDisplay, .brightnessUp, .brightnessDown, .clipboardHistory])
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(.top, 6)
    }

    private func shortcutSection(_ title: String, actions: [ShortcutActionID]) -> some View {
        Section(title) {
            ForEach(actions) { action in
                let isRec = (recordingAction == action)
                let combo = shortcuts.combo(for: action)

                HStack(spacing: 8) {
                    Text(action.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()

                    Button {
                        if isRec { stopRecording() } else { startRecording(for: action) }
                    } label: {
                        Group {
                            if isRec {
                                Text(L10n.t("Tuşlara basın…", en: "Press keys…"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            } else if let combo {
                                KeycapBadges(tokens: combo.keyTokens)
                            } else {
                                Text(L10n.t("Atanmadı", en: "Unassigned"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .frame(minWidth: 120)
                        .background(isRec ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(isRec ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        if isRec { stopRecording() }
                        shortcuts.set(nil, for: action)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(HoverPillButtonStyle(cornerRadius: 13))
                    .disabled(combo == nil && !isRec)
                    .opacity(combo == nil && !isRec ? 0.25 : 0.85)
                    .help(L10n.t("Kısayolu kaldır", en: "Clear shortcut"))
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func startRecording(for action: ShortcutActionID) {
        stopRecording()
        recordingAction = action
        ShortcutStore.shared.isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            var flags: CGEventFlags = []
            if event.modifierFlags.contains(.control) { flags.insert(.maskControl) }
            if event.modifierFlags.contains(.option)  { flags.insert(.maskAlternate) }
            if event.modifierFlags.contains(.shift)   { flags.insert(.maskShift) }
            if event.modifierFlags.contains(.command) { flags.insert(.maskCommand) }

            if flags.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {
                shortcuts.set(nil, for: action)
                stopRecording()
                return nil
            }
            guard !flags.isEmpty else { return nil }
            let combo = KeyCombo(keyCode: event.keyCode, modifiers: flags)
            shortcuts.set(combo, for: action)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        recordingAction = nil
        ShortcutStore.shared.isRecording = false
    }

    // MARK: - Windows Tab

    private var windowsTab: some View {
        Form {
            Section(L10n.t("Pencere Yönetimi", en: "Window Management")) {
                Toggle(L10n.t("Kenara sürükleyerek ve kısayollarla pencere hizalama", en: "Drag-to-edge & keyboard window snapping"), isOn: $settings.windowSnappingEnabled)
                Toggle(L10n.t("Yeşil buton: Tam ekran yerine pencereyi büyüt (⌥+tık ile tam ekran)", en: "Smart green button: Maximize instead of Fullscreen (⌥+click for Fullscreen)"), isOn: $settings.smartGreenButtonEnabled)
                Toggle(L10n.t("Son pencere kapanınca uygulamayı otomatik kapat", en: "Auto-quit app when its last window closes"), isOn: $settings.autoQuitOnLastWindowClosed)
            }

            Section(L10n.t("Ölçü Özelleştirme", en: "Sizing")) {
                Stepper(L10n.t("Pencere boşluğu: \(settings.windowSnapGap) px", en: "Window gap: \(settings.windowSnapGap) px"),
                        value: $settings.windowSnapGap, in: 0...20, step: 2)
                Stepper(L10n.t("Büyük pencere oranı: %\(settings.almostMaximizePercent)", en: "Almost maximize ratio: \(settings.almostMaximizePercent)%"),
                        value: $settings.almostMaximizePercent, in: 75...96, step: 2)
                Stepper(L10n.t("Büyüt / Küçült adımı: %\(settings.resizeStepPercent)", en: "Resize step: \(settings.resizeStepPercent)%"),
                        value: $settings.resizeStepPercent, in: 5...20, step: 5)
            }

            Section(L10n.t("Otomatik Kapatmadan Hariç Tutulanlar", en: "Excluded from Auto-Quit")) {
                if settings.autoQuitExcludedBundleIDs.isEmpty {
                    Text(L10n.t("Hariç tutulan yok (Finder ve Kalmor her zaman korunur)",
                                en: "None excluded (Finder and Kalmor are always kept running)"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(settings.autoQuitExcludedBundleIDs, id: \.self) { id in
                        HStack {
                            if let icon = Self.icon(for: id) {
                                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                            }
                            Text(Self.name(for: id)).lineLimit(1)
                            Spacer()
                            Button(L10n.t("Kaldır", en: "Remove")) {
                                settings.autoQuitExcludedBundleIDs.removeAll { $0 == id }
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
                Menu(L10n.t("Uygulama Ekle…", en: "Add App…")) {
                    ForEach(Self.runningApps(), id: \.bundleIdentifier) { app in
                        Button(app.localizedName ?? app.bundleIdentifier ?? "?") {
                            if let id = app.bundleIdentifier { settings.addAutoQuitExcluded(id) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Context-Aware Reminders & Daily Screen Time Tab

    private var remindersTab: some View {
        Form {
            Section(L10n.t("Yeni Hatırlatıcı Ekle", en: "Add Context-Aware Reminder")) {
                Picker(L10n.t("Tür", en: "Trigger"), selection: $newReminderKind) {
                    ForEach(ReminderKind.allCases) { k in
                        Text(k.title).tag(k)
                    }
                }
                if newReminderKind != .activeScreenTime {
                    HStack {
                        Text(L10n.t("Uygulama", en: "App"))
                        Spacer()
                        Menu(newReminderAppName.isEmpty ? L10n.t("Uygulama Seç…", en: "Choose App…") : newReminderAppName) {
                            ForEach(Self.runningApps(), id: \.bundleIdentifier) { app in
                                Button(app.localizedName ?? app.bundleIdentifier ?? "?") {
                                    newReminderAppBundle = app.bundleIdentifier ?? ""
                                    newReminderAppName = app.localizedName ?? newReminderAppBundle
                                }
                            }
                        }
                    }
                }
                if newReminderKind != .onAppOpen {
                    Stepper(L10n.t("Süre: \(newReminderMinutes) dk", en: "Interval: \(newReminderMinutes) min"),
                            value: $newReminderMinutes, in: 5...240, step: 5)
                }
                HStack {
                    TextField(L10n.t("Mesaj (örn. Su iç, gözlerini dinlendir…)", en: "Message (e.g. Drink water, stretch…)"), text: $newReminderTitle)
                    Button(L10n.t("Ekle", en: "Add")) {
                        let clean = newReminderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        if newReminderKind != .activeScreenTime && newReminderAppBundle.isEmpty { return }
                        reminders.addRule(ReminderRule(
                            title: clean,
                            kind: newReminderKind,
                            intervalMinutes: newReminderMinutes,
                            targetBundleID: newReminderKind == .activeScreenTime ? nil : newReminderAppBundle,
                            targetAppName: newReminderKind == .activeScreenTime ? nil : newReminderAppName,
                            isEnabled: true
                        ))
                        newReminderTitle = ""
                    }
                    .disabled(newReminderTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || (newReminderKind != .activeScreenTime && newReminderAppBundle.isEmpty))
                }

                HStack(spacing: 8) {
                    Button(L10n.t("+ 45 dk'da bir Su İç", en: "+ Drink Water (45m)")) {
                        reminders.addRule(ReminderRule(title: L10n.t("Su iç!", en: "Drink water!"), kind: .activeScreenTime, intervalMinutes: 45))
                    }
                    Button(L10n.t("+ 30 dk Göz Molası", en: "+ Eye Break (30m)")) {
                        reminders.addRule(ReminderRule(title: L10n.t("20 saniye uzağa bak ve gözlerini dinlendir", en: "Look away for 20s and rest your eyes"), kind: .activeScreenTime, intervalMinutes: 30))
                    }
                }
            }

            Section(L10n.t("Hatırlatıcıların (\(reminders.rules.count))", en: "Your Reminders (\(reminders.rules.count))")) {
                if reminders.rules.isEmpty {
                    Text(L10n.t("Henüz hatırlatıcı yok. Yukarıdan ekleyebilirsiniz — bilgisayar başından kalktığınızda sayaçlar otomatik duraklatılır.",
                                en: "No reminders yet. Add one above — timers pause automatically while you're away."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(reminders.rules) { rule in
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { rule.isEnabled },
                                set: { _ in reminders.toggleRule(rule.id) }
                            ))
                            .labelsHidden()
                            .controlSize(.small)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rule.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Text(rule.summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                reminders.deleteRule(rule.id)
                            } label: {
                                Image(systemName: "trash").foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            Section(L10n.t("Bugünkü Aktif Ekran Süresi · \(reminders.formattedTodayTotal)", en: "Today's Active Screen Time · \(reminders.formattedTodayTotal)")) {
                if reminders.topAppsToday.isEmpty {
                    Text(L10n.t("Henüz veri yok", en: "No usage recorded yet")).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(reminders.topAppsToday.prefix(5)), id: \.bundleID) { item in
                        HStack {
                            Text(item.name).lineLimit(1)
                            Spacer()
                            Text(ReminderManager.formatDuration(item.seconds))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Apps Tab

    private var appsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L10n.t("Filtre Modu", en: "Filter Mode"), selection: $settings.filterMode) {
                Text(L10n.t("Listelenenler hariç tüm uygulamaları engelle (İzin Listesi)",
                            en: "Block all apps except listed (Allowlist)"))
                    .tag(FilterMode.protectAllExceptListed)
                Text(L10n.t("Sadece listelenen uygulamaları engelle (Engel Listesi)",
                            en: "Block only listed apps (Blocklist)"))
                    .tag(FilterMode.protectOnlyListed)
            }
            .pickerStyle(.radioGroup)

            List(selection: $selection) {
                if settings.listedBundleIDs.isEmpty {
                    Text(L10n.t("Henüz uygulama eklenmedi", en: "No apps added yet"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                }
                ForEach(settings.listedBundleIDs, id: \.self) { id in
                    HStack(spacing: 8) {
                        if let icon = Self.icon(for: id) {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                        }
                        Text(Self.name(for: id)).fontWeight(.medium).lineLimit(1)
                        Spacer()
                        Text(id).foregroundStyle(.secondary).font(.caption.monospaced()).lineLimit(1)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack {
                Menu(L10n.t("Açık Uygulama Ekle", en: "Add Running App")) {
                    ForEach(Self.runningApps(), id: \.bundleIdentifier) { app in
                        Button(app.localizedName ?? app.bundleIdentifier ?? "?") {
                            if let id = app.bundleIdentifier { settings.addListed(id) }
                        }
                    }
                }
                Button(L10n.t("Uygulama Seç…", en: "Choose App…"), action: chooseApp)
                Spacer()
                Button(L10n.t("Kaldır", en: "Remove"), role: .destructive) {
                    settings.listedBundleIDs.removeAll { selection.contains($0) }
                    selection.removeAll()
                }
                .disabled(selection.isEmpty)
            }
        }
        .padding(.top, 8)
    }

    // MARK: - Protection Tab

    private var protectionTab: some View {
        Form {
            Section(L10n.t("Masaüstü & Odak Koruması", en: "Space & Focus Protection")) {
                Toggle(L10n.t("Odak çalmayı engelle (yeni pencere ve sekmeler)", en: "Block automatic focus stealing (new windows & tabs)"), isOn: $settings.blockAutoFocus)
                Toggle(L10n.t("Arka planda otomatik açılan uygulamaları gizle", en: "Hide automatically launched background apps"), isOn: $settings.hideAutoLaunchedApps)
                Toggle(L10n.t("Anında masaüstü dönüşü (animasyonsuz)", en: "Instant Space switch-back (zero animation)"), isOn: $settings.instantSwitchBack)
            }
            Section(L10n.t("Algılama İnce Ayarları", en: "Detection Tuning")) {
                Toggle(L10n.t("Sıkı mod (yalnızca kasıtlı masaüstü / Dock / ⌘Tab geçişlerine izin ver)",
                              en: "Strict mode (only Space shortcuts, swipes, Dock clicks & ⌘Tab count)"), isOn: $settings.strictInput)
                Stepper(L10n.t("Navigasyon penceresi: \(settings.navWindowMs) ms", en: "Navigation window: \(settings.navWindowMs) ms"),
                        value: $settings.navWindowMs, in: 300...3000, step: 100)
                Stepper(L10n.t("Genel giriş penceresi: \(settings.inputWindowMs) ms", en: "Any-input window: \(settings.inputWindowMs) ms"),
                        value: $settings.inputWindowMs, in: 100...2000, step: 50)
                Stepper(L10n.t("Karar gecikmesi: \(settings.decisionDelayMs) ms", en: "Decision delay: \(settings.decisionDelayMs) ms"),
                        value: $settings.decisionDelayMs, in: 0...300, step: 10)
            }
            Section(L10n.t("Gelişmiş", en: "Advanced")) {
                Toggle(L10n.t("Yeni pencereleri mevcut masaüstüne çekmeyi dene", en: "Try pulling new windows to current Space"), isOn: $settings.pullNewWindows)
                Toggle(L10n.t("Son çare olarak düşük seviyeli masaüstü geçişini kullan", en: "Allow low-level Space switch fallback"), isOn: $settings.allowCGSSwitchFallback)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Monitors Tab

    private var monitorsTab: some View {
        Form {
            Section(L10n.t("Ekran Kontrolü", en: "Display Control")) {
                Toggle(L10n.t("Harici monitörler için klavye parlaklık ve ses tuşlarını kullan", en: "Use macOS brightness & volume media keys for external monitors"), isOn: $settings.monitorMediaKeys)
                Toggle(L10n.t("Tüm ekranların parlaklığını birlikte eşitle", en: "Sync brightness across all displays"), isOn: $settings.syncMonitorBrightness)
                Toggle(L10n.t("Harici monitörlerde kontrast çubuğunu göster", en: "Show hardware contrast slider for DDC monitors"), isOn: $settings.showContrastSlider)
            }
            Section(L10n.t("Bilgi", en: "Info")) {
                Text(L10n.t("Dahili Apple ekranları doğrudan sistem üzerinden, harici USB-C / DisplayPort / HDMI monitörler donanımsal DDC/CI protokolü ile kontrol edilir. Ekran kısayollarını Kısayollar sekmesinden özelleştirebilirsiniz.",
                            en: "Built-in Apple displays use native DisplayServices; external USB-C / DisplayPort / HDMI monitors use hardware DDC/CI (with automatic software dimming fallback). Customize display shortcuts in the Shortcuts tab."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { if let id = Bundle(url: url)?.bundleIdentifier { settings.addListed(id) } }
    }

    static func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func icon(for bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}
