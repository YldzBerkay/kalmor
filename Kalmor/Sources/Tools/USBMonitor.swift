import AppKit
import Combine
import IOKit
import IOKit.usb
import SwiftUI

struct ConnectedUSBDevice: Identifiable, Equatable {
    let id: UInt64           // IORegistry entry ID
    let name: String
    let vendor: String?
    let speedCode: Int       // IOKit USBSpeed: 0=1.5M, 1=12M, 2=480M, 3=5G, 4=10G, 5=20G, 6=40G
    let volumeURL: URL?      // Mounted external volume if this device is a drive

    var speedLabel: String {
        switch speedCode {
        case 0: return "1.5 Mbps · USB 1.0"
        case 1: return "12 Mbps · USB 1.1"
        case 2: return "480 Mbps · USB 2.0"
        case 3: return "5 Gbps · USB 3.0"
        case 4: return "10 Gbps · USB 3.2"
        case 5: return "20 Gbps · USB 3.2x2"
        case 6: return "40 Gbps · USB4 / TB"
        default: return L10n.t("Bilinmeyen Hız", en: "Unknown Speed")
        }
    }

    var isSlowCable: Bool { speedCode <= 2 }

    /// Real-world ~70% protocol efficiency estimate for transferring a 10 GB file.
    var copy10GBEstimate: String {
        let mbPerSec: Double
        switch speedCode {
        case 0: mbPerSec = 0.12
        case 1: mbPerSec = 1.0
        case 2: mbPerSec = 38.0
        case 3: mbPerSec = 420.0
        case 4: mbPerSec = 880.0
        case 5: mbPerSec = 1650.0
        case 6: mbPerSec = 2800.0
        default: return ""
        }
        let secs = Int((10_240.0 / mbPerSec).rounded())
        if secs < 60 { return L10n.t("10 GB ≈ \(secs) sn", en: "10 GB ≈ \(secs)s") }
        let mins = secs / 60
        let rem = secs % 60
        return rem > 0 ? L10n.t("10 GB ≈ \(mins) dk \(rem) sn", en: "10 GB ≈ \(mins)m \(rem)s")
                       : L10n.t("10 GB ≈ \(mins) dk", en: "10 GB ≈ \(mins)m")
    }
}

/// CablePeek-style event-driven USB-C / Thunderbolt link speed monitor using public IOKit.
/// Detects newly plugged devices with 0% idle CPU and shows a 4-second Liquid Glass HUD pill
/// with negotiated link speed, 10 GB copy estimate, and 1-click Eject for drives.
final class USBMonitor: ObservableObject {
    static let shared = USBMonitor()

    @Published private(set) var devices: [ConnectedUSBDevice] = []

    private var notifyPort: IONotificationPortRef?
    private var addedIter: io_iterator_t = 0
    private var removedIter: io_iterator_t = 0
    private var knownIDs = Set<UInt64>()
    private var isBootstrapped = false

    /// Internal Apple devices we skip (trackpad, keyboard, Touch ID, internal hubs).
    private static let ignoredNameSubstrings = [
        "Apple Internal", "Bluetooth", "Touch Bar", "FaceTime", "Headset", "Backlight", "Ambient Light", "Root Hub"
    ]

    func start() {
        guard notifyPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let matchAdd = IOServiceMatching("IOUSBHostDevice")
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matchAdd, usbAddedCallback, refcon, &addedIter)
        drainAdded(notifyNew: false) // initial snapshot without popping HUDs

