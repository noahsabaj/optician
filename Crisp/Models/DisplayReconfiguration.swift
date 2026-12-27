import CoreGraphics

/// One display change as CoreGraphics tells it: a callback per display, each with its own flags. Collected here, so
/// what they ask for is done once.
struct DisplayReconfiguration {
    private var flags: [CGDirectDisplayID: CGDisplayChangeSummaryFlags] = [:]

    var isEmpty: Bool { flags.isEmpty }

    mutating func add(_ new: CGDisplayChangeSummaryFlags, for displayID: CGDirectDisplayID) {
        flags[displayID, default: []].formUnion(new)
    }

    /// A display came, went or moved: the list and the positions are read again.
    var needsRefresh: Bool { flags.values.contains { !$0.isDisjoint(with: [.addFlag, .removeFlag, .movedFlag]) } }

    /// The refresh leaves the mode of a display that stays, and a new size often comes together with a move.
    var needsModes: Bool { !needsRefresh || flags.values.contains { $0.contains(.setModeFlag) } }

    /// A display joined or left a mirror, or was turned on or off. Which of them can be disconnected changes, and
    /// nothing in the list tells.
    var changesUse: Bool {
        flags.values.contains { !$0.isDisjoint(with: [.mirrorFlag, .unMirrorFlag, .enabledFlag, .disabledFlag]) }
    }

    /// Added or on another mode: macOS picks its own color format then.
    func needsColorRestore(_ displayID: CGDirectDisplayID) -> Bool {
        flags[displayID]?.isDisjoint(with: [.addFlag, .setModeFlag]) == false
    }

    func isNew(_ displayID: CGDirectDisplayID) -> Bool { flags[displayID]?.contains(.addFlag) == true }
}
