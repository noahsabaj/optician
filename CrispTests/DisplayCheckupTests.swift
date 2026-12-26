import Foundation
import XCTest

final class DisplayCheckupTests: XCTestCase {
    private typealias Mode = CheckupFacts.Mode
    private static let yuv = DisplayLinkFormat(bits: 8, range: 0, eotf: 0, encoding: 1)
    private static let rgb = DisplayLinkFormat(bits: 8, range: 1, eotf: 0, encoding: 0)
    /// What macOS 27.4 offers a Dell S2721QS over HDMI at 4K 60 Hz, in its order.
    private static let dellFormats = [
        yuv, DisplayLinkFormat(bits: 10, range: 0, eotf: 0, encoding: 3), rgb,
        DisplayLinkFormat(bits: 8, range: 0, eotf: 0, encoding: 0), DisplayLinkFormat(bits: 8, range: 0, eotf: 0, encoding: 3)
    ]
    /// Its 16:9 sizes, HiDPI and plain, at 60 and 30 Hz.
    private static let dellModes: [Mode] = {
        let hiDPI = [(3360, 1890), (3200, 1800), (3008, 1692), (2560, 1440), (2304, 1296), (2048, 1152), (1920, 1080), (1600, 900)]
        let plain = hiDPI + [(3840, 2160)]
        var id: Int32 = 0
        return [(hiDPI, true), (plain, false)].flatMap { sizes, isHiDPI in
            sizes.flatMap { size in
                [60.0, 30.0].map { rate -> Mode in
                    id += 1
                    return Mode(id: id, width: size.0, height: size.1, refreshRate: rate, isHiDPI: isHiDPI)
                }
            }
        }
    }()

    private func mode(_ width: Int, hiDPI: Bool = true, rate: Double = 60) -> Mode {
        Self.dellModes.first { $0.width == width && $0.isHiDPI == hiDPI && $0.refreshRate == rate }!
    }

    private func dell(_ current: Mode, format: DisplayLinkFormat? = yuv, inches: Double = 23.5,
                      brightness: Bool? = true) -> CheckupFacts {
        CheckupFacts(current: current, modes: Self.dellModes, nativeWidth: 3840, inchesWide: inches,
                     format: format, offeredFormats: Self.dellFormats, hardwareBrightness: brightness)
    }

    private func finding(_ topic: CheckupFinding.Topic, _ facts: CheckupFacts) -> CheckupFinding? {
        DisplayCheckup.findings(for: facts).first { $0.topic == topic }
    }

    func testTheDellAsMacOSSetsItUp() {
        let findings = DisplayCheckup.findings(for: dell(mode(1920)))
        XCTAssertEqual(findings.map(\.topic), [.color, .size, .sharpness, .motion, .brightness])
        XCTAssertEqual(findings.map(\.level), [.idea, .idea, .good, .good, .good])
        XCTAssertEqual(findings[0].fix, .format(Self.rgb))
        XCTAssertEqual(findings[1].fix, .mode(mode(2560).id))
        XCTAssertTrue(findings[1].detail!.contains("78%"), findings[1].detail!)
        XCTAssertEqual(DisplayCheckup.summary(findings), "2 suggestions")
    }

    func testNothingToSayOnceBothAreTaken() {
        let findings = DisplayCheckup.findings(for: dell(mode(2560), format: Self.rgb))
        XCTAssertTrue(findings.allSatisfy { $0.level == .good && $0.fix == nil })
        XCTAssertEqual(DisplayCheckup.summary(findings), "All good")
    }

    func testAKeptFormatCanBeHandedBack() {
        var facts = dell(mode(2560), format: Self.rgb)
        facts.choseFormat = true
        XCTAssertEqual(finding(.color, facts)?.fix, .automaticFormat)
    }

    func testColorIsSkippedInHDRAndWhenUnknown() {
        XCTAssertNil(finding(.color, dell(mode(1920), format: DisplayLinkFormat(bits: 10, range: 0, eotf: 2, encoding: 2))))
        XCTAssertNil(finding(.color, dell(mode(1920), format: nil)))
    }

    func testMissingColorDetailIsAProblem() {
        let facts = dell(mode(1920), format: DisplayLinkFormat(bits: 10, range: 0, eotf: 0, encoding: 3))
        XCTAssertEqual(finding(.color, facts)?.level, .problem)
        XCTAssertEqual(DisplayCheckup.findings(for: facts).first?.topic, .color)
    }

