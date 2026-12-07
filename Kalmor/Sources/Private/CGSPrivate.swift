import Foundation
import CoreGraphics
import ApplicationServices

typealias CGSConnectionID = Int32
typealias CGSSpaceID = UInt64

/// THE ONLY FILE THAT TOUCHES PRIVATE APIs.
///
/// Every symbol is resolved lazily at runtime with `dlsym` (first the CGS name, then the SkyLight
/// `SLS` alias). Nothing is linked, so a symbol that disappears in a future macOS release makes the
/// matching method return `nil`/`false` instead of crashing at launch. To replace an API, change it
/// here only; the rest of the app talks to the small Swift surface below.
final class CGSPrivate {
    static let shared = CGSPrivate()

    // MARK: C signatures
    private typealias MainConnectionFn            = @convention(c) () -> CGSConnectionID
    private typealias GetActiveSpaceFn            = @convention(c) (CGSConnectionID) -> CGSSpaceID
    private typealias CopyManagedDisplaySpacesFn  = @convention(c) (CGSConnectionID) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn      = @convention(c) (CGSConnectionID, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias MoveWindowsToManagedSpaceFn = @convention(c) (CGSConnectionID, CFArray, CGSSpaceID) -> Void
    private typealias SetCurrentSpaceFn           = @convention(c) (CGSConnectionID, CFString, CGSSpaceID) -> Void
    private typealias CopyMenuBarDisplayFn        = @convention(c) (CGSConnectionID) -> Unmanaged<CFString>?
    private typealias AXGetWindowFn               = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    /// Mask for CGSCopySpacesForWindows: include current, other and user spaces.
    private let allSpacesMask: Int32 = 0x7

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static let hiServices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_LAZY)

    private func resolve<T>(_ names: [String], as type: T.Type) -> T? {
        for name in names {
            if let p = dlsym(Self.rtldDefault, name)
                ?? Self.skyLight.flatMap({ dlsym($0, name) })
                ?? Self.hiServices.flatMap({ dlsym($0, name) }) {
                Log.cgs.debug("resolved \(name, privacy: .public)")
                return unsafeBitCast(p, to: T.self)
            }
        }
        Log.cgs.error("private symbol missing: \(names.joined(separator: "/"), privacy: .public)")
        return nil
    }

    private lazy var _mainConnection = resolve(["CGSMainConnectionID", "SLSMainConnectionID"], as: MainConnectionFn.self)
    private lazy var _getActiveSpace = resolve(["CGSGetActiveSpace", "SLSGetActiveSpace"], as: GetActiveSpaceFn.self)
    private lazy var _copyManagedDisplaySpaces = resolve(["CGSCopyManagedDisplaySpaces", "SLSCopyManagedDisplaySpaces"], as: CopyManagedDisplaySpacesFn.self)
    private lazy var _copySpacesForWindows = resolve(["CGSCopySpacesForWindows", "SLSCopySpacesForWindows"], as: CopySpacesForWindowsFn.self)
    private lazy var _moveWindowsToManagedSpace = resolve(["CGSMoveWindowsToManagedSpace", "SLSMoveWindowsToManagedSpace"], as: MoveWindowsToManagedSpaceFn.self)
    private lazy var _setCurrentSpace = resolve(["CGSManagedDisplaySetCurrentSpace", "SLSManagedDisplaySetCurrentSpace"], as: SetCurrentSpaceFn.self)
    private lazy var _copyMenuBarDisplay = resolve(["CGSCopyActiveMenuBarDisplayIdentifier", "SLSCopyActiveMenuBarDisplayIdentifier"], as: CopyMenuBarDisplayFn.self)
    private lazy var _axGetWindow = resolve(["_AXUIElementGetWindow"], as: AXGetWindowFn.self)

    private lazy var connection: CGSConnectionID? = _mainConnection.map { $0() }

    // MARK: Public surface

    /// Space ID of the display that currently has keyboard focus / the active menu bar.
    func activeSpace() -> CGSSpaceID? {
        guard let cid = connection, let fn = _getActiveSpace else { return nil }
        let id = fn(cid)
        return id == 0 ? nil : id
    }

    /// Raw `CGSCopyManagedDisplaySpaces` output: one dictionary per display.
    func managedDisplaySpaces() -> [[String: Any]]? {
        guard let cid = connection, let fn = _copyManagedDisplaySpaces,
              let arr = fn(cid)?.takeRetainedValue() else { return nil }
        return arr as? [[String: Any]]
    }

    /// Spaces a window lives on (usually exactly one; several for "all desktops" windows).
    func spaces(forWindow windowID: CGWindowID) -> [CGSSpaceID] {
        guard let cid = connection, let fn = _copySpacesForWindows else { return [] }
        let ids = [NSNumber(value: windowID)] as CFArray
        guard let arr = fn(cid, allSpacesMask, ids)?.takeRetainedValue() as? [NSNumber] else { return [] }
        return arr.map { $0.uint64Value }
    }

    /// Ask the WindowServer to move windows to a Space. Returns false only if the symbol is missing;
    /// the call itself is fire-and-forget and is IGNORED for other processes' windows on macOS 14.5+,
    /// so callers must verify with `spaces(forWindow:)`.
    @discardableResult
    func moveWindows(_ windowIDs: [CGWindowID], toSpace space: CGSSpaceID) -> Bool {
        guard let cid = connection, let fn = _moveWindowsToManagedSpace else { return false }
        fn(cid, windowIDs.map { NSNumber(value: $0) } as CFArray, space)
        return true
    }

    /// Low-level "make this the current Space of that display". Known to leave the screen in a
    /// half-updated state on recent macOS (no Dock animation, stale windows) — last-resort fallback only.
    @discardableResult
    func setCurrentSpace(_ space: CGSSpaceID, onDisplay displayIdentifier: String) -> Bool {
        guard let cid = connection, let fn = _setCurrentSpace else { return false }
        fn(cid, displayIdentifier as CFString, space)
        return true
    }

    /// UUID of the display that currently shows the active menu bar ("Main" when Spaces span displays).
    func activeMenuBarDisplayIdentifier() -> String? {
        guard let cid = connection, let fn = _copyMenuBarDisplay else { return nil }
        return fn(cid)?.takeRetainedValue() as String?
    }

    /// CGWindowID behind an AX window element.
    func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let fn = _axGetWindow else { return nil }
        var wid: CGWindowID = 0
        return fn(element, &wid) == .success && wid != 0 ? wid : nil
    }

    /// Which private symbols resolved — logged at launch and shown in the menu for diagnostics.
    func healthReport() -> [(name: String, ok: Bool)] {
        [
            ("CGSMainConnectionID", _mainConnection != nil),
            ("CGSGetActiveSpace", _getActiveSpace != nil),
            ("CGSCopyManagedDisplaySpaces", _copyManagedDisplaySpaces != nil),
            ("CGSCopySpacesForWindows", _copySpacesForWindows != nil),
            ("CGSMoveWindowsToManagedSpace", _moveWindowsToManagedSpace != nil),
            ("CGSManagedDisplaySetCurrentSpace", _setCurrentSpace != nil),
            ("CGSCopyActiveMenuBarDisplayIdentifier", _copyMenuBarDisplay != nil),
            ("_AXUIElementGetWindow", _axGetWindow != nil),
        ]
    }

    /// Core Space tracking cannot work without these.
    var isCoreHealthy: Bool { connection != nil && _copyManagedDisplaySpaces != nil }
}
