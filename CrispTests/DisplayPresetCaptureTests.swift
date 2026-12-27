import XCTest

/// A capture is included when its value is stored: nil means left alone on apply.
final class DisplayPresetCaptureTests: XCTestCase {
    /// Night Shift is not here: it is stored on the preset, not per display.
    private let values: [PresetCapture: (inout DisplayPresetEntry) -> Void] = [
        .resolution: { $0.width = 1920; $0.height = 1080; $0.isHiDPI = true; $0.refreshRate = 60 },
        .brightness: { $0.brightness = 0.5 },
        .arrangement: { $0.arrangementX = 0; $0.arrangementY = 0; $0.mirrorSourceUUID = "" },
        .imageAdjustment: { $0.imageAdjustment = GammaAdjustment() },
        .hdr: { $0.hdr = false },
        .connection: { $0.connected = true },
        .color: { $0.color = .profile(path: "/Library/ColorSync/Profiles/a.icc") }
    ]

    private func preset(_ entry: DisplayPresetEntry) -> DisplayPreset { .init(name: "A", icon: "display", displays: [entry]) }

    func testEachCaptureIsIncludedByItsOwnValueOnly() {
        XCTAssertEqual(preset(.init(displayUUID: "A")).captures, [])
        for (capture, store) in values {
            var entry = DisplayPresetEntry(displayUUID: "A")
            store(&entry)
            XCTAssertEqual(preset(entry).captures, [capture])
        }
    }

    func testClearingOneCaptureLeavesTheOthers() {
        var full = DisplayPresetEntry(displayUUID: "A")
        for store in values.values { store(&full) }
        XCTAssertEqual(preset(full).captures, Set(values.keys))
        for capture in values.keys {
            var entry = full
            entry.clear(capture)
            XCTAssertEqual(preset(entry).captures, Set(values.keys).subtracting([capture]))
        }
    }

    func testNightShiftIsIncludedByThePreset() {
        var night = preset(.init(displayUUID: "A"))
        night.nightShift = false
        XCTAssertEqual(night.captures, [.nightShift])
    }
}
