import AppKit
import Combine
import Foundation
import IOKit
import IOKit.ps
import SwiftUI

struct BatterySnapshot {
    let isPresent: Bool
    let percentage: Int              // 0...100
    let isCharging: Bool
    let isPluggedIn: Bool
    let timeRemainingMinutes: Int?   // nil if full or unknown
    let watts: Double?               // positive = charging, negative = discharging
    let adapterWatts: Int?
    let cycleCount: Int?
    let healthPercent: Int?
    let temperatureC: Double?

    var formattedTime: String {
        if isPluggedIn && !isCharging && percentage >= 99 {
            return L10n.t("Tam Şarj", en: "Fully Charged")
        }
        guard let mins = timeRemainingMinutes, mins > 0, mins < 60 * 48 else {
            return isCharging
                ? L10n.t("Şarj oluyor…", en: "Charging…")
                : L10n.t("Hesaplanıyor…", en: "Calculating…")
        }
        let h = mins / 60
        let m = mins % 60
        if isCharging {
            if h > 0 { return L10n.t("\(h) sa \(m) dk tam şarj", en: "\(h)h \(m)m to full") }
            return L10n.t("\(m) dk tam şarj", en: "\(m)m to full")
        } else {
            if h > 0 { return L10n.t("\(h) sa \(m) dk kaldı", en: "\(h)h \(m)m left") }
            return L10n.t("\(m) dk kaldı", en: "\(m)m left")
        }
    }

    var compactTimeBadge: String? {
        guard isPresent else { return nil }
        if isPluggedIn && !isCharging && percentage >= 99 { return "%\(percentage)" }
        if let mins = timeRemainingMinutes, mins > 0, mins < 60 * 48 {
            let h = mins / 60
            let m = mins % 60
            let t = h > 0 ? "\(h)\(L10n.t("s", en: "h")) \(m)\(L10n.t("d", en: "m"))" : "\(m)\(L10n.t("d", en: "m"))"
            return isCharging ? "⚡ \(t)" : t
        }
        return "%\(percentage)"
    }
}

/// Reads real-time battery remaining time, live wattage, health, and cycle count
/// via IOKit (`IOPSCopyPowerSourcesInfo` + `AppleSmartBattery`). Zero private APIs.
final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()

    @Published private(set) var snapshot = BatterySnapshot(
        isPresent: false, percentage: 100, isCharging: false, isPluggedIn: true,
        timeRemainingMinutes: nil, watts: nil, adapterWatts: nil,
        cycleCount: nil, healthPercent: nil, temperatureC: nil
    )

    private var timer: Timer?
    private var powerRunLoopSource: CFRunLoopSource?
    private var lastPluggedIn: Bool?
    private var lastHUDTimestamp: TimeInterval = 0

    func start() {
        refresh(notifyChange: false)
        if powerRunLoopSource == nil {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            if let src = IOPSNotificationCreateRunLoopSource(powerSourceChangedCallback, refcon)?.takeRetainedValue() {
                powerRunLoopSource = src
                CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            }
        }
        guard timer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh(notifyChange: true)
        }
        t.tolerance = 5.0
        timer = t
        Log.tools.info("BatteryMonitor started (\(self.snapshot.percentage)%, \(self.snapshot.formattedTime, privacy: .public))")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let src = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode)
            powerRunLoopSource = nil
        }
    }

    fileprivate func handlePowerSourceNotification() {
        refresh(notifyChange: true)
    }

    func refresh(notifyChange: Bool = false) {
        let smart = readSmartBattery()
        let ps = readPowerSource()

        let present = smart.present || ps.present
        let pct = ps.percentage ?? smart.percentage ?? 100
        let charging = ps.isCharging ?? smart.isCharging ?? false
        let plugged = ps.isPluggedIn ?? smart.isPluggedIn ?? false

        // Prefer macOS power source estimate; fall back to live mAh / |mA| calculation when macOS says "Calculating..."
        var mins = ps.timeRemainingMinutes ?? smart.timeRemainingMinutes
        if mins == nil, let curCap = smart.currentCapacityMAh, let maxCap = smart.maxCapacityMAh,
           let amperage = smart.instantAmperageMA, amperage != 0 {
            if charging && amperage > 0 && maxCap > curCap {
                mins = Int((Double(maxCap - curCap) / Double(amperage)) * 60.0)
            } else if !charging && amperage < 0 && curCap > 0 {
                mins = Int((Double(curCap) / Double(-amperage)) * 60.0)
            }
        }

        let newSnap = BatterySnapshot(
            isPresent: present,
            percentage: max(0, min(100, pct)),
            isCharging: charging,
            isPluggedIn: plugged,
            timeRemainingMinutes: mins,
            watts: smart.watts,
            adapterWatts: smart.adapterWatts,
            cycleCount: smart.cycleCount,
            healthPercent: smart.healthPercent,
            temperatureC: smart.temperatureC
        )
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let previousPlugged = self.lastPluggedIn
            self.snapshot = newSnap
            self.lastPluggedIn = newSnap.isPluggedIn

            if notifyChange, let previousPlugged, previousPlugged != newSnap.isPluggedIn,
               newSnap.isPresent, Settings.shared.powerPeekEnabled {
                let t = now()
                if t - self.lastHUDTimestamp > 1.0 {
                    self.lastHUDTimestamp = t
                    PowerPeekHUD.shared.show(snapshot: newSnap)
                    // Re-read after 1.8s so USB-PD adapter wattage and time-to-full settle.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                        self?.refresh(notifyChange: false)
                        if let updated = self?.snapshot, PowerPeekHUD.shared.isVisible {
                            PowerPeekHUD.shared.show(snapshot: updated)
                        }
                    }
                }
            }
        }
    }

    private struct PSData {
        var present = false
        var percentage: Int?
        var isCharging: Bool?
        var isPluggedIn: Bool?
        var timeRemainingMinutes: Int?
    }

    private func readPowerSource() -> PSData {
        var data = PSData()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return data
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            guard (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            data.present = true
            data.percentage = desc[kIOPSCurrentCapacityKey] as? Int
            data.isCharging = desc[kIOPSIsChargingKey] as? Bool
            data.isPluggedIn = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            if data.isCharging == true, let t = desc[kIOPSTimeToFullChargeKey] as? Int, t > 0 {
                data.timeRemainingMinutes = t
            } else if data.isCharging == false, let t = desc[kIOPSTimeToEmptyKey] as? Int, t > 0 {
                data.timeRemainingMinutes = t
            }
            break
        }
        return data
    }

    private struct SmartData {
        var present = false
        var percentage: Int?
        var isCharging: Bool?
        var isPluggedIn: Bool?
        var timeRemainingMinutes: Int?
        var currentCapacityMAh: Int?
        var maxCapacityMAh: Int?
        var instantAmperageMA: Int?
        var watts: Double?
        var adapterWatts: Int?
        var cycleCount: Int?
        var healthPercent: Int?
        var temperatureC: Double?
    }

    private func readSmartBattery() -> SmartData {
        var out = SmartData()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return out }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return out
        }

        out.present = (props["BatteryInstalled"] as? Bool) ?? true
        out.percentage = props["CurrentCapacity"] as? Int
        out.isCharging = props["IsCharging"] as? Bool
        out.isPluggedIn = props["ExternalConnected"] as? Bool
        out.cycleCount = props["CycleCount"] as? Int

        if let rawCur = props["AppleRawCurrentCapacity"] as? Int { out.currentCapacityMAh = rawCur }
        if let rawMax = props["AppleRawMaxCapacity"] as? Int { out.maxCapacityMAh = rawMax }
        if let design = props["DesignCapacity"] as? Int, let maxCap = out.maxCapacityMAh, design > 0 {
            out.healthPercent = min(100, Int((Double(maxCap) / Double(design) * 100.0).rounded()))
        }

        if let avgTime = props["AvgTimeToEmpty"] as? Int, avgTime > 0, avgTime < 65535, out.isCharging == false {
            out.timeRemainingMinutes = avgTime
        } else if let avgFull = props["AvgTimeToFull"] as? Int, avgFull > 0, avgFull < 65535, out.isCharging == true {
            out.timeRemainingMinutes = avgFull
        }

        if let voltageMV = props["Voltage"] as? Int,
           let ampMA = (props["InstantAmperage"] as? Int) ?? (props["Amperage"] as? Int) {
            out.instantAmperageMA = ampMA
            out.watts = (Double(voltageMV) / 1000.0) * (Double(ampMA) / 1000.0)
        }

        if let adapter = props["AdapterDetails"] as? [String: Any], let w = adapter["Watts"] as? Int {
            out.adapterWatts = w
        }

        if let tempDeciK = props["Temperature"] as? Int, tempDeciK > 0 {
            out.temperatureC = (Double(tempDeciK) / 100.0)
        }

        return out
    }
}

