import XCTest
@testable import SyncStatusKit

@MainActor
final class SyncMonitorTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "SyncMonitorTests-\(UUID().uuidString)")
    }

    private func monitor() -> SyncMonitor { SyncMonitor(defaults: defaults, log: nil) }

    func testStartsIdleWithNothingSynced() {
        let m = monitor()
        XCTAssertEqual(m.status, .idle)
        XCTAssertNil(m.lastSynced)
        XCTAssertNil(m.activity)
    }

    func testRunningEventsShowActivityUploadsFirst() {
        let m = monitor()
        m.apply(id: UUID(), activity: .downloading, endedAt: nil, succeeded: false, error: nil)
        XCTAssertEqual(m.activity, .downloading)
        let upload = UUID()
        m.apply(id: upload, activity: .uploading, endedAt: nil, succeeded: false, error: nil)
        XCTAssertEqual(m.activity, .uploading)
        m.apply(id: upload, activity: .uploading, endedAt: .now, succeeded: true, error: nil)
        XCTAssertEqual(m.activity, .downloading)
    }

    func testSuccessRecordsLastSyncedAndClearsError() {
        let m = monitor()
        let id = UUID()
        m.apply(id: id, activity: .uploading, endedAt: .now, succeeded: false, error: nil)
        XCTAssertNotNil(m.lastError)
        let end = Date()
        m.apply(id: UUID(), activity: .uploading, endedAt: end, succeeded: true, error: nil)
        XCTAssertNil(m.lastError)
        XCTAssertEqual(m.lastSynced, end)
        XCTAssertEqual(SyncMonitor(defaults: defaults, log: nil).lastSynced, end, "kept across launches")
    }

    func testSetupSuccessIsNotASync() {
        let m = monitor()
        m.apply(id: UUID(), activity: .connecting, endedAt: .now, succeeded: true, error: nil)
        XCTAssertNil(m.lastSynced)
    }

    func testFailedImportShowsFailed() {
        let m = monitor()
        let id = UUID()
        m.apply(id: id, activity: .downloading, endedAt: nil, succeeded: false, error: nil)
        m.apply(id: id, activity: .downloading, endedAt: .now, succeeded: false, error: nil)
        XCTAssertEqual(m.status, .failed)
    }

    func testOffStaysOff() {
        let m = monitor()
        m.markOff(reason: "test")
        let id = UUID()
        m.apply(id: id, activity: .downloading, endedAt: nil, succeeded: false, error: nil)
        m.apply(id: id, activity: .downloading, endedAt: .now, succeeded: false, error: nil)
        XCTAssertEqual(m.status, .off)
        XCTAssertEqual(m.offReason, "test")
    }
}
