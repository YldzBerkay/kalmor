import Foundation
import CoreGraphics
import IOKit

/// Runtime-resolved private display APIs for Apple Silicon & macOS:
/// 1. `DisplayServices.framework` — native brightness for Built-in & Apple displays.
/// 2. `IOAVService` (IOKit) — Apple Silicon DDC/CI I2C communication with external monitors.
/// 3. Public `CGSetDisplayTransferByTable` — software gamma dimming fallback / sub-zero dimming.
final class DisplayServicesPrivate {
    static let shared = DisplayServicesPrivate()

    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanChangeBrightnessFn = @convention(c) (CGDirectDisplayID) -> Bool

    private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IOAVServiceReadI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOAVServiceWriteI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)

    private func resolve<T>(_ name: String, in handle: UnsafeMutableRawPointer?, as type: T.Type) -> T? {
        if let p = dlsym(Self.rtldDefault, name) ?? handle.flatMap({ dlsym($0, name) }) {
            return unsafeBitCast(p, to: T.self)
        }
        Log.monitors.debug("display symbol missing: \(name, privacy: .public)")
        return nil
    }

    private lazy var _getBrightness = resolve("DisplayServicesGetBrightness", in: Self.displayServices, as: GetBrightnessFn.self)
    private lazy var _setBrightness = resolve("DisplayServicesSetBrightness", in: Self.displayServices, as: SetBrightnessFn.self)
    private lazy var _canChangeBrightness = resolve("DisplayServicesCanChangeBrightness", in: Self.displayServices, as: CanChangeBrightnessFn.self)

    private lazy var _avCreateWithService = resolve("IOAVServiceCreateWithService", in: Self.ioKit, as: IOAVServiceCreateWithServiceFn.self)
    private lazy var _avReadI2C = resolve("IOAVServiceReadI2C", in: Self.ioKit, as: IOAVServiceReadI2CFn.self)
    private lazy var _avWriteI2C = resolve("IOAVServiceWriteI2C", in: Self.ioKit, as: IOAVServiceWriteI2CFn.self)

    var isDisplayServicesAvailable: Bool { _getBrightness != nil && _setBrightness != nil }
    var isArm64DDCAvailable: Bool { _avCreateWithService != nil && _avReadI2C != nil && _avWriteI2C != nil }

    func healthReport() -> [(name: String, ok: Bool)] {
        [
            ("DisplayServicesGetBrightness", _getBrightness != nil),
            ("DisplayServicesSetBrightness", _setBrightness != nil),
            ("IOAVServiceCreateWithService", _avCreateWithService != nil),
            ("IOAVServiceReadI2C", _avReadI2C != nil),
            ("IOAVServiceWriteI2C", _avWriteI2C != nil),
        ]
    }

    // MARK: - Native Apple / Built-in Display Brightness

    func canChangeNativeBrightness(_ displayID: CGDirectDisplayID) -> Bool {
        if let fn = _canChangeBrightness { return fn(displayID) }
        return CGDisplayIsBuiltin(displayID) != 0 && isDisplayServicesAvailable
    }

    func getNativeBrightness(_ displayID: CGDirectDisplayID) -> Float? {
        guard let fn = _getBrightness else { return nil }
        var value: Float = 0
        return fn(displayID, &value) == 0 ? max(0, min(1, value)) : nil
    }

    @discardableResult
    func setNativeBrightness(_ displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let fn = _setBrightness else { return false }
        let clamped = max(0, min(1, value))
        return fn(displayID, clamped) == 0
    }

    // MARK: - ColorSync-Preserving Software Gamma, Contrast & Warmth

    private struct GammaTable {
        let red: [CGGammaValue]
        let green: [CGGammaValue]
        let blue: [CGGammaValue]
    }

    private var originalGammaTables: [CGDirectDisplayID: GammaTable] = [:]

    /// Captures the display's calibrated ColorSync 256-entry LUT before any software adjustment.
    private func baselineGamma(for displayID: CGDirectDisplayID) -> GammaTable {
        if let cached = originalGammaTables[displayID] { return cached }
        let cap: UInt32 = 256
        var r = [CGGammaValue](repeating: 0, count: Int(cap))
        var g = [CGGammaValue](repeating: 0, count: Int(cap))
        var b = [CGGammaValue](repeating: 0, count: Int(cap))
        var count: UInt32 = 0
        if CGGetDisplayTransferByTable(displayID, cap, &r, &g, &b, &count) == .success, count >= 2 {
            let n = Int(count)
            let table = GammaTable(red: Array(r.prefix(n)), green: Array(g.prefix(n)), blue: Array(b.prefix(n)))
            originalGammaTables[displayID] = table
            return table
        }
        // Identity fallback if macOS couldn't read LUT
        let n = 256
        let id = (0..<n).map { CGGammaValue($0) / CGGammaValue(n - 1) }
        return GammaTable(red: id, green: id, blue: id)
    }

    /// Applies software brightness (0.15...1.0), contrast (0.0...1.0, 0.5 = neutral), and warmth (0.0...1.0)
    /// on top of the display's original calibrated ColorSync LUT so colors and contrast are never washed out.
    @discardableResult
    func applySoftwareColor(_ displayID: CGDirectDisplayID, brightness: Float, contrast: Float, warmth: Float) -> Bool {
        let bClamped = max(0.15, min(1.0, brightness))
        let cClamped = max(0.0, min(1.0, contrast))
        let wClamped = max(0.0, min(1.0, warmth))

        let isNeutral = (bClamped >= 0.999) && (abs(cClamped - 0.5) < 0.01) && (wClamped < 0.01)
        if isNeutral {
            if let orig = originalGammaTables.removeValue(forKey: displayID) {
                var r = orig.red, g = orig.green, b = orig.blue
                return CGSetDisplayTransferByTable(displayID, UInt32(r.count), &r, &g, &b) == .success
            }
            return true
        }

        let base = baselineGamma(for: displayID)
        // Contrast gain: 0.5 -> 1.0 (neutral), 0.0 -> 0.55 (softer), 1.0 -> 1.45 (punchier)
        let contrastGain: Float = 1.0 + (cClamped - 0.5) * 0.9
        // Warmth: gently reduces green (up to -14%) and blue (up to -42%) for comfortable night tint
        let rScale: Float = bClamped
        let gScale: Float = bClamped * (1.0 - 0.14 * wClamped)
        let bScale: Float = bClamped * (1.0 - 0.42 * wClamped)

        func transform(_ v: CGGammaValue, scale: Float) -> CGGammaValue {
            let contrasted = (v - 0.5) * contrastGain + 0.5
            return max(0.0, min(1.0, contrasted)) * scale
        }

        var red = base.red.map { transform($0, scale: rScale) }
        var green = base.green.map { transform($0, scale: gScale) }
        var blue = base.blue.map { transform($0, scale: bScale) }
        return CGSetDisplayTransferByTable(displayID, UInt32(red.count), &red, &green, &blue) == .success
    }

    /// Restores macOS ColorSync ICC calibration for all displays and clears cached software LUTs.
    func restoreColorSync() {
        originalGammaTables.removeAll()
        CGDisplayRestoreColorSyncSettings()
    }

    // MARK: - Apple Silicon DDC/CI via IOAVService

    /// Standard MCCS VCP codes used by external monitors.
    enum VCP: UInt8 {
        case brightness  = 0x10
        case contrast    = 0x12
        case inputSource = 0x60
        case volume      = 0x62
        case mute        = 0x8D
    }

    struct AVServiceEntry {
        let service: CFTypeRef
        let location: String
        let busKey: String?
        let productName: String?
        let vendorID: UInt32?
        let modelID: UInt32?
        let serialNumber: UInt32?
    }

    private struct FramebufferDisplayMeta {
        let productName: String?
        let vendorID: UInt32?
        let modelID: UInt32?
        let serialNumber: UInt32?
    }

    /// Maps Apple Silicon display bus keys (`dispext0`, `dispext1`, …) to their EDID/ProductAttributes
    /// read from `IOMobileFramebufferShim`, since `DisplayAttributes` lives on the framebuffer sibling
    /// rather than as an ancestor of `DCPAVServiceProxy`.
    private func discoverFramebufferMetadataByBus() -> [String: FramebufferDisplayMeta] {
        var map: [String: FramebufferDisplayMeta] = [:]
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &it) == KERN_SUCCESS else {
            return map
        }
        defer { IOObjectRelease(it) }

        while case let entry = IOIteratorNext(it), entry != 0 {
            defer { IOObjectRelease(entry) }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(parent) }

            var nameBuf = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(parent, &nameBuf)
            let rawParent = String(cString: nameBuf)
            let busKey = rawParent.split(separator: "@").first.map(String.init) ?? rawParent
            guard busKey.hasPrefix("dispext") else { continue }

            guard let attrs = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let prod = attrs["ProductAttributes"] as? [String: Any], !prod.isEmpty else {
                continue
            }

            let productName = prod["ProductName"] as? String
            let vendorID = (prod["LegacyManufacturerID"] as? NSNumber)?.uint32Value
            let rawModel = (prod["ProductID"] as? NSNumber)?.uint64Value
            let modelID = rawModel.map { UInt32($0 & 0xFFFF) }
            let serialNumber = (prod["SerialNumber"] as? NSNumber)?.uint32Value

            map[busKey] = FramebufferDisplayMeta(
                productName: productName,
                vendorID: vendorID,
                modelID: modelID,
                serialNumber: serialNumber
            )
        }
        return map
    }

    /// Extracts the display bus key (`dispext0`, `dispext1`, …) from a `DCPAVServiceProxy` ancestor chain.
    private func busKeyForAVService(_ entry: io_registry_entry_t) -> String? {
        var cur = entry
        var owned: [io_registry_entry_t] = []
        defer { owned.forEach { IOObjectRelease($0) } }

        for _ in 0..<8 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            owned.append(parent)
            var nameBuf = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(parent, &nameBuf)
            let name = String(cString: nameBuf)
            let token = name.split(whereSeparator: { $0 == ":" || $0 == "@" }).first.map(String.init) ?? name
            if token.hasPrefix("dispext") { return token }
            if token.hasPrefix("dcpext") { return token.replacingOccurrences(of: "dcpext", with: "dispext") }
            cur = parent
        }
        return nil
    }

    /// Discovers external Apple Silicon `DCPAVServiceProxy` entries in the IOKit registry.
    func discoverExternalAVServices() -> [AVServiceEntry] {
        guard let createFn = _avCreateWithService else { return [] }
        let fbMeta = discoverFramebufferMetadataByBus()

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [AVServiceEntry] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }

            let locRef = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            let location = (locRef as? String) ?? ""
            guard location == "External" else { continue }

            guard let avService = createFn(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }

            let busKey = busKeyForAVService(entry)
            var productName = busKey.flatMap { fbMeta[$0]?.productName }
            var vendorID = busKey.flatMap { fbMeta[$0]?.vendorID }
            var modelID = busKey.flatMap { fbMeta[$0]?.modelID }
            var serialNumber = busKey.flatMap { fbMeta[$0]?.serialNumber }

            // Fallback: also check parent DisplayAttributes if present on some macOS/SoC revisions.
            if productName == nil && serialNumber == nil,
               let attrs = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, "DisplayAttributes" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any],
               let prodAttrs = attrs["ProductAttributes"] as? [String: Any] {
                productName = prodAttrs["ProductName"] as? String
                vendorID = vendorID ?? (prodAttrs["LegacyManufacturerID"] as? NSNumber)?.uint32Value
                if modelID == nil, let rawModel = (prodAttrs["ProductID"] as? NSNumber)?.uint64Value {
                    modelID = UInt32(rawModel & 0xFFFF)
                }
                serialNumber = serialNumber ?? (prodAttrs["SerialNumber"] as? NSNumber)?.uint32Value
            }

            results.append(AVServiceEntry(
                service: avService,
                location: location,
                busKey: busKey,
                productName: productName,
                vendorID: vendorID,
                modelID: modelID,
                serialNumber: serialNumber
            ))
        }
        return results
    }

    /// Write a DDC/CI VCP value (0...maxValue) over I2C to an Apple Silicon external display.
    func writeDDC(service: CFTypeRef, vcp: VCP, value: UInt16, retries: Int = 3) -> Bool {
        guard let writeFn = _avWriteI2C else { return false }
        let chipAddress: UInt32 = 0x37
        let dataAddress: UInt32 = 0x51

        let high = UInt8((value >> 8) & 0xFF)
        let low  = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, vcp.rawValue, high, low, 0x00]
        var checksum: UInt8 = UInt8((chipAddress << 1) & 0xFF) ^ UInt8(dataAddress & 0xFF)
        for i in 0..<(packet.count - 1) { checksum ^= packet[i] }
        packet[packet.count - 1] = checksum

        for attempt in 0..<retries {
            let status = packet.withUnsafeMutableBytes { ptr -> IOReturn in
                writeFn(service, chipAddress, dataAddress, ptr.baseAddress!, UInt32(ptr.count))
            }
            if status == KERN_SUCCESS {
                usleep(10_000) // 10 ms settle
                return true
            }
            if attempt + 1 < retries { usleep(20_000) }
        }
        return false
    }

    /// Read a DDC/CI VCP current & max value over I2C from an Apple Silicon external display.
    func readDDC(service: CFTypeRef, vcp: VCP, retries: Int = 3) -> (current: UInt16, max: UInt16)? {
        guard let writeFn = _avWriteI2C, let readFn = _avReadI2C else { return nil }
        let chipAddress: UInt32 = 0x37
        let dataAddress: UInt32 = 0x51

        var request: [UInt8] = [0x82, 0x01, vcp.rawValue, 0x00]
        var checksum: UInt8 = UInt8((chipAddress << 1) & 0xFF) ^ UInt8(dataAddress & 0xFF)
        for i in 0..<(request.count - 1) { checksum ^= request[i] }
        request[request.count - 1] = checksum

        var reply = [UInt8](repeating: 0, count: 12)
        for attempt in 0..<retries {
            let wStatus = request.withUnsafeMutableBytes { ptr -> IOReturn in
                writeFn(service, chipAddress, dataAddress, ptr.baseAddress!, UInt32(ptr.count))
            }
            if wStatus != KERN_SUCCESS {
                if attempt + 1 < retries { usleep(25_000) }
                continue
            }
            usleep(45_000) // DDC/CI spec requires >= 40 ms between write and read
            let rStatus = reply.withUnsafeMutableBytes { ptr -> IOReturn in
                readFn(service, chipAddress, 0, ptr.baseAddress!, UInt32(ptr.count))
            }
            if rStatus == KERN_SUCCESS, reply[2] == 0x02, reply[4] == vcp.rawValue {
                let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
                let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])
                if maxVal > 0 { return (min(curVal, maxVal), maxVal) }
            }
            if attempt + 1 < retries { usleep(30_000) }
        }
        return nil
    }
}