        let matchRem = IOServiceMatching("IOUSBHostDevice")
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification, matchRem, usbRemovedCallback, refcon, &removedIter)
        drainRemoved()

        isBootstrapped = true
        refreshConnectedList()
        Log.tools.info("USBMonitor started (\(self.devices.count) external USB devices)")
    }

    func stop() {
        if addedIter != 0 { IOObjectRelease(addedIter); addedIter = 0 }
        if removedIter != 0 { IOObjectRelease(removedIter); removedIter = 0 }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
    }

    func eject(_ device: ConnectedUSBDevice) {
        guard let url = device.volumeURL else { return }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            Log.tools.info("USBMonitor ejected '\(device.name, privacy: .public)'")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.refreshConnectedList()
            }
        } catch {
            Log.tools.error("USBMonitor eject failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    fileprivate func drainAdded(notifyNew: Bool) {
        var newlyAdded: [ConnectedUSBDevice] = []
        while case let service = IOIteratorNext(addedIter), service != 0 {
            defer { IOObjectRelease(service) }
            if let dev = parseDevice(service) {
                if !knownIDs.contains(dev.id) {
                    knownIDs.insert(dev.id)
                    if notifyNew && isBootstrapped {
                        newlyAdded.append(dev)
                    }
                }
            }
        }
        if notifyNew && isBootstrapped {
            refreshConnectedList()
            BatteryMonitor.shared.refresh(notifyChange: false)
            if Settings.shared.usbSpeedPeekEnabled, let first = newlyAdded.first {
                // Re-check after 1.1s so mounted drive volumes (SSD/USB) and updated battery draw settle.
                USBPeekHUD.shared.show(device: first)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                    self?.refreshConnectedList()
                    BatteryMonitor.shared.refresh(notifyChange: false)
                    if let updated = self?.devices.first(where: { $0.id == first.id }), updated.volumeURL != nil {
                        USBPeekHUD.shared.show(device: updated)
                    }
                }
            }
        }
    }

    fileprivate func drainRemoved() {
        var changed = false
        while case let service = IOIteratorNext(removedIter), service != 0 {
            defer { IOObjectRelease(service) }
            var eid: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &eid) == KERN_SUCCESS {
                knownIDs.remove(eid)
                changed = true
            }
        }
        if changed && isBootstrapped {
            refreshConnectedList()
        }
    }

    func refreshConnectedList() {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iter) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iter) }

        var found: [ConnectedUSBDevice] = []
        while case let service = IOIteratorNext(iter), service != 0 {
            defer { IOObjectRelease(service) }
            if let dev = parseDevice(service) {
                found.append(dev)
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.devices = found
        }
    }

    private func parseDevice(_ service: io_service_t) -> ConnectedUSBDevice? {
        var eid: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &eid) == KERN_SUCCESS else { return nil }

        // Skip built-in devices
        if let builtIn = IORegistryEntryCreateCFProperty(service, "Built-In" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool, builtIn {
            return nil
        }

        let prodName = (IORegistryEntryCreateCFProperty(service, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String)
            ?? (IORegistryEntryCreateCFProperty(service, "kUSBProductString" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String)
        let vendorName = (IORegistryEntryCreateCFProperty(service, "USB Vendor Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String)
            ?? (IORegistryEntryCreateCFProperty(service, "kUSBVendorString" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String)

        guard let name = prodName, !name.isEmpty else { return nil }
        for skip in Self.ignoredNameSubstrings where name.localizedCaseInsensitiveContains(skip) {
            return nil
        }

        let speed = (IORegistryEntryCreateCFProperty(service, "USBSpeed" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue ?? -1
        guard speed >= 0 else { return nil }

        // Check if any removable external volume matches this device
        let volumeURL = matchingExternalVolume(for: name)

        return ConnectedUSBDevice(id: eid, name: name, vendor: vendorName, speedCode: speed, volumeURL: volumeURL)
    }

    private func matchingExternalVolume(for deviceName: String) -> URL? {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        guard let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return nil
        }
        let external = vols.filter { url in
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let isInternal = vals?.volumeIsInternal ?? true
            return !isInternal
        }
        if external.count == 1 { return external.first }
        return external.first { url in
            let vName = (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? ""
            return !vName.isEmpty && (deviceName.localizedCaseInsensitiveContains(vName) || vName.localizedCaseInsensitiveContains(deviceName))
        }
    }
}

private func usbAddedCallback(_ refcon: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    guard let refcon else { return }
    Unmanaged<USBMonitor>.fromOpaque(refcon).takeUnretainedValue().drainAdded(notifyNew: true)
}

private func usbRemovedCallback(_ refcon: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    guard let refcon else { return }
    Unmanaged<USBMonitor>.fromOpaque(refcon).takeUnretainedValue().drainRemoved()
}

// MARK: - 4-Second CablePeek-Style Liquid Glass HUD Pill

final class USBPeekHUD {
    static let shared = USBPeekHUD()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(device: ConnectedUSBDevice) {
        DispatchQueue.main.async { [weak self] in
            self?.present(device: device)
        }
    }

    private func present(device: ConnectedUSBDevice) {
        let battery = BatteryMonitor.shared.snapshot
        let extraRows = (device.isSlowCable ? 1 : 0) + (battery.isPresent ? 1 : 0)
        let size = NSSize(width: 316, height: extraRows >= 2 ? 106 : (extraRows == 1 ? 88 : 74))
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

        let host = NSHostingView(rootView: USBPeekHUDView(device: device, battery: battery) {
            USBMonitor.shared.eject(device)
            panel.orderOut(nil)
        })
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let x = vf.minX + 18
            let y = vf.maxY - size.height - 20
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }

        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak panel] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                panel?.animator().alphaValue = 0
            } completionHandler: {
                panel?.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2, execute: work)
    }
}

private struct USBPeekHUDView: View {
    let device: ConnectedUSBDevice
    let battery: BatterySnapshot
    let onEject: () -> Void

    private var accentColor: Color {
        if device.isSlowCable { return UIStyle.amber }
        if device.speedCode >= 6 { return UIStyle.accent }
        return UIStyle.Tile.green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: device.isSlowCable ? "exclamationmark.triangle.fill" : "bolt.horizontal.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ReadableTint(accentColor))
                Text(device.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if device.volumeURL != nil {
                    Button(action: onEject) {
                        Image(systemName: "eject.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(HoverPillButtonStyle(restingFill: true, cornerRadius: 12))
                    .help(L10n.t("Diski Çıkar", en: "Eject Drive"))
                }
            }

            HStack(spacing: 6) {
                Text(device.speedLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ReadableTint(accentColor))
                if !device.copy10GBEstimate.isEmpty {
                    Text("· \(device.copy10GBEstimate)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if battery.isPresent {
                HStack(spacing: 5) {
                    Image(systemName: battery.isPluggedIn ? "bolt.fill" : "battery.75percent")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(battery.isPluggedIn ? .green : (battery.percentage <= 20 ? .orange : .secondary))
                    Text("%\(battery.percentage) · \(battery.formattedTime)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if device.isSlowCable {
                Text(L10n.t("Yavaş USB 2.0 kablo/port algılandı", en: "Slow USB 2.0 cable or port detected"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .floatingGlassPanel(cornerRadius: 15)
    }
}
