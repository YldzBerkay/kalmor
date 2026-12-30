import SwiftUI
import AppKit

private struct PopoverContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private enum PopoverTab: String, CaseIterable {
    case windows    = "windows"
    case protection = "protection"
    case monitors   = "monitors"
    case tools      = "tools"

    var title: String {
        switch self {
        case .windows:    return L10n.t("Pencereler", en: "Windows")
        case .protection: return L10n.t("Koruma", en: "Guard")
        case .monitors:   return L10n.t("Ekranlar", en: "Displays")
        case .tools:      return L10n.t("Araçlar", en: "Tools")
        }
    }

    var icon: String {
        switch self {
        case .windows:    return "macwindow.on.rectangle"
        case .protection: return "shield.lefthalf.filled"
        case .monitors:   return "display"
        case .tools:      return "sparkles"
        }
    }

    var keyEquivalent: KeyEquivalent {
        switch self {
        case .windows:    return "1"
        case .protection: return "2"
        case .monitors:   return "3"
        case .tools:      return "4"
        }
    }
}

private enum SnapGroupTab: String, CaseIterable {
    case halves
    case thirds
    case size

    var title: String {
        switch self {
        case .halves: return L10n.t("Yarımlar", en: "Halves")
        case .thirds: return L10n.t("Köşe & 1/3", en: "Corners & 1/3")
        case .size:   return L10n.t("Boyut & Ekran", en: "Size & Display")
        }
    }
}

