import CoreData
import Foundation
import Observation
import DiagnosticsKit

/// One place that knows what iCloud sync is doing, built from
/// `NSPersistentCloudKitContainer.eventChangedNotification` (posted by both
/// Core Data and SwiftData CloudKit stores).
///
/// - `status` drives the banner: it only turns `.syncing` for imports that
///   run longer than a second, says "Up to date" for 2 s, and stays on a
///   failure until the next try.
/// - `activity`, `lastSynced` and `lastError` drive the one-line label and
///   the Settings row.
/// - Failed events go to the DiagnosticsKit error log.
///
/// It never says "synced" unless an event did.
@Observable
@MainActor
public final class SyncMonitor {
    /// What the banner shows.
    public enum Status: Equatable, Sendable {
        case idle
        /// An import from iCloud has run for over a second.
        case syncing
        /// A shown import just finished; cleared after a moment.
        case synced
        /// The last import failed; cleared when the next one starts.
        case failed
        /// Shown once on return after a background (charging) run.
        case background(caughtUp: Bool)
        /// Sync is off this launch (the store opened without it).
        case off
    }

    /// Which way a running event is going.
    public enum Activity: Equatable, Sendable {
        case connecting, downloading, uploading
    }

    /// Outcome of the last background sync run (iOS, while charging).
    public struct BackgroundRun: Equatable, Sendable {
        public let endedAt: Date
        /// An import finished, nothing was left in flight, and nothing failed.
        public let caughtUp: Bool
    }

    public private(set) var status: Status = .idle
    /// End of the last successful import or export, kept across launches.
    public private(set) var lastSynced: Date?
    /// Why the last event failed; cleared by the next success.
    public private(set) var lastError: String?
    /// The last upload failed and nothing has succeeded since: recent changes
    /// may not have reached iCloud.
    public private(set) var lastUploadFailed = false
    /// Set when the app opened its store without sync.
    public private(set) var offReason: String?
    public private(set) var lastBackgroundRun: BackgroundRun?
    /// Events that have started and not ended, by CloudKit's identifier.
    public private(set) var running: [UUID: Activity] = [:]

    /// What's in flight, uploads first: after a local change, that's what the
    /// user is waiting on before another device can see it.
    public var activity: Activity? {
        [Activity.uploading, .downloading, .connecting].first { running.values.contains($0) }
    }

    /// Whether CloudKit has an event (setup, import, export) in flight.
    public var isBusy: Bool { !running.isEmpty }

    @ObservationIgnored private var activeImports: Set<UUID> = []
    @ObservationIgnored private var lastEventAt: Date = .distantPast
    @ObservationIgnored private var lastImport: (endedAt: Date, succeeded: Bool)?
    @ObservationIgnored private var lastExport: (endedAt: Date, succeeded: Bool)?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var observer: NSObjectProtocol?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let log: ErrorLog?

    private static let lastSyncedKey = "syncLastImportAt"
    private static let backgroundRunAtKey = "syncBackgroundRunAt"
    private static let backgroundRunCaughtUpKey = "syncBackgroundRunCaughtUp"
    private static let backgroundRunSeenKey = "syncBackgroundRunSeen"
    private static let backgroundHold: Duration = .seconds(5)
    /// Imports shorter than this never show the banner, so quick catch-ups don't flash.
    private static let showDelay: Duration = .seconds(1)
    private static let syncedHold: Duration = .seconds(2)

    /// `log` nil keeps failures out of the error log (tests).
    public init(defaults: UserDefaults = .standard, log: ErrorLog? = .shared) {
        self.defaults = defaults
        self.log = log
        lastSynced = defaults.object(forKey: Self.lastSyncedKey) as? Date
        if let endedAt = defaults.object(forKey: Self.backgroundRunAtKey) as? Date {
            lastBackgroundRun = BackgroundRun(endedAt: endedAt, caughtUp: defaults.bool(forKey: Self.backgroundRunCaughtUpKey))
        }
    }

