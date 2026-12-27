import XCTest

/// Headless tests for hardware mirror capture and restore in DisplayPreset.
final class DisplayPresetMirrorTests: XCTestCase {
    private let virtualUUID = "0000EEEE-4096-B1CF-245C-4B6900000000"

    /// The built-in mirrors the given display.
    private func mirroring(_ source: String) -> DisplayPreset {
        DisplayPreset(name: "Remote 16:9", icon: "display", displays: [
            DisplayPresetEntry(displayUUID: source, connected: true, mirrorSourceUUID: ""),
            DisplayPresetEntry(displayUUID: "BUILTIN", connected: true, mirrorSourceUUID: source)
        ])
    }

    /// A preset saved before mirrors were captured must leave mirroring untouched.
    func testAPresetWithoutMirrorsLeavesThemAlone() throws {
        let preset = try DisplayPreset.saved(#""displayUUID":"BUILTIN","arrangementX":0,"arrangementY":0"#)
        XCTAssertNil(preset.displays.first?.mirrorSourceUUID)
        XCTAssertEqual(preset.mirrorPlan(online: ["BUILTIN", "EXT"], currentMirrors: ["BUILTIN": "EXT"]), .init())
    }

    func testMirrorStateRoundTripsThroughJSON() throws {
        let preset = mirroring(virtualUUID)
        let decoded = try roundTrip(preset)
        XCTAssertTrue(decoded.includes(.arrangement))
        XCTAssertEqual(decoded.displays.map(\.stableMirrorSourceUUID), ["", virtualUUID])
    }

    func testClearArrangementDropsMirrorState() {
        var entry = DisplayPresetEntry(
            displayUUID: "BUILTIN",
            arrangementX: 0,
            arrangementY: 0,
            mirrorSourceUUID: virtualUUID
        )
        entry.clear(.arrangement)
        XCTAssertNil(entry.arrangementX)
        XCTAssertNil(entry.arrangementY)
        XCTAssertNil(entry.mirrorSourceUUID)
    }

    func testMirrorPlanEnablesMirrorAndIsIdempotent() {
        let preset = mirroring(virtualUUID)
        let enablePlan = preset.mirrorPlan(online: ["BUILTIN", virtualUUID], currentMirrors: [:])
        XCTAssertEqual(enablePlan.unmirror, [])
        XCTAssertEqual(enablePlan.mirror, [.init(targetUUID: "BUILTIN", sourceUUID: virtualUUID)])

        let repeatPlan = preset.mirrorPlan(
            online: ["BUILTIN", virtualUUID],
            currentMirrors: ["BUILTIN": virtualUUID]
        )
        XCTAssertEqual(repeatPlan, .init())
    }

    func testMirrorPlanUnmirrorsAndSwapsSource() {
        let virtualA = "0000EEEE-1111-2222-3333-444400000000"
        let virtualB = "0000EEEE-5555-6666-7777-888800000000"

        let unmirrorPreset = DisplayPreset(name: "Built-in", icon: "laptopcomputer", displays: [
            DisplayPresetEntry(displayUUID: "BUILTIN", connected: true, mirrorSourceUUID: "")
        ])
        let unmirrorPlan = unmirrorPreset.mirrorPlan(
            online: ["BUILTIN"],
            currentMirrors: ["BUILTIN": virtualA]
        )
        XCTAssertEqual(unmirrorPlan.unmirror, ["BUILTIN"])
        XCTAssertEqual(unmirrorPlan.mirror, [])

        let swapPlan = mirroring(virtualB).mirrorPlan(
            online: ["BUILTIN", virtualA, virtualB],
            currentMirrors: ["BUILTIN": virtualA]
        )
        XCTAssertEqual(swapPlan.unmirror, ["BUILTIN"])
        XCTAssertEqual(swapPlan.mirror, [.init(targetUUID: "BUILTIN", sourceUUID: virtualB)])
    }

    func testMirrorPlanCanonicalizesLegacyVirtualUUIDSuffixesAndIgnoresOfflineOrSelf() {
        let canonical = "0000EEEE-1111-2222-3333-444400000000"
        let legacySuffix = "0000EEEE-1111-2222-3333-4444003F0041"
        let preset = DisplayPreset(name: "Virtual", icon: "display", displays: [
            DisplayPresetEntry(displayUUID: "BUILTIN", connected: true, mirrorSourceUUID: legacySuffix),
            DisplayPresetEntry(displayUUID: "SELF", connected: true, mirrorSourceUUID: "SELF"),
            DisplayPresetEntry(displayUUID: "OFFLINE_SLAVE", connected: true, mirrorSourceUUID: canonical)
        ])
        let plan = preset.mirrorPlan(online: ["BUILTIN", "SELF", canonical], currentMirrors: [:])
        XCTAssertEqual(plan.mirror, [.init(targetUUID: "BUILTIN", sourceUUID: canonical)])
        XCTAssertEqual(plan.unmirror, [])

        let offlineSourcePlan = preset.mirrorPlan(online: ["BUILTIN"], currentMirrors: [:])
        XCTAssertEqual(offlineSourcePlan, .init())
    }
}
