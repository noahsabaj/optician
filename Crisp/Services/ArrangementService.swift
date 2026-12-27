import Foundation
import CoreGraphics

/// Reads and sets display positions in the global coordinate space; the display whose bounds contain (0, 0)
/// is the main one.
@MainActor
class ArrangementService {
    static let shared = ArrangementService()
    private init() {}

    /// Used by preset restore, which writes each display's saved absolute origin.
    @discardableResult
    func setPosition(x: Int, y: Int, for displayID: CGDirectDisplayID) async -> Bool {
        PresetService.shared.noteManualChange()
        return await applyOrigins([(displayID, x, y)])
    }

    /// Moves `displayID` to (x, y) for a drag, keeping the main display pinned at (0, 0): macOS
    /// renormalizes any config that leaves it off origin, so this sets every origin in one transaction and
    /// subtracts the main's proposed origin, as the native Arrange Displays sheet does.
    @discardableResult
    func setPosition(x: Int, y: Int, for displayID: CGDirectDisplayID,
                     among displays: [DisplayInfo]) async -> Bool {
        PresetService.shared.noteManualChange()

        var origins = Self.origins(of: displays)
        if let dragged = origins.firstIndex(where: { $0.id == displayID }) { origins[dragged] = (displayID, x, y) }
        // Renormalize so the main sits at (0, 0); when it is the dragged display, its offset goes onto the
        // others.
        if let main = displays.first(where: { $0.isMain }) { origins = Self.shifted(origins, toZero: main.displayID) }
        return await applyOrigins(origins)
    }

    /// Makes the target the main display by translating every display by the same vector, keeping the
    /// arrangement; swapping only the two origins could overlap a wider display.
    @discardableResult
    func setAsMainDisplay(_ targetID: CGDirectDisplayID, among displays: [DisplayInfo]) async -> Bool {
        guard let target = displays.first(where: { $0.displayID == targetID }),
              !target.isMain else {
            return false
        }
        PresetService.shared.noteManualChange()

        return await applyOrigins(Self.shifted(Self.origins(of: displays), toZero: targetID))
    }

    private typealias Origin = (id: CGDirectDisplayID, x: Int, y: Int)

    private static func origins(of displays: [DisplayInfo]) -> [Origin] {
        displays.map { ($0.displayID, Int($0.bounds.origin.x), Int($0.bounds.origin.y)) }
    }

    /// Moves all of them by the same vector, so that this display ends at (0, 0).
    private static func shifted(_ origins: [Origin], toZero displayID: CGDirectDisplayID) -> [Origin] {
        guard let zero = origins.first(where: { $0.id == displayID }) else { return origins }
        return origins.map { ($0.id, $0.x - zero.x, $0.y - zero.y) }
    }

    /// One atomic transaction. Every caller is a user action, so it commits `.permanently`: with
    /// `.forSession` macOS put its stored arrangement back at the next login (#193).
    private func applyOrigins(_ origins: [Origin]) async -> Bool {
        await CGHelpers.configureDisplays(.permanently) { config in
            for o in origins {
                // A stored origin can be any number (a hand-edited preset); Int32() traps outside its range.
                guard let x = Int32(exactly: o.x), let y = Int32(exactly: o.y) else { return false }
                CGConfigureDisplayOrigin(config, o.id, x, y)
            }
            return true
        }
    }
}
