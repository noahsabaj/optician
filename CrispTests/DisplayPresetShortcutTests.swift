import XCTest

/// Headless tests for the preset shortcut field.
final class DisplayPresetShortcutTests: XCTestCase {
    /// A preset with a shortcut round-trips through the JSON persistence layer.
    func testShortcutRoundTrips() throws {
        var preset = DisplayPreset(name: "Gaming", icon: "gamecontroller.fill", displays: [])
        preset.shortcut = KeyboardShortcut(keyCode: 18, nsModifierFlags: 1 << 20, keyLabel: "1")
        let decoded = try roundTrip(preset)
        XCTAssertEqual(decoded.shortcut, preset.shortcut)
    }
}
