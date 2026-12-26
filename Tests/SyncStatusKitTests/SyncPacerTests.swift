import XCTest
@testable import SyncStatusKit

@MainActor
final class SyncPacerTests: XCTestCase {
    private var saves = 0
    private var saveWorks = true
    private var pluggedIn = false

    private func pacer() -> SyncPacer {
        SyncPacer(onPower: 300, onBattery: 1800, isPluggedIn: { self.pluggedIn }) {
            self.saves += 1
            return self.saveWorks
        }
    }

    func testOnBatteryWaitsTheLongInterval() throws {
        let p = pacer()
        p.changed()
        let start = try XCTUnwrap(p.waitingSince)
        p.saveIfDue(now: start.addingTimeInterval(1799))
        XCTAssertEqual(saves, 0)
        p.saveIfDue(now: start.addingTimeInterval(1800))
        XCTAssertEqual(saves, 1)
        XCTAssertNil(p.waitingSince)
    }

    func testPluggingInShortensTheWait() throws {
        let p = pacer()
        p.changed()
        let start = try XCTUnwrap(p.waitingSince)
        p.saveIfDue(now: start.addingTimeInterval(300))
        XCTAssertEqual(saves, 0)
        pluggedIn = true
        p.saveIfDue(now: start.addingTimeInterval(300))
        XCTAssertEqual(saves, 1)
    }

    func testLaterChangesDoNotPushTheSaveBack() throws {
        let p = pacer()
        p.changed()
        let start = try XCTUnwrap(p.waitingSince)
        p.changed()
        XCTAssertEqual(p.waitingSince, start)
    }

    func testFlushSavesOnlyWhatIsWaiting() {
        let p = pacer()
        p.flush()
        XCTAssertEqual(saves, 0)
        p.changed()
        p.flush()
        p.flush()
        XCTAssertEqual(saves, 1)
    }

    func testAnotherSaveClearsTheWait() {
        let p = pacer()
        p.changed()
        p.saved()
        p.flush()
        XCTAssertEqual(saves, 0)
    }

    func testFailedSaveKeepsWaiting() {
        let p = pacer()
        saveWorks = false
        p.changed()
        p.flush()
        XCTAssertNotNil(p.waitingSince)
        saveWorks = true
        p.flush()
        XCTAssertEqual(saves, 2)
        XCTAssertNil(p.waitingSince)
    }

    func testTimerSavesByItself() async throws {
        let p = SyncPacer(onPower: 0.05, onBattery: 0.05, isPluggedIn: { true }) {
            self.saves += 1
            return true
        }
        p.changed()
        for _ in 0..<100 where saves == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(saves, 1)
    }
}