    func testRetinaOffOnAFinePanel() {
        let found = finding(.sharpness, dell(mode(3840, hiDPI: false)))
        XCTAssertEqual(found?.level, .problem)
        XCTAssertEqual(found?.fix, .mode(mode(2560).id))
        XCTAssertNil(finding(.size, dell(mode(3840, hiDPI: false))), "sharpness comes first")
    }

    func testASmallPictureStretchedOverTheWholePanel() {
        let found = finding(.sharpness, dell(mode(1920, hiDPI: false)))
        XCTAssertEqual(found?.level, .problem)
        XCTAssertEqual(found?.fix, .mode(mode(1920).id), "the same size, drawn with every pixel")
    }

    func testAPlainMonitorAtItsOwnSizeIsFine() {
        let native = Mode(id: 1, width: 1920, height: 1080, refreshRate: 60, isHiDPI: false)
        let facts = CheckupFacts(current: native, modes: [native], nativeWidth: 1920, inchesWide: 20.9)
        XCTAssertEqual(finding(.sharpness, facts)?.level, .good)
        XCTAssertNil(finding(.size, facts))
        XCTAssertNil(finding(.brightness, facts))
    }

    func testTooSmallSuggestsLarger() {
        let found = finding(.size, dell(mode(3360)))
        XCTAssertEqual(found?.level, .idea)
        XCTAssertEqual(found?.fix, .mode(mode(2560).id))
        XCTAssertTrue(found!.detail!.contains("31%"), found!.detail!)
    }

    func testNoSizeAdviceWithoutATrueSize() {
        XCTAssertNil(finding(.size, dell(mode(1920), inches: 0)))
        XCTAssertEqual(finding(.sharpness, dell(mode(3840, hiDPI: false), inches: 0))?.level, .good)
    }

    func testRefreshRate() {
        XCTAssertEqual(finding(.motion, dell(mode(1920, rate: 30)))?.fix, .mode(mode(1920).id))
        let ntsc = Mode(id: 99, width: 1920, height: 1080, refreshRate: 59.94, isHiDPI: true)
        XCTAssertEqual(finding(.motion, dell(ntsc))?.level, .good)
    }

    func testFixKeepsTheRefreshRateInUse() {
        XCTAssertEqual(finding(.size, dell(mode(1920, rate: 30)))?.fix, .mode(mode(2560, rate: 30).id))
    }

    func testAMonitorThatIgnoresBrightness() {
        let found = finding(.brightness, dell(mode(1920), brightness: false))
        XCTAssertEqual(found?.level, .idea)
        XCTAssertNil(found?.fix)
        XCTAssertNil(finding(.brightness, dell(mode(1920), brightness: nil)))
    }
}

final class DisplayLinkFormatTests: XCTestCase {
    private func format(_ bits: UInt32, full: Bool, encoding: UInt32, eotf: UInt32 = 0) -> DisplayLinkFormat {
        DisplayLinkFormat(bits: bits, range: full ? 1 : 0, eotf: eotf, encoding: encoding)
    }

    func testRegistersHoldTheFourFieldsInOrder() {
        let (low, high) = DisplayLinkFormat(bits: 10, range: 1, eotf: 2, encoding: 3).registers
        XCTAssertEqual(low, 10 | 1 << 32)
        XCTAssertEqual(high, 2 | 3 << 32)
    }

    func testUpgradeKeepsBitDepthUnlessColorDetailIsLost() {
        let rgb8 = format(8, full: true, encoding: 0), rgb10 = format(10, full: true, encoding: 0)
        XCTAssertEqual(format(8, full: false, encoding: 1).upgrade(in: [rgb8, rgb10]), rgb10)
        XCTAssertNil(format(10, full: false, encoding: 1).upgrade(in: [rgb8]), "10-bit is not given up for RGB")
        XCTAssertEqual(format(10, full: false, encoding: 3).upgrade(in: [rgb8]), rgb8)
        XCTAssertEqual(format(8, full: false, encoding: 0).upgrade(in: [rgb8]), rgb8, "limited-range RGB")
        XCTAssertNil(rgb8.upgrade(in: [rgb8, rgb10]))
        XCTAssertNil(format(8, full: false, encoding: 1).upgrade(in: [format(10, full: true, encoding: 0, eotf: 2)]))
    }

