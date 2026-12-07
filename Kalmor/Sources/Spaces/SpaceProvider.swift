import Foundation

/// Source of Space topology. Swap the implementation if the private API changes.
protocol SpaceProviding {
    func snapshot() -> SpacesSnapshot?
    /// Cheap call used for fast polling: Space of the focused display.
    func activeSpaceID() -> CGSSpaceID?
}

/// Builds snapshots from `CGSCopyManagedDisplaySpaces`.
///
/// Desktop numbering: Mission Control numbers desktops consecutively across displays in the order
/// CGS reports them ("Desktop 1…n" on the first display continue on the next one), skipping
/// full-screen spaces. That is the N used by the "Switch to Desktop N" shortcut.
final class CGSSpaceProvider: SpaceProviding {
    private let cgs: CGSPrivate

    init(cgs: CGSPrivate = .shared) { self.cgs = cgs }

    func activeSpaceID() -> CGSSpaceID? { cgs.activeSpace() }

    func snapshot() -> SpacesSnapshot? {
        guard let raw = cgs.managedDisplaySpaces() else { return nil }
        var displays: [DisplaySpaces] = []
        var desktopCounter = 0

        for d in raw {
            let displayID = (d["Display Identifier"] as? String) ?? "Main"
            let current = Self.spaceID(d["Current Space"] as? [String: Any]) ?? 0
            let rawSpaces = (d["Spaces"] as? [[String: Any]]) ?? []
            var spaces: [SpaceInfo] = []
            for (i, s) in rawSpaces.enumerated() {
                guard let id = Self.spaceID(s) else { continue }
                let kind = SpaceKind(cgsType: (s["type"] as? NSNumber)?.intValue ?? -1)
                var number: Int? = nil
                if kind == .desktop { desktopCounter += 1; number = desktopCounter }
                spaces.append(SpaceInfo(id: id,
                                        uuid: (s["uuid"] as? String) ?? "",
                                        kind: kind,
                                        displayID: displayID,
                                        indexOnDisplay: i,
                                        desktopNumber: number))
            }
            displays.append(DisplaySpaces(displayID: displayID, currentSpaceID: current, spaces: spaces))
        }
        return SpacesSnapshot(displays: displays, activeSpaceID: cgs.activeSpace(), takenAt: now())
    }

    private static func spaceID(_ dict: [String: Any]?) -> CGSSpaceID? {
        guard let dict else { return nil }
        if let n = dict["id64"] as? NSNumber { return n.uint64Value }
        if let n = dict["ManagedSpaceID"] as? NSNumber { return n.uint64Value }
        return nil
    }
}
