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

    func testIndicatorIsSilentUnlessThereIsSomethingToSay() {
        let m = monitor()
        XCTAssertNil(m.indicatorSymbol)
        m.apply(id: UUID(), activity: .downloading, endedAt: .now, succeeded: true, error: nil)
        XCTAssertNil(m.indicatorSymbol, "up to date is silent")
        m.apply(id: UUID(), activity: .connecting, endedAt: .now, succeeded: false, error: nil)
        XCTAssertNil(m.indicatorSymbol, "signed out of iCloud isn't a nag")
        m.markOff(reason: "test")
        XCTAssertEqual(m.indicatorSymbol, "icloud.slash")
    }

    func testIndicatorShowsAFailedUploadUntilTheNextSuccess() {
        let m = monitor()
        m.apply(id: UUID(), activity: .uploading, endedAt: .now, succeeded: false, error: nil)
        XCTAssertEqual(m.indicatorSymbol, "exclamationmark.icloud")
        XCTAssertTrue(m.indicatorIsProblem)
        m.apply(id: UUID(), activity: .uploading, endedAt: .now, succeeded: true, error: nil)
        XCTAssertNil(m.indicatorSymbol)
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
