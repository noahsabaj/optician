import XCTest
import CoreGraphics

/// Headless tests for the DDC AVService identity-matching decision core.
final class DDCServiceMatcherTests: XCTestCase {
    private typealias Identity = DDCServiceMatcher.Identity

    private func dell(_ serial: UInt32) -> Identity { Identity(vendor: 0x10ac, product: 0x41c0, serial: serial) }
    private let other = Identity(vendor: 0x9999, product: 0x8888, serial: 1)

    /// `claims`: the service each display gets. Services beyond them stay unmatched.
    private func check(
        _ services: [Identity?], _ displays: [(id: CGDirectDisplayID, identity: Identity)],
        claims: [CGDirectDisplayID: Int], ambiguous: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(DDCServiceMatcher.match(services: services, displays: displays),
                       .init(byDisplayID: claims, ambiguous: ambiguous), file: file, line: line)
    }

    // MARK: - I2C address

    /// The HDMI converter takes DDC at 0xB7 (#447). Every other channel, known class or not, stays at 0x37.
    func testChipAddressIsB7OnlyBehindTheHDMIConverter() {
        XCTAssertEqual(DDCServiceMatcher.chipAddress(providerClass: "AppleDCPMCDP29XX"), 0xB7)
        XCTAssertEqual(DDCServiceMatcher.chipAddress(providerClass: "DCPDP13Service"), 0x37)
        XCTAssertEqual(DDCServiceMatcher.chipAddress(providerClass: nil), 0x37)
    }

    // MARK: - Strategy 1: identity

    /// One service, one display, identical identity: the happy path.
    func testExactSerialMatchSingleDisplay() {
        check([dell(0x1234)], [(1, dell(0x1234))], claims: [1: 0])
    }

    /// Same vendor/product, different serial: the serial picks the matching display, not the first.
    func testExactSerialMatchPrefersCorrectSerialOverByModel() {
        check([dell(5)], [(2, dell(6)), (1, dell(5))], claims: [1: 0])
    }

    /// IORegistry omitted the serial: vendor and product still match, whether CG has a serial or not, and pick
    /// the display that shares them, neither the first in the list nor the lowest id. No location is not a match.
    func testServiceWithoutASerialMatchesByModel() {
        check([dell(0)], [(1, dell(0x9999))], claims: [1: 0])
        check([dell(0)], [(2, other), (5, dell(0x9999))], claims: [5: 0])
        check([dell(0)], [(2, other), (5, dell(0))], claims: [5: 0])
    }

    /// Two distinct monitors both resolve by exact match in the same pass.
    func testTwoDistinctMonitorsBothExactMatch() {
        check([dell(1), other], [(1, dell(1)), (2, other)], claims: [1: 0, 2: 1])
    }

    /// Two monitors that share a real serial each get a service, in display order, and are not flagged
    /// ambiguous (a pinned limitation).
    func testIdenticalMonitorsEachGetAService() {
        check([dell(0xABCD), dell(0xABCD)], [(7, dell(0xABCD)), (3, dell(0xABCD))], claims: [7: 0, 3: 1])
    }

    func testLocationWinsWhenIdenticalDisplayOrderIsReversed() {
        let first = Identity(vendor: 1507, product: 12816, serial: 0, location: "IOService:/dispext0@B0000000")
        let second = Identity(vendor: 1507, product: 12816, serial: 0, location: "IOService:/dispext1@90000000")
        check([first, second], [(2, second), (5, first)], claims: [2: 1, 5: 0])
    }

    // MARK: - Strategy 2: traversal-order fallback

    /// No-identity services fall back to the lowest displayIDs first. More than one leftover display is a guess.
    func testTraversalOrderFallbackIsSortedByDisplayID() {
        check([nil, nil], [(5, other), (2, other)], claims: [2: 0, 5: 1], ambiguous: true)
    }

    /// More services than displays: the extras are left unmatched, not crashed on.
    func testMoreServicesThanDisplaysTruncatesGracefully() {
        check([dell(1), nil, nil], [(1, dell(1))], claims: [1: 0])
    }

    /// A service with no identity, or with one no display has, takes the one display left. One is no guess.
    func testOneLeftoverIsClaimedAndNotAmbiguous() {
        check([nil], [(1, dell(1))], claims: [1: 0])
        check([dell(1)], [(1, other)], claims: [1: 0])
    }

    /// No services, or no displays, must not crash and is never ambiguous.
    func testEmptyInputsProduceEmptyResult() {
        check([], [(1, other)], claims: [:])
        check([nil], [], claims: [:])
        check([], [], claims: [:])
    }
}