private func powerSourceChangedCallback(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue().handlePowerSourceNotification()
}

// MARK: - 4-Second Charger Connect / Unplug Liquid Glass HUD

final class PowerPeekHUD {
    static let shared = PowerPeekHUD()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private(set) var isVisible = false

    func show(snapshot: BatterySnapshot) {
        DispatchQueue.main.async { [weak self] in
            self?.present(snapshot: snapshot)
        }
    }

    private func present(snapshot: BatterySnapshot) {
        let size = NSSize(width: 310, height: 74)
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

        let host = NSHostingView(rootView: PowerPeekHUDView(snapshot: snapshot))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.minX + 18
            let y = vf.maxY - size.height - 20
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }

        isVisible = true
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak panel] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                panel?.animator().alphaValue = 0
            } completionHandler: {
                panel?.orderOut(nil)
                self?.isVisible = false
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2, execute: work)
    }
}

private struct PowerPeekHUDView: View {
    let snapshot: BatterySnapshot

    private var accentColor: Color {
        if snapshot.isPluggedIn { return UIStyle.Tile.green }
        return snapshot.percentage <= 20 ? UIStyle.amber : UIStyle.accent
    }

    private var titleText: String {
        if snapshot.isPluggedIn {
            if let w = snapshot.adapterWatts, w > 0 {
                return L10n.t("\(w)W Şarj Bağlandı", en: "\(w)W Charger Connected")
            }
            return L10n.t("Şarj Bağlandı", en: "Charger Connected")
        } else {
            return L10n.t("Pil Modu", en: "On Battery")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: snapshot.isPluggedIn ? "bolt.circle.fill" : "battery.75percent")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ReadableTint(accentColor))
                Text(titleText)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text("%\(snapshot.percentage)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(ReadableTint(accentColor))
            }

            HStack(spacing: 6) {
                Text(snapshot.formattedTime)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let w = snapshot.watts, abs(w) >= 0.5 {
                    Text(String(format: "· %+.1f W", w))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .floatingGlassPanel(cornerRadius: 15)
    }
}
