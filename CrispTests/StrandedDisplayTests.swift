import CoreGraphics
import XCTest

/// Displays that are off, as the window server lists them: without a UUID, and among the closed built-in and every
/// empty port (measured 2026-12-27 on a closed laptop with one monitor: five IDs, one of them lit).
final class StrandedDisplayTests: XCTestCase {
    private typealias Port = StrandedDisplay.Port
    private typealias Step = StrandedDisplay.Step

    private let office = DDCServiceMatcher.Identity(vendor: 1, product: 10, serial: 100)
    private let home = DDCServiceMatcher.Identity(vendor: 2, product: 20, serial: 200)

    /// A laptop with its lid closed: "main" is lit on port 2, `lit` adds others, and everything else is off.
    private func desk(lit: [CGDirectDisplayID: String?] = [:], off: [CGDirectDisplayID: String] = [:]) -> [StrandedDisplay.Listed] {
        let lit = lit.merging([2: "main"]) { _, main in main }
        return (1...5).map { id in
            .init(id: id, uuid: lit[id] ?? off[id], isOnline: lit.keys.contains(id))
        }
    }

    /// The step for "office", which a soft reconnect turned off at port 4. A port not given can't be read.
    private func step(
        monitor: DDCServiceMatcher.Identity? = nil, listed: [StrandedDisplay.Listed]? = nil,
        disconnected: [StrandedDisplay.Held] = [], blinking: [StrandedDisplay.Held] = [], ports: [CGDirectDisplayID: Port] = [:]
    ) -> Step {
        StrandedDisplay(uuid: "office", displayID: 4, monitor: monitor).step(
            listed: listed ?? desk(), disconnected: disconnected, blinking: blinking, port: { ports[$0] ?? .unreadable })
    }

    // MARK: - After a crash

    func testAfterACrashTheMarkedDisplayIsTurnedOn() {
        XCTAssertEqual(step(monitor: office, ports: [4: .monitor(office)]), .turnOn(4))
    }

    /// With no other screen the list shrinks to a placeholder. The last ID still works then.
    func testTheOnlyDisplayIsTurnedOnThoughNothingListsIt() {
        let placeholder = [StrandedDisplay.Listed(id: 77, uuid: "placeholder", isOnline: true)]
        XCTAssertEqual(step(monitor: office, listed: placeholder), .turnOn(4))
        XCTAssertEqual(step(monitor: office, listed: [], ports: [4: .monitor(office)]), .turnOn(4))
    }

    func testALitDisplayIsForgottenWhateverItsID() {
        for id: CGDirectDisplayID in [4, 5] {
            let step = StrandedDisplay(uuid: "office", displayID: 4, monitor: office).step(
                listed: desk(lit: [id: "office"]), disconnected: [], blinking: [],
                port: { _ in XCTFail("the port says nothing about a lit display"); return .empty })
            XCTAssertEqual(step, .forget, "lit as \(id)")
        }
    }

    /// Turning on an empty port can leave a screen with nothing behind it (#91).
    func testAnUnpluggedDisplayWaits() {
        XCTAssertEqual(step(monitor: office, ports: [4: .empty]), .wait)
    }

    /// DisplayLink has no port, so nothing but the ID can tell. The same for a port that showed nothing even while the
    /// display was lit: being empty now means nothing.
    func testADisplayWhosePortNeverSaidAnythingIsTurnedOnByItsID() {
        XCTAssertEqual(step(), .turnOn(4))
        XCTAssertEqual(step(ports: [4: .empty]), .turnOn(4))
        XCTAssertEqual(step(ports: [4: .monitor(home)]), .turnOn(4))
        XCTAssertEqual(step(disconnected: [("home", 4)], ports: [4: .monitor(home)]), .wait)
    }

    // MARK: - Disconnected on purpose

    func testADisplayTheUserDisconnectedStaysOff() {
        XCTAssertEqual(step(monitor: office, disconnected: [("office", 4)], ports: [4: .monitor(office)]), .forget,
                       "the marked display itself")
        XCTAssertEqual(step(monitor: office, disconnected: [("home", 4)], ports: [4: .monitor(home)]), .wait,
                       "its port shows another monitor")
        XCTAssertEqual(step(monitor: office, disconnected: [("home", 4)]), .wait,
                       "only the ID is known, and it is the last one of a disconnected display")
        XCTAssertEqual(step(disconnected: [("home", 4)]), .wait, "marked without a port")
    }

    /// A record keeps the last ID its display had, and at another desk that is this display's ID.
    func testARecordFromAnotherDeskDoesNotKeepItDark() {
        XCTAssertEqual(step(monitor: office, disconnected: [("home", 4)], ports: [4: .monitor(office)]), .turnOn(4))
        XCTAssertEqual(step(monitor: office, disconnected: [("home", 3)]), .turnOn(4))
    }

    /// Two of one model without a serial number look the same at the port: then the ID has a say.
    func testATwinWithoutASerialNumberIsNotTakenForIt() {
        let twin = DDCServiceMatcher.Identity(vendor: 3, product: 30, serial: 0)
        XCTAssertEqual(step(monitor: twin, disconnected: [("twin", 4)], ports: [4: .monitor(twin)]), .wait)
        XCTAssertEqual(step(monitor: twin, blinking: [("twin", 4)], ports: [4: .monitor(twin)]), .wait)
        XCTAssertEqual(step(monitor: twin, disconnected: [("twin", 3)], ports: [4: .monitor(twin)]), .turnOn(4))
    }

    // MARK: - In the middle of a soft reconnect

