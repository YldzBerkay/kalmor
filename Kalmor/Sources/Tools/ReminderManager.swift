import AppKit
import Combine
import CoreGraphics
import SwiftUI

enum ReminderKind: String, Codable, CaseIterable, Identifiable {
    case activeScreenTime   // Every N minutes of active (non-idle) Mac usage
    case appDuration        // After N minutes in a specific app
    case onAppOpen          // Next time a specific app is opened / activated

    var id: String { rawValue }

    var title: String {
        switch self {
        case .activeScreenTime: return L10n.t("Aktif Ekran Süresi", en: "Active Screen Time")
        case .appDuration:      return L10n.t("Uygulama Süresi", en: "App Time Limit")
        case .onAppOpen:        return L10n.t("Uygulama Açılınca", en: "When App Opens")
        }
    }

    var icon: String {
        switch self {
        case .activeScreenTime: return "timer"
        case .appDuration:      return "hourglass"
        case .onAppOpen:        return "app.badge"
        }
    }
}

struct ReminderRule: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var kind: ReminderKind
    var intervalMinutes: Int
    var targetBundleID: String?
    var targetAppName: String?
    var isEnabled: Bool

    init(id: UUID = UUID(), title: String, kind: ReminderKind, intervalMinutes: Int = 45,
         targetBundleID: String? = nil, targetAppName: String? = nil, isEnabled: Bool = true) {
        self.id = id
        self.title = title
        self.kind = kind
        self.intervalMinutes = max(1, intervalMinutes)
        self.targetBundleID = targetBundleID
        self.targetAppName = targetAppName
        self.isEnabled = isEnabled
    }

    var summary: String {
        switch kind {
        case .activeScreenTime:
            return L10n.t("Her \(intervalMinutes) dk aktif kullanımda", en: "Every \(intervalMinutes)m of active screen time")
        case .appDuration:
            let app = targetAppName ?? "?"
            return L10n.t("\(app) · \(intervalMinutes) dk sonra", en: "\(app) · after \(intervalMinutes)m")
        case .onAppOpen:
            let app = targetAppName ?? "?"
            return L10n.t("\(app) açıldığında", en: "Next time \(app) opens")
        }
    }
}

struct DailyAppUsage: Codable, Equatable {
    let name: String
    var seconds: Int
}

/// Pippu-inspired context-aware reminders & local-only daily active screen time tracker.
/// - Pauses automatically when user is idle (> 90s without input).
/// - Zero internet, zero analytics, never locks your screen.
final class ReminderManager: ObservableObject {
    static let shared = ReminderManager()

    @Published var rules: [ReminderRule] = [] { didSet { saveRules() } }
    @Published private(set) var todayTotalSeconds: Int = 0
    @Published private(set) var todayUsageByBundle: [String: DailyAppUsage] = [:]

    private let rulesKey = "kalmorRemindersV1"
    private let usageDateKey = "kalmorUsageDateV1"
    private let usageDataKey = "kalmorUsageDataV1"

