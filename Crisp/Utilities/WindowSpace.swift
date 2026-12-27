import AppKit

/// Puts a window in the current Space of the screen AppKit has it on. After a display mode
/// change WindowServer can stop moving the panel's Space along when the panel moves screens:
/// it then takes clicks and draws nothing. See docs/ui-notes.md (AppDelegate: panel Space).
@MainActor
enum WindowSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyManagedDisplay = @convention(c) (Int32, UInt32) -> Unmanaged<CFString>?
    private typealias CurrentSpace = @convention(c) (Int32, CFString) -> UInt64
    private typealias MoveToSpace = @convention(c) (Int32, CFArray, UInt64) -> Void
    private typealias MoveWindow = @convention(c) (Int32, UInt32, UnsafePointer<CGPoint>) -> Int32

    private struct Calls {
        let connection: MainConnection
        let managedDisplay: CopyManagedDisplay
        let currentSpace: CurrentSpace
        let move: MoveToSpace
        let place: MoveWindow
    }

    /// All of them or none.
    private static let calls: Calls? = {
        func find<T>(_ name: String) -> T? { privateSymbol(PrivateFramework.skyLight, name, as: T.self) }
        guard let connection: MainConnection = find("SLSMainConnectionID"),
              let managedDisplay: CopyManagedDisplay = find("SLSCopyManagedDisplayForWindow"),
              let currentSpace: CurrentSpace = find("SLSManagedDisplayGetCurrentSpace"),
              let move: MoveToSpace = find("SLSMoveWindowsToManagedSpace"),
              let place: MoveWindow = find("SLSMoveWindow") else { return nil }
        return Calls(connection: connection, managedDisplay: managedDisplay, currentSpace: currentSpace, move: move, place: place)
    }()

    /// Moves the window into its screen's current Space when WindowServer has it on another
    /// display; returns that display's UUID when it did.
    static func moveIntoScreenSpace(_ window: NSWindow) -> String? {
        guard let calls, let screen = window.screen,
              let target = CGHelpers.uuidString(for: screen.displayID) else { return nil }
        let connection = calls.connection()
        let windowID = UInt32(window.windowNumber)
        guard let current = calls.managedDisplay(connection, windowID)?.takeRetainedValue() as String?,
              current != target else { return nil }
        let space = calls.currentSpace(connection, target as CFString)
        guard space != 0 else { return nil }
        calls.move(connection, [windowID] as CFArray, space)
        // The move puts the window at the display's top left (measured 2026-12-01) while AppKit keeps
        // its frame: put it back at once in WindowServer's coordinates, since AppKit would send a
        // frame only at the end of the run-loop turn.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var origin = CGPoint(x: window.frame.minX, y: primaryHeight - window.frame.maxY)
        _ = calls.place(connection, windowID, &origin)
        return current
    }
}
