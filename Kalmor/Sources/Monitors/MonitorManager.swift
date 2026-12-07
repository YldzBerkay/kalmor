import AppKit
import Combine
import CoreGraphics

enum DisplayControlMode: String {
    case native    // Built-in / Apple Display via DisplayServices
    case ddc       // External monitor hardware control via Apple Silicon IOAVService DDC/CI
    case software  // Fallback gamma table dimming
}

final class ManagedDisplay: ObservableObject, Identifiable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltin: Bool
    let serialNumber: UInt32

    @Published var controlMode: DisplayControlMode
    @Published var brightness: Double       // 0.0 ... 1.0
    @Published var contrast: Double = 0.5   // 0.0 ... 1.0 (0.5 = neutral for software)
    @Published var warmth: Double = 0.0     // 0.0 ... 1.0 (0.0 = neutral, 1.0 = warm night tint)
    @Published var volume: Double = 0.5     // 0.0 ... 1.0
    @Published var isMuted: Bool = false

    @Published var supportsContrast: Bool = true
    @Published var supportsVolume: Bool = false

    var avService: CFTypeRef?
    var maxBrightnessDDC: UInt16 = 100
    var maxContrastDDC: UInt16 = 100
    var maxVolumeDDC: UInt16 = 100

    init(id: CGDirectDisplayID, name: String, isBuiltin: Bool, serialNumber: UInt32,
         controlMode: DisplayControlMode, brightness: Double) {
        self.id = id
        self.name = name
        self.isBuiltin = isBuiltin
        self.serialNumber = serialNumber
        self.controlMode = controlMode
        self.brightness = brightness
    }

    var badgeText: String {
        switch controlMode {
        case .native:   return "Native"
        case .ddc:      return "DDC"
        case .software: return "Software"
        }
    }
}

/// Discovers connected displays and controls brightness, contrast, and volume
/// (MonitorControl-style: DisplayServices for built-in/Apple, IOAVService DDC/CI for Apple Silicon external,
/// and smooth gamma dimming fallback).
final class MonitorManager: ObservableObject {
    @Published private(set) var displays: [ManagedDisplay] = []

    private let api = DisplayServicesPrivate.shared
    private let ddcQueue = DispatchQueue(label: "dev.kalmor.ddc", qos: .userInitiated)
    private var screenObserver: NSObjectProtocol?
    private var pendingWrites: [String: DispatchWorkItem] = [:]

