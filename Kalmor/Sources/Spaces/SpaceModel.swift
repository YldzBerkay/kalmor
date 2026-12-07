import Foundation

enum SpaceKind: String {
    case desktop      // regular user desktop (CGS type 0)
    case fullscreen   // full-screen app / split-view tile (CGS type 4)
    case unknown

    init(cgsType: Int) {
        switch cgsType {
        case 0: self = .desktop
        case 4: self = .fullscreen
        default: self = .unknown
        }
    }
}

struct SpaceInfo: Hashable, CustomStringConvertible {
    let id: CGSSpaceID
    let uuid: String
    let kind: SpaceKind
    let displayID: String
    /// Position in the display's Space strip (what Ctrl+Left/Right walks through, full-screen spaces included).
    let indexOnDisplay: Int
    /// 1-based Mission Control desktop number used by "Switch to Desktop N". nil for full-screen spaces.
    let desktopNumber: Int?

    var description: String {
        let label = desktopNumber.map { "Desktop \($0)" } ?? kind.rawValue
        return "\(label)#\(id)@\(displayID.prefix(8))[\(indexOnDisplay)]"
    }
}

struct DisplaySpaces {
    let displayID: String
    let currentSpaceID: CGSSpaceID
    let spaces: [SpaceInfo]
}

/// One consistent read of every display's Space list and current Space.
struct SpacesSnapshot {
    let displays: [DisplaySpaces]
    /// Space of the focused display (CGSGetActiveSpace), if available.
    let activeSpaceID: CGSSpaceID?
    let takenAt: TimeInterval

    func space(_ id: CGSSpaceID) -> SpaceInfo? {
        for d in displays { if let s = d.spaces.first(where: { $0.id == id }) { return s } }
        return nil
    }

    func display(_ id: String) -> DisplaySpaces? { displays.first { $0.displayID == id } }

    var currentByDisplay: [String: CGSSpaceID] {
        Dictionary(displays.map { ($0.displayID, $0.currentSpaceID) }, uniquingKeysWith: { a, _ in a })
    }

    var allSpaceIDs: Set<CGSSpaceID> { Set(displays.flatMap { $0.spaces.map(\.id) }) }

    var debugDescription: String {
        displays.map { d in
            let strip = d.spaces.map { $0.id == d.currentSpaceID ? "[\($0)]" : "\($0)" }.joined(separator: " ")
            return "\(d.displayID.prefix(8)): \(strip)"
        }.joined(separator: " | ")
    }
}