    func testMatchesTheNamesCADisplayUses() {
        func mode(_ name: String, depth: Int = 8, hdr: String = "SDR") -> DisplayColorMode {
            DisplayColorMode(id: 1, width: 3840, height: 2160, refreshRate: 60, bitDepth: depth, colorMode: name, hdrMode: hdr)
        }
        XCTAssertTrue(format(8, full: true, encoding: 0).matches(mode("RGBFullRange")))
        XCTAssertTrue(format(8, full: false, encoding: 1).matches(mode("YCbCr444LimitedRange")))
        XCTAssertTrue(format(10, full: false, encoding: 2, eotf: 2).matches(mode("YCbCr422LimitedRange", depth: 10, hdr: "HDR10")))
        XCTAssertFalse(format(8, full: true, encoding: 0).matches(mode("RGBLimitedRange")))
        XCTAssertFalse(format(8, full: true, encoding: 0).matches(mode("RGBFullRange", depth: 10)))
        XCTAssertFalse(format(8, full: false, encoding: 1).matches(mode("YCbCr420LimitedRange")))
        XCTAssertFalse(format(8, full: true, encoding: 0).matches(mode("RGBFullRange", hdr: "HDR10")))
    }
}

final class DisplayTrialTests: XCTestCase {
    private actor Log {
        private(set) var events: [String] = []
        func add(_ event: String) { events.append(event) }
    }
    /// goBack is synchronous, so it counts through a lock.
    private final class Returns: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    private func trial(_ log: Log, _ returns: Returns, seconds: TimeInterval = 5, grace: TimeInterval = 5,
                       applies: Bool = true, keeps: Bool = true) -> DisplayTrial {
        DisplayTrial(seconds: seconds, grace: grace,
                     apply: { await log.add("apply"); return applies },
                     keep: { await log.add("keep"); return keeps },
                     goBack: { returns.add() })
    }

    func testKeep() async {
        let log = Log(), returns = Returns()
        let outcome = await trial(log, returns).run { true }
        let events = await log.events
        XCTAssertEqual(outcome, .kept)
        XCTAssertEqual(events, ["apply", "keep"])
        XCTAssertEqual(returns.count, 0)
    }

    func testGoBack() async {
        let log = Log(), returns = Returns()
        let outcome = await trial(log, returns).run { false }
        let events = await log.events
        XCTAssertEqual(outcome, .wentBack)
        XCTAssertEqual(events, ["apply"])
        XCTAssertEqual(returns.count, 1)
    }

    func testAChangeThatDidNotLandIsUndoneWithoutAsking() async {
        let log = Log(), returns = Returns()
        let outcome = await trial(log, returns, applies: false).run { XCTFail("asked"); return true }
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(returns.count, 1)
    }

    func testAKeepThatFailsGoesBack() async {
        let log = Log(), returns = Returns()
        let outcome = await trial(log, returns, keeps: false).run { true }
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(returns.count, 1)
    }

    /// A frozen app never answers. The picture must come back anyway, once, and a late Keep must not undo that.
    func testNoAnswerGoesBackByItself() async {
        let log = Log(), returns = Returns()
        let outcome = await trial(log, returns, seconds: 0.1, grace: 0.1).run {
            try? await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(returns.count, 1, "went back while the question was still open")
            return true
        }
        let events = await log.events
        XCTAssertEqual(outcome, .wentBack)
        XCTAssertEqual(events, ["apply"])
        XCTAssertEqual(returns.count, 1)
    }
}

final class CheckupCommandTests: XCTestCase {
    private let display = CrispControlDisplay(id: 4, name: "Dell", brightness: 50, isBuiltin: false, uuid: "U", connected: true)

    func testParsesAndResolvesItsDisplay() throws {
        guard case let .request(request) = CrispControlCLIModel.parse(arguments: ["display", "checkup", "4"]) else {
            return XCTFail("not a request")
        }
        XCTAssertEqual(request.command, .checkup)
        let result = CrispControlModel.handle(try JSONEncoder().encode(request), displays: [display])
        XCTAssertEqual(result.response.display?.id, 4)
        let missing = CrispControlRequest(command: .checkup, selector: "9")
        XCTAssertEqual(CrispControlModel.handle(try JSONEncoder().encode(missing), displays: [display]).response.ok, false)
    }

    func testPrintsOneBlockPerFinding() {
        let response = CrispControlResponse(ok: true, checkup: [
            .init(topic: "color", level: "idea", title: "Title", detail: "Detail", technical: "Technical", fixable: true),
            .init(topic: "motion", level: "good", title: "Fine", detail: nil, technical: nil, fixable: false)
        ])
        XCTAssertEqual(CrispControlText.render(response, for: .checkup),
                       "IDEA  Title\n         Detail\n         Technical\nGOOD  Fine")
    }
}
