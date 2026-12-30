import AudioToolbox
import CoreAudio
import Foundation

struct AudioOutputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let transport: UInt32

    var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return "hifispeaker.fill"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "display"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        default:
            return "hifispeaker"
        }
    }
}

/// The Mac's sound output (the one in Control Center): current device, volume and mute, through public CoreAudio.
/// Separate from `ManagedDisplay.volume`, which is a monitor's own speaker level over DDC/CI.
/// Listens for changes only between `start()` and `stop()`, i.e. while its card is on screen.
final class SystemAudio: ObservableObject {
    static let shared = SystemAudio()

    @Published private(set) var outputs: [AudioOutputDevice] = []
    @Published private(set) var currentID = AudioDeviceID(kAudioObjectUnknown)
    @Published private(set) var volume: Double = 0
    @Published private(set) var isMuted = false
    /// False for outputs with a fixed level, such as most HDMI/DisplayPort monitors.
    @Published private(set) var canSetVolume = false
    @Published private(set) var canMute = false

    private var isListening = false
    private var listenedDevice = AudioDeviceID(kAudioObjectUnknown)

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let systemProperties = [
        address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal),
        address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal),
    ]
    private static let volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    private static let muteAddress = address(kAudioDevicePropertyMute)

    /// CoreAudio calls this on its own thread. A plain function (not a block) so removal matches by pointer.
    private static let listener: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async { SystemAudio.shared.refresh() }
        return noErr
    }

    var currentDevice: AudioOutputDevice? { outputs.first { $0.id == currentID } }

    private init() {}

    func start() {
        if !isListening {
            isListening = true
            for var addr in Self.systemProperties {
                AudioObjectAddPropertyListener(Self.system, &addr, Self.listener, nil)
            }
        }
        refresh()
    }

    func stop() {
        guard isListening else { return }
        isListening = false
        for var addr in Self.systemProperties {
            AudioObjectRemovePropertyListener(Self.system, &addr, Self.listener, nil)
        }
        listen(to: AudioDeviceID(kAudioObjectUnknown))
    }

    func refresh() {
        let devices = Self.outputDevices()
        if devices != outputs { outputs = devices }

        let device: AudioDeviceID = Self.read(Self.system, Self.systemProperties[1]) ?? AudioDeviceID(kAudioObjectUnknown)
        if device != currentID { currentID = device }
        if isListening { listen(to: device) }

        let level: Float32? = Self.read(device, Self.volumeAddress)
        let settable = level != nil && Self.isSettable(device, Self.volumeAddress)
        if settable != canSetVolume { canSetVolume = settable }
        let newVolume = Double(level ?? 0)
        if newVolume != volume { volume = newVolume }

        let mute: UInt32? = Self.read(device, Self.muteAddress)
        let mutable = mute != nil && Self.isSettable(device, Self.muteAddress)
        if mutable != canMute { canMute = mutable }
        let muted = mute == 1
        if muted != isMuted { isMuted = muted }
    }

    func setVolume(_ value: Double) {
        guard canSetVolume else { return }
        let clamped = max(0, min(1, value))
        guard Self.write(currentID, Self.volumeAddress, Float32(clamped)) else { return }
        volume = clamped
        if clamped > 0, isMuted { setMuted(false) }
    }

    func toggleMute() { setMuted(!isMuted) }

    func selectOutput(_ device: AudioOutputDevice) {
        guard device.id != currentID else { return }
        _ = Self.write(Self.system, Self.systemProperties[1], device.id)
        refresh()
    }

    // MARK: - Private helpers

    private func setMuted(_ muted: Bool) {
        guard canMute, Self.write(currentID, Self.muteAddress, UInt32(muted ? 1 : 0)) else { return }
        isMuted = muted
    }

    /// Moves the volume/mute listeners to `device` (or just removes them for the unknown device).
    private func listen(to device: AudioDeviceID) {
        guard device != listenedDevice else { return }
        let unknown = AudioDeviceID(kAudioObjectUnknown)
        for var addr in [Self.volumeAddress, Self.muteAddress] {
            if listenedDevice != unknown {
                AudioObjectRemovePropertyListener(listenedDevice, &addr, Self.listener, nil)
            }
            if device != unknown {
                AudioObjectAddPropertyListener(device, &addr, Self.listener, nil)
            }
        }
        listenedDevice = device
    }

    /// Devices macOS itself offers as a sound output.
    private static func outputDevices() -> [AudioOutputDevice] {
        var addr = systemProperties[0]
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }

        // The list can shrink between the two calls.
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap { id in
            let selectable: UInt32? = read(id, address(kAudioDevicePropertyDeviceCanBeDefaultDevice))
            let hidden: UInt32? = read(id, address(kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal))
            guard selectable == 1, hidden != 1, let name = name(of: id) else { return nil }
            let transport: UInt32? = read(id, address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal))
            return AudioOutputDevice(id: id, name: name, transport: transport ?? 0)
        }
    }

    private static func name(of id: AudioObjectID) -> String? {
        var addr = address(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T: Numeric & BitwiseCopyable>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> T? {
        var addr = address
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func write<T: Numeric & BitwiseCopyable>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var addr = address
        var value = value
        let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &value)
        if status != noErr { Log.monitors.error("audio: write \(address.mSelector) on #\(id) failed (\(status))") }
        return status == noErr
    }

    private static func isSettable(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }
}