    /// Nonisolated: removing an observer is thread-safe, and an isolated
    /// deinit double-frees when a test drops a monitor on iOS.
    nonisolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Starts listening. Call it for the live store only, never a test's.
    public func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event else { return }
            let activity: Activity
            switch event.type {
            case .setup: activity = .connecting
            case .import: activity = .downloading
            case .export: activity = .uploading
            @unknown default: return
            }
            let id = event.identifier
            let endedAt = event.endDate
            let succeeded = event.succeeded
            let error = event.error
            MainActor.assumeIsolated {
                self?.apply(id: id, activity: activity, endedAt: endedAt, succeeded: succeeded, error: error)
            }
        }
    }

    /// The store opened without sync this launch. Shown until relaunch.
    public func markOff(reason: String) {
        offReason = reason
        pending?.cancel()
        pending = nil
        status = .off
        log?.error("Sync", "iCloud sync is off this launch: \(reason)")
    }

    /// One CloudKit event, started (`endedAt == nil`) or finished.
    public func apply(id: UUID, activity: Activity, endedAt: Date?, succeeded: Bool, error: Error?) {
        lastEventAt = .now
        guard let endedAt else {
            running[id] = activity
            if activity == .downloading { importStarted(id) }
            return
        }
        running[id] = nil
        switch activity {
        case .downloading: lastImport = (endedAt, succeeded)
        case .uploading: lastExport = (endedAt, succeeded)
        case .connecting: break
        }
        if succeeded {
            if activity != .connecting {
                lastSynced = endedAt
                defaults.set(endedAt, forKey: Self.lastSyncedKey)
            }
            lastError = nil
            if lastUploadFailed { lastUploadFailed = false }
        } else {
            if activity == .uploading { lastUploadFailed = true }
            lastError = error?.localizedDescription ?? "iCloud sync didn't finish."
            log?.error("Sync", "CloudKit \(Self.name(of: activity)) failed", error: error)
        }
        if activity == .downloading { importEnded(id, succeeded: succeeded) }
    }

    private func importStarted(_ id: UUID) {
        activeImports.insert(id)
        guard status != .off else { return }
        if status != .syncing, status != .idle {
            // Drop a "synced"/background hold so this import can show.
            pending?.cancel()
            pending = nil
            status = .idle
        }
        if status == .idle, pending == nil {
            pending = Task { [weak self] in
                try? await Task.sleep(for: Self.showDelay)
                guard let self, !Task.isCancelled else { return }
                self.pending = nil
                if !self.activeImports.isEmpty { self.status = .syncing }
            }
        }
    }

    private func importEnded(_ id: UUID, succeeded: Bool) {
        activeImports.remove(id)
        guard activeImports.isEmpty, status != .off else { return }
        pending?.cancel()
        pending = nil
        if !succeeded {
            status = .failed
        } else if status == .syncing {
            status = .synced
            pending = Task { [weak self] in
                try? await Task.sleep(for: Self.syncedHold)
                guard let self, !Task.isCancelled else { return }
                self.pending = nil
                if self.status == .synced { self.status = .idle }
            }
        }
    }

    // MARK: Sync Now

    /// Sync Now / pull-to-refresh: runs `save` (which queues an upload for
    /// pending edits), then waits up to `timeout` for the next sync step to
    /// finish. There's no API to force a sync, so the system may still hold it
    /// back (Low Power Mode). Returns whether a step finished in time.
    public func refresh(save: () -> Void, timeout: Duration = .seconds(15)) async -> Bool {
        save()
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await note in NotificationCenter.default.notifications(named: NSPersistentCloudKitContainer.eventChangedNotification) {
                    if let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                        as? NSPersistentCloudKitContainer.Event, event.type != .setup, event.endDate != nil {
                        return true
                    }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let finished = await group.next() ?? false
            group.cancelAll()
            return finished
        }
    }

    // MARK: Background runs

    /// Waits until nothing has been in flight for `quiet` seconds (counted
    /// from the call at the earliest, so a fresh launch gives CloudKit time to
    /// start), or `timeout` passes, or the task is cancelled. Returns whether
    /// it went quiet.
    public func waitForQuiet(_ quiet: TimeInterval = 20, timeout: Duration) async -> Bool {
        let begun = Date.now
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if running.isEmpty, Date.now.timeIntervalSince(max(lastEventAt, begun)) >= quiet { return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// Whether sync caught up since `start`: an import finished successfully
    /// after it, and so did any export. If no event ran at all, nothing was
    /// waiting, so it counts as caught up when the last import didn't fail.
    public func caughtUp(since start: Date) -> Bool {
        guard running.isEmpty else { return false }
        if let lastExport, lastExport.endedAt >= start, !lastExport.succeeded { return false }
        if let lastImport, lastImport.endedAt >= start { return lastImport.succeeded }
        return lastEventAt < start && lastSynced != nil && lastImport?.succeeded != false
    }

    /// Stores a background run's outcome for the banner to show on return.
    public func recordBackgroundRun(caughtUp: Bool) {
        let run = BackgroundRun(endedAt: .now, caughtUp: caughtUp)
        lastBackgroundRun = run
        defaults.set(run.endedAt, forKey: Self.backgroundRunAtKey)
        defaults.set(caughtUp, forKey: Self.backgroundRunCaughtUpKey)
        defaults.set(false, forKey: Self.backgroundRunSeenKey)
    }

    /// On return to the app: shows the last background run's outcome once,
    /// unless an import banner is already up (its detail mentions the run).
    public func showBackgroundRunIfNew() {
        guard let run = lastBackgroundRun, !defaults.bool(forKey: Self.backgroundRunSeenKey) else { return }
        defaults.set(true, forKey: Self.backgroundRunSeenKey)
        guard status == .idle, pending == nil else { return }
        status = .background(caughtUp: run.caughtUp)
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.backgroundHold)
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            if case .background = self.status { self.status = .idle }
        }
    }

    private static func name(of activity: Activity) -> String {
        switch activity {
        case .connecting: "setup"
        case .downloading: "import"
        case .uploading: "export"
        }
    }
}