    private var tickTimer: Timer?
    private var wsObserver: NSObjectProtocol?
    private var elapsedByRule: [UUID: Int] = [:]
    private var snoozedUntil: [UUID: Date] = [:]
    private var saveCounter = 0
    private var cachedDayKey: String = ""
    private static let tickIntervalSeconds = 5
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        loadRules()
        loadTodayUsage()
    }

    func start() {
        guard tickTimer == nil else { return }
        wsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.handleAppActivated(app)
        }

        let t = Timer.scheduledTimer(withTimeInterval: TimeInterval(Self.tickIntervalSeconds), repeats: true) { [weak self] _ in
            self?.tick()
        }
        t.tolerance = 1.0
        tickTimer = t
        Log.tools.info("ReminderManager started (\(self.rules.count) rules, today=\(self.formattedTodayTotal, privacy: .public))")
    }

    func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
        if let wsObserver { NSWorkspace.shared.notificationCenter.removeObserver(wsObserver) }
        wsObserver = nil
    }

    // MARK: - Public helpers

    func addRule(_ rule: ReminderRule) {
        rules.append(rule)
    }

    func deleteRule(_ id: UUID) {
        rules.removeAll { $0.id == id }
        elapsedByRule.removeValue(forKey: id)
        snoozedUntil.removeValue(forKey: id)
    }

    func toggleRule(_ id: UUID) {
        guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[idx].isEnabled.toggle()
        if rules[idx].isEnabled {
            elapsedByRule[id] = 0
            snoozedUntil.removeValue(forKey: id)
        }
    }

    func snooze(_ ruleID: UUID, minutes: Int = 5) {
        snoozedUntil[ruleID] = Date().addingTimeInterval(TimeInterval(minutes * 60))
    }

    func complete(_ rule: ReminderRule) {
        snoozedUntil.removeValue(forKey: rule.id)
        elapsedByRule[rule.id] = 0
        if rule.kind == .onAppOpen, let idx = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[idx].isEnabled = false
        }
    }

    var activeRuleCount: Int { rules.filter(\.isEnabled).count }

    var topAppsToday: [(bundleID: String, name: String, seconds: Int)] {
        todayUsageByBundle
            .map { (bundleID: $0.key, name: $0.value.name, seconds: $0.value.seconds) }
            .sorted { $0.seconds > $1.seconds }
    }

    var formattedTodayTotal: String {
        Self.formatDuration(todayTotalSeconds)
    }

    static func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let h = mins / 60
        let m = mins % 60
        if h > 0 { return L10n.t("\(h) sa \(m) dk", en: "\(h)h \(m)m") }
        return L10n.t("\(m) dk", en: "\(m)m")
    }

    // MARK: - Core 1s Tick & App-Open Trigger

    private func tick() {
        ensureTodayDate()
        // Pause all screen-time & reminder timers if user has been idle > 90 seconds
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 90 else { return }

        guard let front = NSWorkspace.shared.frontmostApplication,
              front.activationPolicy == .regular,
              front.processIdentifier != getpid() else { return }

        let bid = front.bundleIdentifier ?? front.localizedName ?? "unknown"
        let appName = front.localizedName ?? bid

        let step = Self.tickIntervalSeconds
        todayTotalSeconds += step
        var entry = todayUsageByBundle[bid] ?? DailyAppUsage(name: appName, seconds: 0)
        entry.seconds += step
        todayUsageByBundle[bid] = entry

        saveCounter += 1
        if saveCounter >= 12 { // persist once per minute
            saveCounter = 0
            saveTodayUsage()
        }

        let nowDate = Date()
        for rule in rules where rule.isEnabled {
            if let until = snoozedUntil[rule.id] {
                if nowDate >= until {
                    snoozedUntil.removeValue(forKey: rule.id)
                    fire(rule, currentAppName: appName)
                }
                continue
            }

            switch rule.kind {
            case .activeScreenTime:
                let next = (elapsedByRule[rule.id] ?? 0) + step
                elapsedByRule[rule.id] = next
                if next >= rule.intervalMinutes * 60 {
                    elapsedByRule[rule.id] = 0
                    fire(rule, currentAppName: appName)
                }
            case .appDuration:
                guard rule.targetBundleID == bid else { continue }
                let next = (elapsedByRule[rule.id] ?? 0) + step
                elapsedByRule[rule.id] = next
                if next >= rule.intervalMinutes * 60 {
                    elapsedByRule[rule.id] = 0
                    fire(rule, currentAppName: appName)
                }
            case .onAppOpen:
                break
            }
        }
    }

    private func handleAppActivated(_ app: NSRunningApplication) {
        guard app.activationPolicy == .regular, app.processIdentifier != getpid(),
              let bid = app.bundleIdentifier else { return }
        let appName = app.localizedName ?? bid
        for rule in rules where rule.isEnabled && rule.kind == .onAppOpen && rule.targetBundleID == bid {
            if let until = snoozedUntil[rule.id], Date() < until { continue }
            fire(rule, currentAppName: appName)
        }
    }

    private func fire(_ rule: ReminderRule, currentAppName: String) {
        let contextLine: String
        switch rule.kind {
        case .activeScreenTime:
            contextLine = L10n.t("\(currentAppName) 1 dakika bekleyebilir.", en: "\(currentAppName) can wait a minute.")
        case .appDuration:
            contextLine = L10n.t("\(currentAppName) içinde \(rule.intervalMinutes) dk oldu.", en: "You've spent \(rule.intervalMinutes)m in \(currentAppName).")
        case .onAppOpen:
            contextLine = L10n.t("\(currentAppName) açıldığında hatırlatman:", en: "Reminder for opening \(currentAppName):")
        }
        Log.tools.notice("Reminder fired: '\(rule.title, privacy: .public)' (app=\(currentAppName, privacy: .public))")
        ReminderHUD.shared.show(rule: rule, contextLine: contextLine)
    }

    // MARK: - Persistence

    private func loadRules() {
        if let data = UserDefaults.standard.data(forKey: rulesKey),
           let decoded = try? JSONDecoder().decode([ReminderRule].self, from: data) {
            rules = decoded
        }
    }

    private func saveRules() {
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: rulesKey)
        }
    }

    private func todayKey() -> String {
        Self.dayFormatter.string(from: Date())
    }

    private func ensureTodayDate() {
        let key = todayKey()
        if cachedDayKey != key {
            cachedDayKey = key
            if UserDefaults.standard.string(forKey: usageDateKey) != key {
                todayTotalSeconds = 0
                todayUsageByBundle = [:]
                UserDefaults.standard.set(key, forKey: usageDateKey)
                saveTodayUsage()
            }
        }
    }

    private func loadTodayUsage() {
        let key = todayKey()
        guard UserDefaults.standard.string(forKey: usageDateKey) == key,
              let data = UserDefaults.standard.data(forKey: usageDataKey),
              let decoded = try? JSONDecoder().decode([String: DailyAppUsage].self, from: data) else {
            UserDefaults.standard.set(key, forKey: usageDateKey)
            return
        }
        todayUsageByBundle = decoded
        todayTotalSeconds = decoded.values.reduce(0) { $0 + $1.seconds }
    }

    private func saveTodayUsage() {
        UserDefaults.standard.set(todayKey(), forKey: usageDateKey)
        if let data = try? JSONEncoder().encode(todayUsageByBundle) {
            UserDefaults.standard.set(data, forKey: usageDataKey)
        }
    }
}

