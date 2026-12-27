import XCTest

final class ReconnectableDisplaysTests: XCTestCase {
    /// The product names of the attached externals; a nil name is the built-in or an empty external pipe.
    private func attached(_ names: String?...) -> Set<String>? {
        ReconnectableDisplays.attachedProductNames(from: names.map { .init(productName: $0) })
    }

    private func reconnectable(_ name: String, builtin: Bool? = false, attached: Set<String>?) -> Bool {
        ReconnectableDisplays.isReconnectable(name: name, isBuiltin: builtin, attachedProductNames: attached)
    }

    // MARK: - attachedProductNames

    /// Zero framebuffer nodes means the IOKit lookup found nothing (signal unavailable),
    /// not that every external monitor is unplugged.
    func testNoFramebufferNodesReturnsNil() {
        XCTAssertNil(attached())
    }

    /// Built-in panel + empty external pipes have nil ProductName: returns empty set,
    /// NOT nil, so unplugged externals stay hidden (#303).
    func testOnlyNamelessFramebufferNodesReturnsEmptySet() {
        XCTAssertEqual(attached(nil, nil, nil), [])
    }

    /// Empty ProductName strings are ignored so they cannot prefix-match every display.
    func testEmptyProductNameIsIgnored() {
        XCTAssertEqual(attached(nil, "", "LG HDR 4K"), ["LG HDR 4K"])
    }

    // MARK: - isReconnectable

    /// #339: when no framebuffer services exist at all (attached == nil), fail open so
    /// disconnected externals remain reachable in the menu bar.
    func testUnavailableSignalFailsOpen() {
        XCTAssertTrue(reconnectable("LG ULTRAGEAR", attached: nil))
    }

    /// M1 Pro shape with two attached externals (one disconnected, still cabled) + built-in.
    func testAttachedExternalsAreReconnectable() {
        let names = attached("LG HDR 4K", "LG ULTRAGEAR", nil)
        XCTAssertTrue(reconnectable("LG ULTRAGEAR", attached: names))
        XCTAssertTrue(reconnectable("LG HDR 4K", attached: names))
    }

    /// M1 Pro shape after unplugging one external: its AppleCLCD2 pipe drops DisplayAttributes.
    func testUnpluggedExternalIsHiddenWhileOtherExternalRemains() {
        let names = attached("LG HDR 4K", nil, nil)
        XCTAssertFalse(reconnectable("LG ULTRAGEAR", attached: names))
        XCTAssertTrue(reconnectable("LG HDR 4K", attached: names))
    }

    /// Single-external laptop after unplugging the only external monitor: all framebuffer
    /// nodes report nil ProductName, so the unplugged external is hidden (#303) while the
    /// built-in remains reconnectable.
    func testSingleExternalUnpluggedIsHiddenAndBuiltinStaysReconnectable() {
        let names = attached(nil, nil)
        XCTAssertFalse(reconnectable("LG ULTRAGEAR", attached: names))
        XCTAssertTrue(reconnectable("Built-in Display", builtin: true, attached: names))
    }

    /// Two identical monitors named "Name (1)" and "Name (2)" match by prefix.
    func testIdenticalMonitorNumberedSuffixMatchesPrefix() {
        XCTAssertTrue(reconnectable("LG HDR 4K (1)", attached: ["LG HDR 4K"]))
        XCTAssertTrue(reconnectable("LG HDR 4K (2)", attached: ["LG HDR 4K"]))
    }

    /// Empty string passed directly in attachedProductNames never matches arbitrary names.
    func testEmptyStringInAttachedSetDoesNotMatch() {
        XCTAssertFalse(reconnectable("LG ULTRAGEAR", attached: [""]))
    }

    /// Legacy records written before `isBuiltin` existed decode with `isBuiltin == nil`
    /// and follow normal external matching.
    func testLegacyNilIsBuiltinMatchesAsExternal() {
        XCTAssertTrue(reconnectable("LG ULTRAGEAR", builtin: nil, attached: ["LG ULTRAGEAR"]))
        XCTAssertFalse(reconnectable("LG ULTRAGEAR", builtin: nil, attached: []))
    }
}
