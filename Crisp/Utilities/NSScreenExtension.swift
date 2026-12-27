import AppKit
import CoreGraphics

extension NSScreen {
    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { $0.displayIDIfKnown == displayID }
    }

    static var underPointer: NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
    }

    /// nil when the screen has no display number.
    var displayIDIfKnown: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    var displayID: CGDirectDisplayID {
        displayIDIfKnown ?? 0
    }
}