// MARK: - Non-Activating Liquid Glass Reminder HUD

final class ReminderHUD {
    static let shared = ReminderHUD()
    private var panel: NSPanel?

    func show(rule: ReminderRule, contextLine: String) {
        DispatchQueue.main.async { [weak self] in
            self?.present(rule: rule, contextLine: contextLine)
        }
    }

    private func present(rule: ReminderRule, contextLine: String) {
        let size = NSSize(width: 340, height: 112)
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .statusBar
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel = p
        }
        guard let panel else { return }

        let host = NSHostingView(rootView: ReminderHUDView(
            rule: rule,
            contextLine: contextLine,
            onSnooze: {
                ReminderManager.shared.snooze(rule.id, minutes: 5)
                panel.orderOut(nil)
            },
            onDone: {
                ReminderManager.shared.complete(rule)
                panel.orderOut(nil)
            }
        ))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.maxX - size.width - 18
            let y = vf.maxY - size.height - 20
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }

        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }
}

private struct ReminderHUDView: View {
    let rule: ReminderRule
    let contextLine: String
    let onSnooze: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: rule.kind.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ReadableTint(UIStyle.accent))
                    .frame(width: 24, height: 24)
                    .background(UIStyle.accent.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(contextLine)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(rule.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button(action: onSnooze) {
                    Text(L10n.t("5 dk Ertele", en: "Snooze 5m"))
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 7))

                Button(action: onDone) {
                    Text(L10n.t("Tamam", en: "Done"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(HoverPillButtonStyle(isActive: true, cornerRadius: 7))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .floatingGlassPanel(cornerRadius: 15)
    }
}
