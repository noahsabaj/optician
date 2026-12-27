import XCTest
import CoreGraphics

/// Headless tests for the gamma-adjustment persistence key/migration decision core (#32:
/// color temperature applied to the wrong display after a reboot).
final class GammaPersistenceKeyTests: XCTestCase {
    private func targets(_ live: [(id: CGDirectDisplayID, uuid: String)], saved: Set<CGDirectDisplayID>)
        -> [GammaPersistenceKey.MigrationTarget] {
        GammaPersistenceKey.migrationTargets(liveDisplays: live, legacyDisplayIDsWithSavedState: saved)
    }

    private func move(_ id: CGDirectDisplayID, _ uuid: String) -> GammaPersistenceKey.MigrationTarget {
        .init(legacyKey: GammaPersistenceKey.legacyKey(for: id), uuidKey: GammaPersistenceKey.uuidKey(for: uuid))
    }

    /// The UUID key and the legacy key for the same display never collide.
    func testUUIDKeyIsDistinctFromLegacyKey() {
        let uuidKey = GammaPersistenceKey.uuidKey(for: "1234")
        let legacyKey = GammaPersistenceKey.legacyKey(for: 1234)
        XCTAssertNotEqual(uuidKey, legacyKey)
        XCTAssertTrue(uuidKey.contains("1234"))
        XCTAssertTrue(legacyKey.hasSuffix("1234"))
    }

    func testKeysDifferPerDisplay() {
        XCTAssertNotEqual(GammaPersistenceKey.legacyKey(for: 1), GammaPersistenceKey.legacyKey(for: 2))
        XCTAssertNotEqual(GammaPersistenceKey.uuidKey(for: "aaa"), GammaPersistenceKey.uuidKey(for: "bbb"))
    }

    // MARK: - Migration: the core issue #32 fix

    /// Each live display whose current id has a legacy entry migrates to its own UUID key, and no other.
    func testLiveDisplaysWithALegacyEntryMigrate() {
        XCTAssertEqual(targets([(501, "uuid-A")], saved: [501]), [move(501, "uuid-A")])
        XCTAssertEqual(targets([(1, "uuid-left"), (2, "uuid-right")], saved: [2]), [move(2, "uuid-right")])
        XCTAssertEqual(targets([(1, "uuid-A"), (2, "uuid-B"), (3, "uuid-C")], saved: [1, 3]), [move(1, "uuid-A"), move(3, "uuid-C")])
    }

    /// An entry saved under an id no live display has now (the display is gone, or a reboot gave it another
    /// id) is never guessed at, and nothing live or nothing saved moves nothing.
    func testNothingElseMigrates() {
        for (live, saved) in [([(1, "uuid-A")], [999]), ([(501, "uuid-A")], []), ([], [501]), ([], [])]
            as [([(id: CGDirectDisplayID, uuid: String)], Set<CGDirectDisplayID>)] {
            XCTAssertEqual(targets(live, saved: saved), [], "live \(live), saved \(saved)")
        }
    }
}