    func testADisplayInTheMiddleOfASoftReconnectIsLeftAlone() {
        XCTAssertEqual(step(monitor: office, blinking: [("office", 4)], ports: [4: .monitor(office)]), .wait, "its own")
        XCTAssertEqual(step(monitor: office, blinking: [("home", 4)], ports: [4: .monitor(home)]), .wait, "another monitor's")
        XCTAssertEqual(step(blinking: [("home", 4)]), .wait, "another display's, without a port")
        XCTAssertEqual(step(monitor: office, blinking: [("home", 3)], ports: [4: .monitor(office)]), .turnOn(4), "at another port")
    }

    // MARK: - The ID now belongs to another monitor

    func testAnIDThatWentToAnotherMonitorIsLeftAlone() {
        XCTAssertEqual(step(monitor: office, listed: desk(lit: [4: "home"]), ports: [4: .monitor(home)]), .wait, "lit")
        XCTAssertEqual(step(listed: desk(lit: [4: "home"])), .wait, "lit, without a port")
        XCTAssertEqual(step(monitor: office, ports: [4: .monitor(home)]), .wait, "off, turned off by another app")
        let twin = DDCServiceMatcher.Identity(vendor: office.vendor, product: office.product, serial: 101)
        XCTAssertEqual(step(monitor: office, ports: [4: .monitor(twin)]), .wait, "the same model, another unit")
    }

    // MARK: - UUIDs

    /// A display that just came can be without one for a moment: too early to say which it is.
    func testALitDisplayWithoutAUUIDDecidesNothing() {
        XCTAssertEqual(step(monitor: office, listed: desk(lit: [4: String?.none]), ports: [4: .monitor(office)]), .wait)
    }

    /// Should a version of macOS give an off display its UUID, that beats the saved ID.
    func testAUUIDOfAnOffDisplayBeatsTheSavedID() {
        XCTAssertEqual(step(monitor: office, listed: desk(off: [5: "office"]), ports: [5: .monitor(office)]), .turnOn(5))
        XCTAssertEqual(step(monitor: office, listed: desk(off: [4: "home", 5: "office"]), ports: [5: .empty]), .wait)
    }

    /// The same with its old ID still listed: it is lit, whichever comes first.
    func testALitDisplayBeatsItsOwnOldID() {
        let listed = desk(lit: [5: "office"], off: [4: "office"])
        for order in [listed, listed.reversed()] {
            XCTAssertEqual(step(monitor: office, listed: order, ports: [4: .monitor(office)]), .forget)
        }
    }

    // MARK: - All of them

    /// "a", "b" and so on, dark at ports 3, 4 and so on.
    private func next(
        _ uuids: [String], tries: [String: Int] = [:], listed: [StrandedDisplay.Listed]? = nil,
        disconnected: [StrandedDisplay.Held] = [], blinking: Set<String> = []
    ) -> (turnOn: StrandedDisplay.Target?, forget: [String]) {
        let marked = uuids.enumerated().map { StrandedDisplay(uuid: $1, displayID: CGDirectDisplayID($0 + 3)) }
        return StrandedDisplay.next(in: marked, tries: tries, listed: listed ?? desk(), disconnected: disconnected,
                                    blinking: blinking, port: { _ in .unreadable })
    }

    func testEachIsTriedThreeTimesInTurns() {
        var tries: [String: Int] = [:]
        var order: [String] = []
        while let target = next(["a", "b"], tries: tries).turnOn, order.count < 10 {
            order.append(target.uuid)
            tries[target.uuid, default: 0] += 1
        }
        XCTAssertEqual(order, ["a", "b", "a", "b", "a", "b"])
        XCTAssertEqual(next(["a", "b"], tries: ["a": 3, "b": 2]).turnOn, .init(uuid: "b", id: 4))
        XCTAssertEqual(next(["a", "b"], tries: ["a": 3, "b": 3]).forget, [], "they stay saved for the next wake or launch")
    }

    func testOnlyTheDoneAreForgotten() {
        let result = next(["a", "b", "c"], listed: desk(lit: [3: "a"]), disconnected: [("b", 4)])
        XCTAssertEqual(result.forget, ["a", "b"])
        XCTAssertEqual(result.turnOn, .init(uuid: "c", id: 5))
        XCTAssertNil(next([]).turnOn)
    }

    func testOneInTheMiddleOfASoftReconnectHoldsUpNoOther() {
        XCTAssertEqual(next(["a", "b"], blinking: ["a"]).turnOn, .init(uuid: "b", id: 4))
        XCTAssertNil(next(["a"], blinking: ["a"]).turnOn)
        XCTAssertEqual(next(["a"], blinking: ["a"]).forget, [])
    }

    // MARK: - Saved lists

    func testAListReadsBackAsSaved() throws {
        let list = [StrandedDisplay(uuid: "office", displayID: 4, monitor: office), StrandedDisplay(uuid: "dock", displayID: 7)]
        XCTAssertEqual(StrandedDisplay.list(from: try JSONEncoder().encode(list)), list)
        XCTAssertEqual(StrandedDisplay.list(from: nil), [])
        XCTAssertEqual(StrandedDisplay.list(from: Data("{".utf8)), [])
    }

    /// Before 0.2.3 only UUIDs were saved. Nothing can find such a display while it is off, so it is only ever forgotten.
    func testAnOldListIsReadAndTurnsNothingOn() throws {
        let old = try XCTUnwrap(StrandedDisplay.list(from: ["office"]).first)
        XCTAssertEqual(old, StrandedDisplay(uuid: "office"))
        for listed in [desk(), desk(lit: [4: "office"]), []] {
            XCTAssertEqual(old.step(listed: listed, disconnected: [], blinking: [], port: { _ in .monitor(office) }), .forget)
        }
    }
}
