import Foundation
import ObjectiveC

/// Built-in keyboard backlight, through CoreBrightness's private `KeyboardBrightnessClient`.
///
/// There is no public API for this. The class and its methods are looked up at runtime; if a macOS
/// update removes or changes them, `isAvailable` stays false and the UI simply doesn't show the control.
final class KeyboardBacklight: ObservableObject {
    static let shared = KeyboardBacklight()

    /// 0…1, as macOS's own Control Center slider shows it.
    @Published private(set) var brightness: Double = 0
    /// macOS adjusts the backlight to ambient light.
    @Published private(set) var autoBrightness = false
    @Published private(set) var isAvailable = false
    /// Auto-brightness is on and macOS is keeping the keys dark because the room is bright.
    @Published private(set) var heldOffByAmbientLight = false

    private typealias GetFloat = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias GetBool = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias SetFloat = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias SetBool = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private var client: NSObject?
    private var keyboardID: UInt64 = 0
    private var getBrightness: GetFloat?
    private var setBrightnessFn: SetFloat?
    private var getAuto: GetBool?
    private var setAuto: SetBool?

    private let selGet = NSSelectorFromString("brightnessForKeyboard:")
    private let selSet = NSSelectorFromString("setBrightness:forKeyboard:")
    private let selGetAuto = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
    private let selSetAuto = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
    private let selIDs = NSSelectorFromString("copyKeyboardBacklightIDs")
    private let selBuiltIn = NSSelectorFromString("isKeyboardBuiltIn:")

    private init() {
        load()
        refresh()
    }

    private func load() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            Log.monitors.info("keyboard backlight: CoreBrightness client not found")
            return
        }
        let c = cls.init()
        for sel in [selGet, selSet, selIDs] where !c.responds(to: sel) {
            Log.monitors.info("keyboard backlight: \(NSStringFromSelector(sel), privacy: .public) missing")
            return
        }
        guard let ids = c.perform(selIDs)?.takeRetainedValue() as? [NSNumber], !ids.isEmpty else {
            Log.monitors.info("keyboard backlight: no backlit keyboard")
            return
        }
        // Prefer the built-in keyboard when several are listed.
        var chosen = ids[0].uint64Value
        if c.responds(to: selBuiltIn) {
            let isBuiltIn = unsafeBitCast(class_getMethodImplementation(cls, selBuiltIn), to: GetBool.self)
            if let builtIn = ids.first(where: { isBuiltIn(c, selBuiltIn, $0.uint64Value) }) { chosen = builtIn.uint64Value }
        }
        keyboardID = chosen
        getBrightness = unsafeBitCast(class_getMethodImplementation(cls, selGet), to: GetFloat.self)
        setBrightnessFn = unsafeBitCast(class_getMethodImplementation(cls, selSet), to: SetFloat.self)
        if c.responds(to: selGetAuto), c.responds(to: selSetAuto) {
            getAuto = unsafeBitCast(class_getMethodImplementation(cls, selGetAuto), to: GetBool.self)
            setAuto = unsafeBitCast(class_getMethodImplementation(cls, selSetAuto), to: SetBool.self)
        }
        client = c
        isAvailable = true
    }

    /// Re-read from macOS (the brightness keys, Control Center or auto-brightness may have changed it).
    func refresh() {
        guard let client, let getBrightness else { return }
        let b = Double(getBrightness(client, selGet, keyboardID))
        if abs(b - brightness) > 0.001 { brightness = min(max(b, 0), 1) }
        if let getAuto {
            let a = getAuto(client, selGetAuto, keyboardID)
            if a != autoBrightness { autoBrightness = a }
        }
        let held = autoBrightness && brightness < 0.005
        if held != heldOffByAmbientLight { heldOffByAmbientLight = held }
    }

    func setBrightness(_ value: Double) {
        guard let client, let setBrightnessFn else { return }
        let v = min(max(value, 0), 1)
        // With auto-brightness on, macOS ignores the level it is given whenever the room is bright and
        // keeps the keys dark. A level the user picks by hand must win, so auto goes off first.
        if autoBrightness, let setAuto, setAuto(client, selSetAuto, false, keyboardID) {
            autoBrightness = false
        }
        brightness = v
        if !setBrightnessFn(client, selSet, Float(v), keyboardID) {
            Log.monitors.error("keyboard backlight: setting brightness failed")
        }
    }

    var supportsAutoBrightness: Bool { setAuto != nil }

    func setAutoBrightness(_ on: Bool) {
        guard let client, let setAuto else { return }
        autoBrightness = on
        if !setAuto(client, selSetAuto, on, keyboardID) {
            Log.monitors.error("keyboard backlight: setting auto-brightness failed")
        }
        refresh()
    }
}