    func start() {
        for (name, ok) in api.healthReport() {
            Log.monitors.info("\(name, privacy: .public): \(ok ? "ok" : "MISSING", privacy: .public)")
        }
        refresh()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            // Give DCP/IOKit a moment to register newly connected displays.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self?.refresh()
            }
        }
    }

    func stop() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    /// Re-scan all active displays and probe DDC/CI for external monitors.
    func refresh() {
        let screens = NSScreen.screens
        let avServices = api.discoverExternalAVServices()
        let externalCount = screens.filter { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            let id = CGDirectDisplayID(num.uint32Value)
            return !api.canChangeNativeBrightness(id)
        }.count
        var usedServiceIndices = Set<Int>()
        var result: [ManagedDisplay] = []

        for screen in screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let id = CGDirectDisplayID(num.uint32Value)
            let isBuiltin = CGDisplayIsBuiltin(id) != 0
            let serial = CGDisplaySerialNumber(id)
            let vendor = CGDisplayVendorNumber(id)
            let model = CGDisplayModelNumber(id)
            let name = screen.localizedName

            if api.canChangeNativeBrightness(id) {
                let cur = Double(api.getNativeBrightness(id) ?? 0.75)
                let d = ManagedDisplay(id: id, name: name, isBuiltin: isBuiltin, serialNumber: serial,
                                       controlMode: .native, brightness: cur)
                result.append(d)
                Log.monitors.info("display '\(name, privacy: .public)' (#\(id)): native brightness=\(Int((cur * 100).rounded()))%")
            } else {
                // External display: match its exact DCPAVServiceProxy by serial / vendor+model / name
                // so two displays can NEVER share or steal each other's DDC bus.
                let matchedIdx = matchAVService(serial: serial, vendor: vendor, model: model, name: name,
                                                in: avServices, excluding: usedServiceIndices,
                                                allowSingleFallback: externalCount == 1 && avServices.count == 1)
                let d = ManagedDisplay(id: id, name: name, isBuiltin: isBuiltin, serialNumber: serial,
                                       controlMode: .software, brightness: 1.0)
                if let idx = matchedIdx {
                    usedServiceIndices.insert(idx)
                    d.avService = avServices[idx].service
                    Log.monitors.info("display '\(name, privacy: .public)' (#\(id)): matched IOAVService bus=\(avServices[idx].busKey ?? "?", privacy: .public)")
                    probeDDC(for: d)
                } else {
                    Log.monitors.info("display '\(name, privacy: .public)' (#\(id)): no IOAVService match → software dimming")
                }
                result.append(d)
            }
        }

        displays = result
    }

    /// Re-read native brightness values (e.g. right before opening the menu so sliders match macOS).
    func syncNativeReadings() {
        for d in displays where d.controlMode == .native {
            if let v = api.getNativeBrightness(d.id) {
                d.brightness = Double(v)
            }
        }
    }

    /// Display currently containing the mouse pointer (falls back to main display).
    func displayUnderCursor() -> ManagedDisplay? {
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens where NSMouseInRect(mouse, screen.frame, false) {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                let id = CGDirectDisplayID(num.uint32Value)
                if let found = displays.first(where: { $0.id == id }) { return found }
            }
        }
        return displays.first
    }

    var hasExternalDisplay: Bool {
        displays.contains { !$0.isBuiltin }
    }

    // MARK: - Controls

    func setBrightness(_ value: Double, for display: ManagedDisplay, syncOthers: Bool = false) {
        let clamped = max(0.0, min(1.0, value))
        applyBrightness(clamped, to: display)
        if syncOthers {
            for other in displays where other.id != display.id {
                applyBrightness(clamped, to: other)
            }
        }
    }

    func stepBrightness(delta: Double, for display: ManagedDisplay, syncOthers: Bool = false) -> Double {
        if display.controlMode == .native, let live = api.getNativeBrightness(display.id) {
            display.brightness = Double(live)
        }
        let next = max(0.0, min(1.0, display.brightness + delta))
        setBrightness(next, for: display, syncOthers: syncOthers)
        return next
    }

    func setContrast(_ value: Double, for display: ManagedDisplay) {
        let clamped = max(0.0, min(1.0, value))
        display.contrast = clamped
        if display.controlMode == .ddc, let service = display.avService {
            let raw = UInt16((clamped * Double(display.maxContrastDDC)).rounded())
            enqueueDDCWrite(key: "\(display.id)-contrast") { [api] in
                _ = api.writeDDC(service: service, vcp: .contrast, value: raw)
            }
        } else {
            applySoftwarePipeline(for: display)
        }
    }

    func setWarmth(_ value: Double, for display: ManagedDisplay) {
        let clamped = max(0.0, min(1.0, value))
        display.warmth = clamped
        applySoftwarePipeline(for: display)
    }

    /// Switches DDC external monitor input source (VCP 0x60: 0x0F=DP1, 0x10=DP2, 0x11=HDMI1, 0x12=HDMI2, 0x1B=USB-C).
    func setInputSource(_ vcpValue: UInt16, for display: ManagedDisplay) {
        guard display.controlMode == .ddc, let service = display.avService else { return }
        enqueueDDCWrite(key: "\(display.id)-input") { [api] in
            _ = api.writeDDC(service: service, vcp: .inputSource, value: vcpValue)
        }
    }

    /// Restores macOS ColorSync calibration and resets software contrast/warmth (and software brightness) to neutral.
    func resetDisplayColors(for display: ManagedDisplay) {
        display.warmth = 0.0
        if display.controlMode == .software {
            display.brightness = 1.0
            display.contrast = 0.5
        } else if display.controlMode == .native {
            display.contrast = 0.5
        }
        api.restoreColorSync()
        // Re-apply any other display's active software adjustments if needed
        for other in displays where other.id != display.id {
            if other.controlMode == .software || abs(other.contrast - 0.5) >= 0.01 || other.warmth >= 0.01 {
                applySoftwarePipeline(for: other)
            }
        }
    }

    func setVolume(_ value: Double, for display: ManagedDisplay) {
        guard display.controlMode == .ddc, let service = display.avService else { return }
        let clamped = max(0.0, min(1.0, value))
        display.volume = clamped
        if clamped > 0 && display.isMuted { display.isMuted = false }
        let raw = UInt16((clamped * Double(display.maxVolumeDDC)).rounded())
        enqueueDDCWrite(key: "\(display.id)-volume") { [api] in
            _ = api.writeDDC(service: service, vcp: .volume, value: raw)
        }
    }

    func stepVolume(delta: Double, for display: ManagedDisplay) -> Double {
        let next = max(0.0, min(1.0, display.volume + delta))
        setVolume(next, for: display)
        return next
    }

    func toggleMute(for display: ManagedDisplay) -> Bool {
        guard display.controlMode == .ddc, let service = display.avService else { return false }
        display.isMuted.toggle()
        let muted = display.isMuted
        // MCCS VCP 0x8D: 1 = mute, 2 = unmute
        enqueueDDCWrite(key: "\(display.id)-mute") { [api] in
            _ = api.writeDDC(service: service, vcp: .mute, value: muted ? 1 : 2)
        }
        return muted
    }

    // MARK: - Private helpers

    private func applyBrightness(_ value: Double, to display: ManagedDisplay) {
        display.brightness = value
        switch display.controlMode {
        case .native:
            _ = api.setNativeBrightness(display.id, value: Float(value))
        case .ddc:
            guard let service = display.avService else {
                applySoftwarePipeline(for: display)
                return
            }
            let raw = UInt16((value * Double(display.maxBrightnessDDC)).rounded())
            enqueueDDCWrite(key: "\(display.id)-brightness") { [api] in
                _ = api.writeDDC(service: service, vcp: .brightness, value: raw)
            }
        case .software:
            applySoftwarePipeline(for: display)
        }
    }

    private func applySoftwarePipeline(for display: ManagedDisplay) {
        let softBrightness: Float = display.controlMode == .software ? Float(0.15 + 0.85 * display.brightness) : 1.0
        let softContrast: Float = display.controlMode == .ddc ? 0.5 : Float(display.contrast)
        _ = api.applySoftwareColor(display.id, brightness: softBrightness, contrast: softContrast, warmth: Float(display.warmth))
    }

    private func probeDDC(for display: ManagedDisplay) {
        guard let service = display.avService else { return }
        ddcQueue.async { [weak self, weak display] in
            guard let self, let display else { return }
            let bri = self.api.readDDC(service: service, vcp: .brightness)
            let con = self.api.readDDC(service: service, vcp: .contrast, retries: 2)
            let vol = self.api.readDDC(service: service, vcp: .volume, retries: 2)

            DispatchQueue.main.async {
                if let bri {
                    display.controlMode = .ddc
                    display.maxBrightnessDDC = bri.max
                    display.brightness = Double(bri.current) / Double(bri.max)
                    if let con {
                        display.supportsContrast = true
                        display.maxContrastDDC = con.max
                        display.contrast = Double(con.current) / Double(con.max)
                    }
                    if let vol {
                        display.supportsVolume = true
                        display.maxVolumeDDC = vol.max
                        display.volume = Double(vol.current) / Double(vol.max)
                    }
                    Log.monitors.info("display '\(display.name, privacy: .public)' (#\(display.id)): DDC ready (brightness=\(bri.current)/\(bri.max), contrast=\(con != nil), volume=\(vol != nil))")
                } else {
                    display.controlMode = .software
                    Log.monitors.info("display '\(display.name, privacy: .public)' (#\(display.id)): DDC probe failed → software dimming")
                }
            }
        }
    }

    private func matchAVService(serial: UInt32, vendor: UInt32, model: UInt32, name: String,
                                in services: [DisplayServicesPrivate.AVServiceEntry],
                                excluding used: Set<Int>,
                                allowSingleFallback: Bool) -> Int? {
        if serial != 0, let idx = services.indices.first(where: { !used.contains($0) && services[$0].serialNumber == serial }) {
            return idx
        }
        if vendor != 0, model != 0,
           let idx = services.indices.first(where: { !used.contains($0) && services[$0].vendorID == vendor && services[$0].modelID == model }) {
            return idx
        }
        if let idx = services.indices.first(where: { !used.contains($0) && services[$0].productName?.caseInsensitiveCompare(name) == .orderedSame }) {
            return idx
        }
        // Only fall back to the sole unmatched service when there is strictly 1 external display and 1 service.
        // With 2+ displays, blindly assigning an unmatched service would cause one display's DDC slider to control another display!
        if allowSingleFallback {
            return services.indices.first { !used.contains($0) }
        }
        return nil
    }

    /// Debounces rapid slider drags so I2C bus isn't flooded.
    private func enqueueDDCWrite(key: String, work: @escaping () -> Void) {
        pendingWrites[key]?.cancel()
        let item = DispatchWorkItem(block: work)
        pendingWrites[key] = item
        ddcQueue.asyncAfter(deadline: .now() + 0.025, execute: item)
    }
}