/// Kalmor — macOS 14–27 (Tahoe / Liquid Glass) Control Center–style menu bar popover.
/// Strictly single-line rows, universal hover states, matched-geometry tabs, and full keyboard nav.
struct MenuBarPopoverView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: ProtectionController
    @ObservedObject var monitorManager: MonitorManager
    @ObservedObject var settings: Settings
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @ObservedObject private var clipboard = ClipboardManager.shared
    @ObservedObject private var battery = BatteryMonitor.shared
    @ObservedObject private var usb = USBMonitor.shared
    @ObservedObject private var reminders = ReminderManager.shared
    @ObservedObject private var updater = UpdateChecker.shared
    @ObservedObject private var keyboardLight = KeyboardBacklight.shared
    @ObservedObject private var audio = SystemAudio.shared

    let onOpenSettings: () -> Void
    let onOpenSetup: () -> Void
    let onClose: () -> Void

    @Namespace private var mainTabNS
    @Namespace private var snapGroupNS

    @State private var activeTab: PopoverTab = .windows
    @State private var snapGroup: SnapGroupTab = .halves
    @State private var showAllEvents = false
    @State private var showDiagnostics = false
    @State private var contentHeight: CGFloat = 540
    @State private var finderFoldersFirst = FinderTweaks.foldersFirst
    @State private var finderHiddenFiles = FinderTweaks.showHiddenFiles
    @State private var finderPathBar = FinderTweaks.showPathBar
    @State private var copiedLogCmd = false
    @State private var nowTick = Date()

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let _ = settings.appLanguage
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            tabBar
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            Divider().opacity(0.35)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 14) {
                    if let update = updater.availableUpdate {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.green)
                            Text(L10n.t("Kalmor v\(update.version) hazır", en: "Kalmor v\(update.version) is available"))
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Spacer()
                            Button(L10n.t("Güncelle", en: "Update")) {
                                updater.openDownload()
                                onClose()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    warningsSection
                    switch activeTab {
                    case .windows:    windowsTabContent
                    case .protection: protectionTabContent
                    case .monitors:   monitorsTabContent
                    case .tools:      toolsTabContent
                    }
                }
                .padding(12)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: PopoverContentHeightKey.self, value: g.size.height)
                    }
                )
            }
            // Hug the tab's content up to 540pt; scroll beyond that. The height change is applied
            // without animation so the popover grows/shrinks from the bottom while the header stays put.
            .frame(height: min(max(contentHeight, 120), 540))
            .onPreferenceChange(PopoverContentHeightKey.self) { h in
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { contentHeight = h }
            }

            Divider().opacity(0.35)

            footerSection
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        // NOTE: No .background(.ultraThinMaterial) here — NSPopover provides native vibrancy (macOS 14–15)
        // and native Liquid Glass (macOS 26/27 Tahoe) automatically without double-blur muddiness.
        .frame(width: 372, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .tint(UIStyle.accent)
        .onReceive(timer) { tick in
            if controller.isPaused { nowTick = tick }
        }
        .onAppear {
            finderFoldersFirst = FinderTweaks.foldersFirst
            finderHiddenFiles = FinderTweaks.showHiddenFiles
            finderPathBar = FinderTweaks.showPathBar
            monitorManager.syncNativeReadings()
            keyboardLight.refresh()
            battery.refresh()
            usb.refreshConnectedList()
            if let def = PopoverTab(rawValue: settings.defaultPopoverTab) {
                activeTab = def
            }
        }
    }

    // MARK: - Header (single-line, clear scope)

    private var headerSection: some View {
        let _ = nowTick
        return HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .padding(.horizontal, -2)

            Text("Kalmor")
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)

            StatusChip(text: statusBadge, color: statusColor)

            Spacer(minLength: 4)

            Button {
                if controller.isPaused { controller.resume() } else { controller.pause(for: 30) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(controller.isPaused ? "\(Int(controller.pauseRemaining.rounded())) sn" : "30 sn")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
            }
            .buttonStyle(HoverPillButtonStyle(isActive: controller.isPaused, restingFill: true, cornerRadius: 12))
            .help(L10n.t("Korumayı 30 sn duraklat / devam et (\(GlobalHotKey.defaultDisplay))",
                         en: "Pause / resume protection for 30s (\(GlobalHotKey.defaultDisplay))"))

            Button {
                onClose()
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 14))
            .keyboardShortcut(",", modifiers: .command)
            .help(L10n.t("Özelleştir (⌘,)", en: "Customize (⌘,)"))
        }
    }

    // MARK: - 4-Tab Matched-Geometry Bar (⌘1–⌘4)

    private var tabBar: some View {
        HStack(spacing: 3) {
            ForEach(PopoverTab.allCases, id: \.self) { tab in
                let selected = (activeTab == tab)
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        activeTab = tab
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(tab.title)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text("⌘\(String(tab.keyEquivalent.character))")
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .background {
                        if selected {
                            ActiveSegmentPillBackground(cornerRadius: 999)
                                .matchedGeometryEffect(id: "popoverTab", in: mainTabNS)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(tab.keyEquivalent, modifiers: .command)
            }
        }
        .padding(2.5)
        .background(
            Capsule()
                .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.055))
        )
    }

    private var statusColor: Color {
        if !settings.protectionEnabled { return .secondary }
        if !Permissions.allGranted { return .red }
        if controller.isPaused { return UIStyle.amber }
        if settings.logOnly { return UIStyle.Tile.blue }
        return UIStyle.accent
    }

    private var statusSymbol: String {
        if !settings.protectionEnabled { return "rectangle.stack" }
        if !Permissions.allGranted { return "exclamationmark.triangle.fill" }
        if controller.isPaused { return "pause.fill" }
        if settings.logOnly { return "eye.fill" }
        return "lock.shield.fill"
    }

    private var statusBadge: String {
        if !settings.protectionEnabled { return L10n.t("Koruma Kapalı", en: "Guard Off") }
        if !Permissions.allGranted { return L10n.t("İzin Gerekli", en: "Permissions") }
        if controller.isPaused { return L10n.t("Duraklatıldı", en: "Paused") }
        if settings.logOnly { return L10n.t("Kayıt Modu", en: "Log Only") }
        return L10n.t("Koruma Aktif", en: "Guarding")
    }

    // MARK: - Warnings (single-line)

    @ViewBuilder
    private var warningsSection: some View {
        let missingPerms = !Permissions.allGranted
        let sc = controller.switcher.status(for: controller.watcher.current)
        let missingShortcuts = !sc.allGood
        let autoRearrange = Permissions.spacesAutoRearrange

        if missingPerms || missingShortcuts || autoRearrange {
            VStack(spacing: 6) {
                if missingPerms {
                    warningBanner(icon: "exclamationmark.triangle.fill", color: .red,
                                  title: L10n.t("Erişilebilirlik veya Giriş izni eksik", en: "Accessibility or Input permission missing"),
                                  actionTitle: L10n.t("Ayarla", en: "Setup")) {
                        onClose(); onOpenSetup()
                    }
                }
                if missingShortcuts {
                    warningBanner(icon: "keyboard", color: .orange,
                                  title: L10n.t("Mission Control kısayolları eksik", en: "Mission Control shortcuts missing"),
                                  actionTitle: L10n.t("Nasıl açılır", en: "How to enable")) {
                        onClose(); onOpenSetup()
                    }
                }
                if autoRearrange {
                    warningBanner(icon: "arrow.left.arrow.right", color: .orange,
                                  title: L10n.t("Masaüstlerini otomatik düzenleme açık", en: "Auto-rearrange Spaces is on"),
                                  actionTitle: L10n.t("Kapat", en: "Turn off")) {
                        onClose(); Permissions.openDesktopAndDockSettings()
                    }
                }
            }
        }
    }

    private func warningBanner(icon: String, color: Color, title: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(actionTitle, action: action)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(color.opacity(0.18), in: Capsule())
                .foregroundStyle(color)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(color.opacity(0.24), lineWidth: 0.5))
    }

    // MARK: - TAB 1: Pencereler

    private var windowsTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Matched-geometry sub-category bar
            HStack(spacing: 3) {
                ForEach(SnapGroupTab.allCases, id: \.self) { group in
                    let sel = (snapGroup == group)
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            snapGroup = group
                        }
                    } label: {
                        Text(group.title)
                            .font(.system(size: 11.5, weight: sel ? .semibold : .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .foregroundStyle(sel ? Color.primary : Color.secondary)
                            .background {
                                if sel {
                                    ActiveSegmentPillBackground(cornerRadius: 7)
                                        .matchedGeometryEffect(id: "snapGroup", in: snapGroupNS)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.05))
            )

            // Single-line layout actions
            VStack(spacing: 0) {
                let actions = snapActions(for: snapGroup)
                ForEach(Array(actions.enumerated()), id: \.element) { idx, action in
                    snapActionRow(action)
                    if idx < actions.count - 1 {
                        insetDivider(leading: 42)
                    }
                }
            }
            .padding(.vertical, 3)
            .controlCenterCard()

            // Quick window toggles
            VStack(spacing: 0) {
                TappableToggleRow(
                    icon: "rectangle.split.2x1.fill",
                    iconColor: .teal,
                    title: L10n.t("Kenara Sürükleyerek Hizala", en: "Drag-to-Edge Window Snap"),
                    badgeText: nil,
                    tooltip: L10n.t("Pencereyi ekran kenarlarına sürükleyerek veya kısayollarla hizalayın", en: "Snap windows by dragging to screen edges or using keyboard shortcuts"),
                    isOn: $settings.windowSnappingEnabled
                )
                insetDivider(leading: 42)
                TappableToggleRow(
                    icon: "plus.circle.fill",
                    iconColor: .green,
                    title: L10n.t("Yeşil Butonla Büyüt", en: "Smart Green Button (Maximize)"),
                    badgeText: L10n.t("⌥ Tam Ekran", en: "⌥ Fullscreen"),
                    tooltip: L10n.t("Yeşil butona tıklayınca tam ekran yerine pencereyi büyütür (⌥+tık ile tam ekran)", en: "Click green button to maximize instead of entering Fullscreen (⌥+click for Fullscreen)"),
                    isOn: $settings.smartGreenButtonEnabled
                )
                insetDivider(leading: 42)
                TappableToggleRow(
                    icon: "xmark.app.fill",
                    iconColor: .red,
                    title: L10n.t("Son Pencerede Uygulamayı Kapat", en: "Auto-Quit on Last Window Close"),
                    badgeText: nil,
                    tooltip: L10n.t("Son pencere kapatılınca uygulama arka planda kalmadan kapanır (Finder hariç)", en: "Gracefully quits apps when their last window closes (Finder excluded)"),
                    isOn: $settings.autoQuitOnLastWindowClosed
                )
            }
            .padding(.vertical, 2)
            .controlCenterCard()
        }
    }

    private func snapActions(for group: SnapGroupTab) -> [SnapAction] {
        switch group {
        case .halves:
            return [.leftHalf, .rightHalf, .centerHalf, .topHalf, .bottomHalf, .maximize, .center]
        case .thirds:
            return [.topLeft, .topRight, .bottomLeft, .bottomRight,
                    .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds]
        case .size:
            return [.almostMaximize, .maximizeHeight, .makeSmaller, .makeLarger, .restore,
                    .nextDisplay, .previousDisplay]
        }
    }

    private func snapActionRow(_ action: SnapAction) -> some View {
        let disabled = (action == .nextDisplay || action == .previousDisplay) && monitorManager.displays.count < 2
        let combo = shortcuts.combo(for: action)

        return Button {
            onClose()
            let gap = CGFloat(settings.windowSnapGap)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                WindowSnapper.shared.snapFrontmostWindow(action, gap: gap)
            }
        } label: {
            HStack(spacing: 10) {
                SnapMiniIcon(action: action)
                Text(action.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let combo {
                    KeycapBadges(tokens: combo.keyTokens)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
        }
        .buttonStyle(HoverRowButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    // MARK: - TAB 2: Koruma

    private var protectionTabContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            guardHeroCard
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    sectionHeader(L10n.t("MASAÜSTÜ & ODAK KORUMASI", en: "SPACE & FOCUS GUARD"), icon: "shield.lefthalf.filled")
                    Spacer()
                    chipToggle(icon: "eye", title: L10n.t("Sadece Kayıt", en: "Log Only"), isOn: $settings.logOnly)
                }

                VStack(spacing: 0) {
                    TappableToggleRow(
                        icon: "cursorarrow.click.badge.clock",
                        iconColor: .blue,
                        title: L10n.t("Odak Çalmayı Engelle", en: "Block Focus Stealing"),
                        badgeText: nil,
                        tooltip: L10n.t("Yeni pencere ve sekmelerin odağı çalmasını engeller", en: "Prevents new windows and tabs from stealing keyboard focus"),
                        isOn: $settings.blockAutoFocus
                    )
                    insetDivider(leading: 42)
                    TappableToggleRow(
                        icon: "eye.slash.fill",
                        iconColor: .purple,
                        title: L10n.t("Otomatik Açılanları Gizle", en: "Hide Auto-Launched Apps"),
                        badgeText: nil,
                        tooltip: L10n.t("Arka planda kendiliğinden açılan uygulamaları masaüstü kaymadan gizler", en: "Hides background-spawned apps before macOS slides Spaces"),
                        isOn: $settings.hideAutoLaunchedApps
                    )
                    insetDivider(leading: 42)
                    TappableToggleRow(
                        icon: "bolt.fill",
                        iconColor: .orange,
                        title: L10n.t("Anında Masaüstü Dönüşü", en: "Instant Space Return"),
                        badgeText: nil,
                        tooltip: L10n.t("İstenmeyen masaüstü geçişlerinde animasyonsuz hızlı geri dönüş yapar", en: "Returns to your previous Space instantly with zero slide animation"),
                        isOn: $settings.instantSwitchBack
                    )
                }
                .padding(.vertical, 2)
                .controlCenterCard()
                .disabled(!settings.protectionEnabled)
                .opacity(settings.protectionEnabled ? 1 : 0.48)
            }

            recentEventsSection

            // Collapsible Diagnostics disclosure right inside Protection tab
            VStack(spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showDiagnostics.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(L10n.t("Sistem Tanılama & Loglar", en: "Diagnostics & Logs"))
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: showDiagnostics ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .buttonStyle(HoverRowButtonStyle())

                if showDiagnostics {
                    Divider().opacity(0.35)
                    diagnosticsBody
                }
            }
            .controlCenterCard()
        }
    }

    // MARK: - Guard hero card (master switch)

    private var guardHeroCard: some View {
        HStack(alignment: .top, spacing: 11) {
            IconTile(symbol: "shield.lefthalf.filled", color: settings.protectionEnabled ? UIStyle.accent : UIStyle.Tile.gray, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("Masaüstü & Odak Koruması", en: "Space & Focus Guard"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text(L10n.t("Bir uygulama seni başka masaüstüne çekmeye çalıştığında çalıştığın yerde kalmanı sağlar.",
                            en: "Keeps you on the Space you're working in when an app tries to pull you away."))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: $settings.protectionEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .help(L10n.t("Masaüstü & odak korumasını aç / kapat", en: "Toggle Space & focus protection"))
        }
        .padding(12)
        .controlCenterCard()
    }

    // MARK: - TAB 3: Ekranlar

    private var monitorsTabContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    sectionHeader(L10n.t("BAĞLI EKRANLAR", en: "CONNECTED DISPLAYS"), icon: "display")
                    Spacer()
                    Button {
                        monitorManager.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 13))
                    .help(L10n.t("Bağlı ekranları yeniden tara", en: "Rescan connected displays"))
                }

                if monitorManager.displays.isEmpty {
                    Text(L10n.t("Ekran bulunamadı", en: "No displays found"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(14)
                        .controlCenterCard()
                } else {
                    ForEach(monitorManager.displays) { display in
                        DisplayCardView(display: display, manager: monitorManager, settings: settings)
                    }
                }
            }

            soundCard

            if keyboardLight.isAvailable {
                keyboardLightCard
            }

            // Clean uncrowded option chips row
            HStack(spacing: 6) {
                if monitorManager.displays.count > 1 {
                    chipToggle(icon: "link", title: L10n.t("Parlaklığı Eşitle", en: "Sync Brightness"), isOn: $settings.syncMonitorBrightness)
                }
                chipToggle(icon: "keyboard", title: L10n.t("Medya Tuşları", en: "Media Keys"), isOn: $settings.monitorMediaKeys)
                chipToggle(icon: "circle.lefthalf.filled", title: L10n.t("Kontrast", en: "Contrast"), isOn: $settings.showContrastSlider)
                Spacer(minLength: 0)
            }

            // Clickable brightness shortcut rows (no dead rows!)
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader(L10n.t("HIZLI PARLAKLIK", en: "QUICK BRIGHTNESS"), icon: "sun.max")
                VStack(spacing: 0) {
                    clickableBrightnessRow(icon: "sun.max.fill", color: .orange, title: L10n.t("Parlaklık Artır", en: "Brightness Up"), action: .brightnessUp, delta: 1.0 / 16.0)
                    insetDivider(leading: 42)
                    clickableBrightnessRow(icon: "sun.min.fill", color: .yellow, title: L10n.t("Parlaklık Azalt", en: "Brightness Down"), action: .brightnessDown, delta: -1.0 / 16.0)
                }
                .padding(.vertical, 2)
                .controlCenterCard()
            }
        }
    }

    /// The Mac's own sound output. A monitor's built-in speaker level (DDC) stays on that display's card.
    private var soundCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                Text(L10n.t("Ses", en: "Sound"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 12)
                Menu {
                    Picker(L10n.t("Ses çıkışı", en: "Sound output"), selection: Binding(
                        get: { audio.currentID },
                        set: { id in
                            if let device = audio.outputs.first(where: { $0.id == id }) { audio.selectOutput(device) }
                        }
                    )) {
                        ForEach(audio.outputs) { device in
                            Label(device.name, systemImage: device.symbol).tag(device.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(audio.currentDevice?.name ?? L10n.t("Çıkış yok", en: "No output"))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 210, alignment: .trailing)
                .disabled(audio.outputs.isEmpty)
                .help(L10n.t("Ses çıkışını seç", en: "Choose the sound output"))
            }
            if audio.canSetVolume {
                ControlCenterSlider(
                    icon: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    iconTint: audio.isMuted ? Color.red : nil,
                    onIconTap: audio.canMute ? { audio.toggleMute() } : nil,
                    value: Binding(
                        get: { audio.isMuted ? 0 : audio.volume },
                        set: { audio.setVolume($0) }
                    ),
                    trailingText: audio.isMuted ? L10n.t("Sessiz", en: "Muted") : "%\(Int((audio.volume * 100).rounded()))"
                )
            } else if audio.currentDevice != nil {
                Text(L10n.t("Bu çıkışın sesi macOS'ten ayarlanamıyor; aygıtın kendi ses ayarını kullan.",
                            en: "macOS can't change this output's volume; use the device's own volume control."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .controlCenterCard()
        .onAppear { audio.start() }
        .onDisappear { audio.stop() }
    }

    private var keyboardLightCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "light.max")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                Text(L10n.t("Klavye Işığı", en: "Keyboard Backlight"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if keyboardLight.supportsAutoBrightness {
                    Button {
                        keyboardLight.setAutoBrightness(!keyboardLight.autoBrightness)
                    } label: {
                        Text(L10n.t("Otomatik", en: "Auto"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                    }
                    .buttonStyle(HoverPillButtonStyle(isActive: keyboardLight.autoBrightness, restingFill: true, cornerRadius: 11))
                    .help(L10n.t("Ortam ışığına göre otomatik ayarla", en: "Adjust to ambient light automatically"))
                }
            }
            ControlCenterSlider(
                icon: keyboardLight.brightness < 0.01 ? "light.min" : "light.max",
                value: Binding(
                    get: { keyboardLight.brightness },
                    set: { keyboardLight.setBrightness($0) }
                ),
                trailingText: "%\(Int((keyboardLight.brightness * 100).rounded()))"
            )
            if keyboardLight.heldOffByAmbientLight {
                Text(L10n.t("Ortam aydınlık: Otomatik açıkken macOS ışığı kapalı tutar. Kaydırıcıyı oynatınca Otomatik kapanır.",
                            en: "The room is bright: with Auto on, macOS keeps the light off. Moving the slider turns Auto off."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .controlCenterCard()
        // The brightness keys, Control Center and ambient light change it behind our back.
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in keyboardLight.refresh() }
    }

    private func clickableBrightnessRow(icon: String, color: Color, title: String, action: ShortcutActionID, delta: Double) -> some View {
        Button {
            guard let target = monitorManager.displayUnderCursor() else { return }
            let v = monitorManager.stepBrightness(delta: delta, for: target, syncOthers: settings.syncMonitorBrightness)
            MonitorOSD.shared.show(symbol: icon, title: target.name, value: v, on: target.id)
        } label: {
            HStack(spacing: 9) {
                iconBadge(icon, color: color)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let combo = shortcuts.combo(for: action) {
                    KeycapBadges(tokens: combo.keyTokens)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
        }
        .buttonStyle(HoverRowButtonStyle())
    }

    // MARK: - TAB 4: Araçlar (Battery + USB-C Speed Peek + Clipboard + Mouse/Keyboard + Finder)

    private var toolsTabContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Battery & Power Card (shown on MacBooks)
            if battery.snapshot.isPresent {
                batteryCardSection
            }

            // Screen Time & Context-Aware Reminders
            remindersCardSection

            // USB-C / Thunderbolt Speed Peek (CablePeek-style)
            usbSection

            // Clipboard History
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    sectionHeader(L10n.t("PANO GEÇMİŞİ", en: "CLIPBOARD HISTORY"), icon: "doc.on.clipboard")
                    Spacer()
                    if !clipboard.items.isEmpty {
                        Button(L10n.t("Temizle", en: "Clear")) { clipboard.clearUnpinned() }
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .buttonStyle(HoverPillButtonStyle(cornerRadius: 6))
                    }
                }

                VStack(spacing: 0) {
                    TappableToggleRow(
                        icon: "doc.on.clipboard.fill",
                        iconColor: .indigo,
                        title: L10n.t("Pano Geçmişini Kaydet", en: "Save Clipboard History"),
                        badgeText: nil,
                        tooltip: L10n.t("Son 40 kopyalanan metni ve görseli saklar (şifre yöneticilerini yoksayar)", en: "Saves last 40 copied text & image clips (ignores password managers)"),
                        isOn: $settings.clipboardHistoryEnabled
                    )
                    if settings.clipboardHistoryEnabled {
                        insetDivider(leading: 10)
                        if clipboard.sortedItems.isEmpty {
                            HStack(spacing: 7) {
                                Image(systemName: "clipboard")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Text(L10n.t("Henüz kopyalanan öğe yok", en: "No clipboard items yet"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        } else {
                            let preview = Array(clipboard.sortedItems.prefix(3))
                            ForEach(Array(preview.enumerated()), id: \.element.id) { idx, item in
                                ClipboardPreviewRow(item: item) {
                                    onClose()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                        clipboard.copy(item, andPaste: true)
                                    }
                                }
                                if idx < preview.count - 1 {
                                    insetDivider(leading: 34)
                                }
                            }
                        }
                        insetDivider(leading: 10)
                        Button {
                            onClose()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                ClipboardPopupController.shared.show()
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(UIStyle.accent)
                                Text(L10n.t("Tüm Pano Geçmişinde Ara", en: "Search All Clipboard History"))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(UIStyle.accent)
                                    .lineLimit(1)
                                Spacer()
                                if let combo = shortcuts.combo(for: .clipboardHistory) {
                                    KeycapBadges(tokens: combo.keyTokens)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                        }
                        .buttonStyle(HoverRowButtonStyle())
                    }
                }
                .padding(.vertical, 2)
                .controlCenterCard()
            }

            // Mouse & Keyboard
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader(L10n.t("FARE & KLAVYE", en: "MOUSE & KEYBOARD"), icon: "computermouse")
                VStack(spacing: 0) {
                    TappableToggleRow(
                        icon: "computermouse.fill",
                        iconColor: .cyan,
                        title: L10n.t("Harici Fare Ters Kaydırma", en: "Reverse External Mouse Scroll"),
                        badgeText: nil,
                        tooltip: L10n.t("Trackpad doğal yönde kalır, sadece harici fare tekerleği ters çevrilir", en: "Keeps Apple Trackpad natural while reversing external mouse wheels"),
                        isOn: $settings.reverseMouseScroll
                    )
                    insetDivider(leading: 42)
                    TappableToggleRow(
                        icon: "arrow.left.arrow.right.circle.fill",
                        iconColor: .blue,
                        title: L10n.t("Fare Yan Tuşları (İleri / Geri)", en: "Mouse Side Buttons (Back / Forward)"),
                        badgeText: nil,
                        tooltip: L10n.t("Harici farelerin yan tuşlarıyla tarayıcı ve Finder'da İleri/Geri gidin", en: "Use mouse buttons 4 & 5 for Back/Forward in browsers and Finder"),
                        isOn: $settings.mouseSideButtonsNav
                    )
                    insetDivider(leading: 42)
                    TappableToggleRow(
                        icon: "keyboard.fill",
                        iconColor: .orange,
                        title: L10n.t("Windows Home / End Tuşları", en: "Windows Home / End Keys"),
                        badgeText: nil,
                        tooltip: L10n.t("Home satır başına, End satır sonuna gider (Terminal hariç)", en: "Remaps Home/End to line start/end (skips terminals)"),
                        isOn: $settings.windowsHomeEnd
                    )
                }
                .padding(.vertical, 2)
                .controlCenterCard()
            }

            // Finder
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader("FINDER", icon: "folder")
                VStack(spacing: 0) {
                    TappableToggleRow(
                        icon: "scissors",
                        iconColor: .pink,
                        title: L10n.t("Finder ⌘X → ⌘V Kes-Yapıştır", en: "Finder ⌘X → ⌘V Cut & Paste"),
                        badgeText: nil,
                        tooltip: L10n.t("Finder'da ⌘X ile kesip ⌘V ile dosyaları taşıyın", en: "Cut files with ⌘X and move them with ⌘V in Finder"),
                        isOn: $settings.finderCutPaste
                    )
                    insetDivider(leading: 42)
                    TappableToggleRow(
                        icon: "folder.fill",
                        iconColor: .blue,
                        title: L10n.t("Klasörleri En Üstte Tut", en: "Keep Folders on Top"),
                        badgeText: nil,
                        tooltip: L10n.t("Finder sıralamasında klasörleri dosyaların üzerinde gösterir", en: "Always sorts folders before files in Finder"),
                        isOn: Binding(
                            get: { finderFoldersFirst },
                            set: { finderFoldersFirst = $0; FinderTweaks.foldersFirst = $0 }
                        )
                    )
                    insetDivider(leading: 42)
                    TappableToggleRow(
                        icon: "eye.fill",
                        iconColor: .purple,
                        title: L10n.t("Gizli Dosyaları Göster", en: "Show Hidden Files"),
                        badgeText: nil,
                        tooltip: L10n.t("Finder'da gizli sistem dosyalarını görünür yapar", en: "Toggles dotfiles visibility in Finder"),
                        isOn: Binding(
                            get: { finderHiddenFiles },
                            set: { finderHiddenFiles = $0; FinderTweaks.showHiddenFiles = $0 }
                        )
                    )
                    insetDivider(leading: 42)
                    TappableToggleRow(
                        icon: "rectangle.bottomthird.inset.filled",
                        iconColor: .teal,
                        title: L10n.t("Yol Çubuğunu Göster", en: "Show Path Bar"),
                        badgeText: nil,
                        tooltip: L10n.t("Finder penceresinin altında klasör yolunu gösterir", en: "Shows the full folder path at the bottom of Finder windows"),
                        isOn: Binding(
                            get: { finderPathBar },
                            set: { finderPathBar = $0; FinderTweaks.showPathBar = $0 }
                        )
                    )
                }
                .padding(.vertical, 2)
                .controlCenterCard()
            }
        }
    }

    // MARK: - Battery & USB-C Speed Sections

    private var batteryCardSection: some View {
        let s = battery.snapshot
        let icon: String = {
            if s.isCharging { return "battery.100percent.bolt" }
            if s.percentage >= 85 { return "battery.100percent" }
            if s.percentage >= 60 { return "battery.75percent" }
            if s.percentage >= 35 { return "battery.50percent" }
            return "battery.25percent"
        }()
        let tint: Color = {
            if s.isCharging { return .green }
            if s.percentage <= 20 { return .red }
            if s.percentage <= 40 { return .orange }
            return .green
        }()

        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader(L10n.t("PİL & GÜÇ", en: "BATTERY & POWER"), icon: "battery.100percent")
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(L10n.isTurkish ? "%\(s.percentage)" : "\(s.percentage)%")
                        .font(.system(size: 14, weight: .bold).monospacedDigit())
                    Text("· \(s.formattedTime)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let w = s.watts {
                        Text(String(format: "%+.1f W", w))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(w >= 0 ? Color.green : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                }

                HStack(spacing: 10) {
                    if let health = s.healthPercent {
                        Text(L10n.t("Sağlık %\(health)", en: "Health \(health)%"))
                    }
                    if let cycles = s.cycleCount {
                        Text(L10n.t("· \(cycles) döngü", en: "· \(cycles) cycles"))
                    }
                    if let temp = s.temperatureC {
                        Text(String(format: "· %.1f°C", temp))
                    }
                    if let aw = s.adapterWatts, s.isPluggedIn {
                        Text("· \(aw)W")
                    }
                    Spacer()
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .controlCenterCard()
        }
    }

    private var remindersCardSection: some View {
        let top = reminders.topAppsToday.prefix(2)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionHeader(L10n.t("EKRAN SÜRESİ & HATIRLATICILAR", en: "SCREEN TIME & REMINDERS"), icon: "bell.badge")
                Spacer()
                Button(L10n.t("Yönet", en: "Manage")) {
                    onClose()
                    onOpenSettings()
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .buttonStyle(HoverPillButtonStyle(isActive: true, cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "hourglass.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.purple)
                    Text(L10n.t("Bugün: \(reminders.formattedTodayTotal)", en: "Today: \(reminders.formattedTodayTotal)"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(L10n.t("\(reminders.activeRuleCount) aktif kural", en: "\(reminders.activeRuleCount) active"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !top.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(top), id: \.bundleID) { item in
                            Text("\(item.name) \(ReminderManager.formatDuration(item.seconds))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .controlCenterCard()
        }
    }

    private var usbSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(L10n.t("USB-C HIZ GÖSTERGESİ", en: "USB-C LINK SPEED"), icon: "cable.connector")
            VStack(spacing: 0) {
                TappableToggleRow(
                    icon: "bolt.horizontal.circle.fill",
                    iconColor: .cyan,
                    title: L10n.t("Kablo / Disk Takılınca Hızı Göster", en: "Show Link Speed on Plug-In"),
                    badgeText: nil,
                    tooltip: L10n.t("USB-C veya Thunderbolt cihaz takıldığında gerçek hızı (480 Mbps / 10 Gbps / 40 Gbps) 4 sn gösterir",
                                    en: "Shows a 4-second HUD with real USB-C / Thunderbolt link speed & 10 GB transfer estimate"),
                    isOn: $settings.usbSpeedPeekEnabled
                )
                if !usb.devices.isEmpty {
                    insetDivider(leading: 10)
                    ForEach(Array(usb.devices.prefix(3).enumerated()), id: \.element.id) { idx, dev in
                        HStack(spacing: 8) {
                            Image(systemName: dev.isSlowCable ? "exclamationmark.triangle.fill" : "externaldrive.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(dev.isSlowCable ? Color.orange : Color.cyan)
                                .frame(width: 16)
                            Text(dev.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(dev.speedLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(dev.isSlowCable ? Color.orange : Color.secondary)
                                .lineLimit(1)
                            if dev.volumeURL != nil {
                                Button { usb.eject(dev) } label: {
                                    Image(systemName: "eject.fill")
                                        .font(.system(size: 10.5))
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 11))
                                .help(L10n.t("Diski Çıkar", en: "Eject"))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        if idx < min(usb.devices.count, 3) - 1 {
                            insetDivider(leading: 34)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
            .controlCenterCard()
        }
    }

    // MARK: - Recent Events & Diagnostics

    private var recentEventsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionHeader(L10n.t("SON OLAYLAR", en: "RECENT EVENTS"), icon: "clock.arrow.circlepath")
                Spacer()
                if settings.filterMode == .protectAllExceptListed,
                   let last = controller.lastTrigger, let id = last.bundleID, settings.isProtected(against: id) {
                    Button(L10n.t("“\(last.name)” İzin Ver", en: "Allow “\(last.name)”")) {
                        settings.addListed(id)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .buttonStyle(HoverPillButtonStyle(isActive: true, cornerRadius: 10))
                }
                if controller.recentEvents.count > 4 {
                    Button(showAllEvents ? L10n.t("Daralt", en: "Less") : L10n.t("Tümü (\(controller.recentEvents.count))", en: "All (\(controller.recentEvents.count))")) {
                        withAnimation(.easeInOut(duration: 0.15)) { showAllEvents.toggle() }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .buttonStyle(HoverPillButtonStyle(cornerRadius: 6))
                }
            }

            VStack(spacing: 0) {
                if controller.recentEvents.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(L10n.t("Henüz engellenen geçiş yok", en: "No blocked switches yet"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                } else {
                    let list = Array(controller.recentEvents.prefix(showAllEvents ? 10 : 4))
                    ForEach(Array(list.enumerated()), id: \.offset) { idx, ev in
                        eventRow(ev)
                        if idx < list.count - 1 {
                            insetDivider(leading: 26)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
            .controlCenterCard()
        }
    }

    private func eventRow(_ ev: DecisionEvent) -> some View {
        let name = ev.appName ?? L10n.t("Bilinmeyen", en: "Unknown")
        return HStack(spacing: 9) {
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(eventColor(ev.verdict).gradient))
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(Self.timeFormatter.string(from: ev.date))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            StatusChip(text: eventLabel(ev.verdict), color: eventColor(ev.verdict))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .help(ev.reason)
    }

    private func eventColor(_ v: DecisionEvent.Verdict) -> Color {
        switch v {
        case .reverted:    return UIStyle.accent
        case .wouldRevert: return UIStyle.Tile.blue
        case .allowed:     return UIStyle.Tile.gray
        case .ignored:     return UIStyle.Tile.gray
        case .failed:      return UIStyle.Tile.red
        }
    }

    private func eventLabel(_ v: DecisionEvent.Verdict) -> String {
        switch v {
        case .reverted:    return L10n.t("Engellendi", en: "Blocked")
        case .wouldRevert: return L10n.t("Kayıt", en: "Logged")
        case .allowed:     return L10n.t("İzinli", en: "Allowed")
        case .ignored:     return L10n.t("Atlandı", en: "Skipped")
        case .failed:      return L10n.t("Başarısız", en: "Failed")
        }
    }

    private var diagnosticsBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            diagLine(L10n.t("Erişilebilirlik", en: "Accessibility"), ok: Permissions.accessibility)
            diagLine(L10n.t("Giriş İzleme", en: "Input Monitoring"), ok: Permissions.inputMonitoring)
            diagLine("Event Tap", ok: controller.input.isHealthy)
            diagLine(L10n.t("Masaüstü API", en: "Spaces API"), ok: CGSPrivate.shared.isCoreHealthy)
            diagLine(L10n.t("Dahili Ekran Parlaklık", en: "Built-in Display Brightness"), ok: DisplayServicesPrivate.shared.isDisplayServicesAvailable)
            diagLine(L10n.t("Harici Monitör (DDC)", en: "External Monitor (DDC)"), ok: DisplayServicesPrivate.shared.isArm64DDCAvailable)
            Divider().opacity(0.35).padding(.vertical, 2)
            Text(controller.focusGuard.statusText)
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Text(controller.switcher.instantSwipeStatusText)
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Button {
                let cmd = "log stream --level debug --predicate 'subsystem == \"\(Log.subsystem)\"'"
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cmd, forType: .string)
                copiedLogCmd = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedLogCmd = false }
            } label: {
                Label(copiedLogCmd ? L10n.t("Kopyalandı!", en: "Copied!") : L10n.t("Log Komutunu Kopyala", en: "Copy Log Command"),
                      systemImage: copiedLogCmd ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.link)
            .padding(.top, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func diagLine(_ label: String, ok: Bool) -> some View {
        HStack {
            Text(label).font(.system(size: 11.5)).lineLimit(1)
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(ok ? Color.green : Color.red)
                Text(ok ? L10n.t("Hazır", en: "Ready") : L10n.t("Eksik", en: "Missing"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ok ? Color.secondary : Color.red)
            }
        }
    }

    // MARK: - Clean Airy Footer (⌘, Settings · ⌘Q Quit)

    private var footerSection: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    activeTab = .protection
                    showDiagnostics = true
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.t("Tanılama & Loglar", en: "Diagnostics & Logs"))
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            .buttonStyle(HoverPillButtonStyle(cornerRadius: 7))

            Button {
                onClose()
                onOpenSetup()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: Permissions.allGranted ? "checkmark" : "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Permissions.allGranted ? Color.secondary : UIStyle.amber)
                    Text(L10n.t("Kurulum", en: "Setup"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Permissions.allGranted ? Color.secondary : Color.primary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            .buttonStyle(HoverPillButtonStyle(cornerRadius: 7))

            Spacer()

            Button {
                NSApp.terminate(nil)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "power")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(L10n.t("Çık", en: "Quit"))
                        .font(.system(size: 11.5, weight: .medium))
                    KeycapBadges(tokens: ["⌘Q"], fontSize: 9)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .buttonStyle(HoverPillButtonStyle(isDestructive: true, cornerRadius: 7))
            .keyboardShortcut("q", modifiers: .command)
            .help(L10n.t("Kalmor'dan çık (⌘Q)", en: "Quit Kalmor (⌘Q)"))
        }
    }

    // MARK: - Shared Helpers

    private func iconBadge(_ icon: String, color: Color) -> some View {
        IconTile(symbol: icon, color: color)
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
    }

    private func insetDivider(leading: CGFloat) -> some View {
        Divider()
            .padding(.leading, leading)
            .opacity(0.35)
    }

    private func chipToggle(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
        }
        .buttonStyle(HoverPillButtonStyle(isActive: isOn.wrappedValue, restingFill: true, cornerRadius: 12))
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

// MARK: - Full-Row Tappable Toggle Row with Hover Wash

private struct TappableToggleRow: View {
    @Environment(\.colorScheme) private var scheme
    let icon: String
    let iconColor: Color
    let title: String
    let badgeText: String?
    let tooltip: String
    @Binding var isOn: Bool

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            IconTile(symbol: icon, color: iconColor)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let badgeText {
                Text(badgeText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    .lineLimit(1)
            }
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: UIStyle.rowRadius, style: .continuous)
                .fill(isHovered ? (scheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.035)) : Color.clear)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.11), value: isHovered)
        .help(tooltip)
    }
}

// MARK: - Clipboard Preview Row with Hover Paste Hint

private struct ClipboardPreviewRow: View {
    let item: ClipboardItem
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                if item.kind == .image, let thumb = ClipboardManager.shared.thumbnail(for: item) {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 26, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                } else {
                    Image(systemName: item.isPinned ? "pin.fill" : "doc.text")
                        .font(.system(size: 11))
                        .foregroundStyle(item.isPinned ? Color.orange : Color.secondary)
                        .frame(width: 16)
                }
                Text(item.singleLinePreview)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if isHovered {
                    Text(L10n.t("Yapıştır", en: "Paste"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(UIStyle.accent)
                } else if let app = item.sourceApp {
                    Text(app)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
        }
        .buttonStyle(HoverRowButtonStyle())
        .onHover { isHovered = $0 }
    }
}

// MARK: - Geometric Mini Layout Icon

private struct SnapMiniIcon: View {
    let action: SnapAction

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(Color.primary.opacity(0.11))
                .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).stroke(Color.primary.opacity(0.26), lineWidth: 0.7))

            if let rect = fillNormalizedRect {
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.primary.opacity(0.84))
                        .frame(width: g.size.width * rect.width, height: g.size.height * rect.height)
                        .offset(x: g.size.width * rect.minX, y: g.size.height * rect.minY)
                }
                .padding(1.5)
            } else {
                Image(systemName: action.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 22, height: 15)
    }

    private var fillNormalizedRect: CGRect? {
        switch action {
        case .leftHalf:       return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf:      return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .centerHalf:     return CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        case .topHalf:        return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf:     return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft:        return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight:       return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft:     return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight:    return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .firstThird:     return CGRect(x: 0, y: 0, width: 0.34, height: 1)
        case .centerThird:    return CGRect(x: 0.33, y: 0, width: 0.34, height: 1)
        case .lastThird:      return CGRect(x: 0.66, y: 0, width: 0.34, height: 1)
        case .firstTwoThirds: return CGRect(x: 0, y: 0, width: 0.67, height: 1)
        case .lastTwoThirds:  return CGRect(x: 0.33, y: 0, width: 0.67, height: 1)
        case .maximize:       return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .almostMaximize: return CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        case .maximizeHeight: return CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        case .center:         return CGRect(x: 0.18, y: 0.18, width: 0.64, height: 0.64)
        case .makeSmaller, .makeLarger, .restore, .nextDisplay, .previousDisplay:
            return nil
        }
    }
}

// MARK: - Display Card & Native Control Center Capsule Slider

private struct DisplayCardView: View {
    @ObservedObject var display: ManagedDisplay
    let manager: MonitorManager
    @ObservedObject var settings: Settings
    @State private var showMore = false

    private var turkishBadge: String {
        switch display.controlMode {
        case .native:   return L10n.t("Dahili", en: "Built-in")
        case .ddc:      return "DDC"
        case .software: return L10n.t("Yazılım", en: "Software")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: display.isBuiltin ? "laptopcomputer" : "display")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                Text(display.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(turkishBadge)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())

                Button {
                    manager.resetDisplayColors(for: display)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 11))
                .help(L10n.t("Renk & kontrastı ColorSync varsayılanına sıfırla", en: "Reset colors & contrast to ColorSync default"))

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showMore.toggle() }
                } label: {
                    Image(systemName: showMore ? "chevron.up" : "slider.horizontal.3")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(HoverPillButtonStyle(isActive: showMore, restingFill: true, cornerRadius: 11))
                .help(L10n.t("Renk sıcaklığı & giriş kaynağı", en: "Warmth & input source"))
            }

            ControlCenterSlider(
                icon: "sun.max.fill",
                value: Binding(
                    get: { display.brightness },
                    set: { manager.setBrightness($0, for: display, syncOthers: settings.syncMonitorBrightness) }
                ),
                trailingText: "%\(Int((display.brightness * 100).rounded()))"
            )

            if display.supportsContrast && settings.showContrastSlider {
                ControlCenterSlider(
                    icon: "circle.lefthalf.filled",
                    value: Binding(
                        get: { display.contrast },
                        set: { manager.setContrast($0, for: display) }
                    ),
                    trailingText: "%\(Int((display.contrast * 100).rounded()))"
                )
            }

            if display.supportsVolume {
                ControlCenterSlider(
                    icon: display.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    iconTint: display.isMuted ? Color.red : nil,
                    onIconTap: { _ = manager.toggleMute(for: display) },
                    value: Binding(
                        get: { display.isMuted ? 0 : display.volume },
                        set: { manager.setVolume($0, for: display) }
                    ),
                    trailingText: display.isMuted ? L10n.t("Sessiz", en: "Muted") : "%\(Int((display.volume * 100).rounded()))"
                )
            }

            if showMore {
                ControlCenterSlider(
                    icon: "flame.fill",
                    iconTint: display.warmth > 0.05 ? Color.orange : nil,
                    value: Binding(
                        get: { display.warmth },
                        set: { manager.setWarmth($0, for: display) }
                    ),
                    trailingText: display.warmth < 0.01 ? L10n.t("Doğal", en: "Off") : "%\(Int((display.warmth * 100).rounded()))"
                )

                if display.controlMode == .ddc {
                    HStack(spacing: 5) {
                        Text(L10n.t("Giriş:", en: "Input:"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        ForEach([
                            ("HDMI 1", UInt16(0x11)),
                            ("HDMI 2", UInt16(0x12)),
                            ("DP 1",   UInt16(0x0F)),
                            ("USB-C",  UInt16(0x1B)),
                        ], id: \.0) { label, code in
                            Button(label) {
                                manager.setInputSource(code, for: display)
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 8))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(11)
        .controlCenterCard()
    }
}

/// Native macOS Control Center–style 24pt capsule slider with embedded thumb cap,
/// 1:1 drag math, separate mute button (zero gesture conflict), and live numeric transitions.
private struct ControlCenterSlider: View {
    @Environment(\.colorScheme) private var scheme
    let icon: String
    var iconTint: Color? = nil
    var onIconTap: (() -> Void)? = nil
    @Binding var value: Double
    let trailingText: String

    @State private var isDragging = false
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 7) {
            if let onIconTap {
                Button(action: onIconTap) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(iconTint ?? Color.secondary)
                        .symbolEffect(.bounce, value: icon)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 13))
                .help(L10n.t("Sesi kapat / aç", en: "Mute / unmute"))
            }

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let height: CGFloat = 24
                let clamped = CGFloat(max(0, min(1, value)))
                let fillWidth = max(height, clamped * width)

                ZStack(alignment: .leading) {
                    // Track
                    Capsule()
                        .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10))
                        .frame(height: height)
                        .overlay(
                            Capsule().stroke(
                                Color.primary.opacity(isHovered || isDragging ? 0.18 : 0.09),
                                lineWidth: 0.5
                            )
                        )

                    // Fill capsule
                    Capsule()
                        .fill(UIStyle.accent.gradient)
                        .frame(width: fillWidth, height: height)
                        .overlay(Capsule().stroke(Color.black.opacity(0.12), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.12), radius: 1.5, x: 0, y: 0.5)

                    // Embedded circular thumb cap at trailing edge of fill
                    Circle()
                        .fill(Color.white)
                        .frame(width: 20, height: 20)
                        .shadow(color: .black.opacity(0.20), radius: 2, x: -1, y: 0)
                        .offset(x: max(2, fillWidth - 22))

                    // Leading icon inside capsule (when not a separate mute button)
                    if onIconTap == nil {
                        Image(systemName: icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(iconTint ?? Color.black.opacity(0.62))
                            .frame(width: height, height: height)
                    }
                }
                .contentShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            isDragging = true
                            let usable = max(width - height, 1)
                            let normalized = (g.location.x - height / 2) / usable
                            value = Double(max(0, min(1, normalized)))
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
            .frame(height: 24)
            .onHover { isHovered = $0 }

            Text(trailingText)
                .font(.system(size: 11.5, weight: isDragging ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isDragging ? Color.primary : Color.secondary)
                .contentTransition(.numericText())
                .frame(width: 44, alignment: .trailing)
                .lineLimit(1)
        }
    }
}
