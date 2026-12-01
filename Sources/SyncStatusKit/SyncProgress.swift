import CloudKit
import Foundation
import Observation
import DiagnosticsKit

/// "Downloading from iCloud: n of N" for big transfers (first download after
/// install or an import on another device).
///
/// CloudKit reports events, never totals, so devices share a small count
/// manifest: after an upload finishes with no download in flight, a device
/// publishes how many records of each model it holds. A downloading device
/// compares its own counts to that manifest.
///
/// The manifest is one record (`SyncManifest`) in the private database's
/// default zone of the app's own container, so no extra entitlement is
/// needed. A device never lowers counts another device published, so a
/// device still mid-download can't shrink the target.
///
/// The bar is only meaningful while a download runs; `SyncBanner` shows it
/// then and hides it with the import.
@Observable
@MainActor
public final class SyncProgress {
    public struct Item: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public let name: String
        public let local: Int
        public let expected: Int?
    }

    /// Per model, in the order `counter` returns them.
    public private(set) var items: [Item] = []
    /// When the manifest was written, if one exists.
    public private(set) var manifestDate: Date?

    /// Records held here, across all models.
    public var local: Int { items.reduce(0) { $0 + $1.local } }
    /// Records the manifest says to expect, nil without a manifest.
    public var expected: Int? {
        guard manifest != nil else { return nil }
        return items.reduce(0) { $0 + max($1.expected ?? 0, $1.local) }
    }
    /// 0…1 with a manifest, nil without one (indeterminate bar).
    public var fraction: Double? {
        guard let expected, expected > 0 else { return nil }
        return min(Double(items.reduce(0) { $0 + min($1.local, $1.expected ?? $1.local) }) / Double(expected), 1)
    }

    @ObservationIgnored private var manifest: [String: Int]?
    @ObservationIgnored private var manifestDevice: String?
    @ObservationIgnored private let counter: @MainActor () -> [(String, Int)]
    @ObservationIgnored private let database: CKDatabase
    @ObservationIgnored private let recordID: CKRecord.ID
    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var observer: Task<Void, Never>?

    private static let deviceKey = "syncProgressDeviceID"

    /// - containerIdentifier: the store's CloudKit container.
    /// - name: distinguishes stores sharing a container.
    /// - counter: record counts per model in the synced store, e.g. a
    ///   `ModelContext.fetchCount` per model. Called on the main actor every
    ///   couple of seconds during a download, so keep it to count queries.
    public init(containerIdentifier: String, name: String = "default",
                counter: @escaping @MainActor () -> [(String, Int)],
                defaults: UserDefaults = .standard) {
        self.counter = counter
        database = CKContainer(identifier: containerIdentifier).privateCloudDatabase
        recordID = CKRecord.ID(recordName: "sync-manifest-\(name)")
        if let id = defaults.string(forKey: Self.deviceKey) {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Self.deviceKey)
        }
    }

    /// Follows `monitor`: counts while a download runs, publishes after an
    /// upload when nothing is downloading. Call once, for the live store.
    public func start(monitor: SyncMonitor) {
        guard observer == nil else { return }
        recount()
        Task { await fetchManifest() }
        // A device that launches already holding the data publishes once
        // sync goes quiet (the guard in `publish` stops a partial device).
        Task { [weak self] in
            guard await monitor.waitForQuiet(20, timeout: .seconds(600)), monitor.lastError == nil else { return }
            self?.schedulePublish()
        }
        observer = Task { [weak self] in
            var wasDownloading = false
            var wasUploading = false
            while !Task.isCancelled {
                guard let self else { return }
                let downloading = monitor.running.values.contains(.downloading)
                let uploading = monitor.running.values.contains(.uploading)
                if downloading {
                    if !wasDownloading { await self.fetchManifest() }
                    self.recount()
                } else if wasDownloading {
                    self.recount()
                }
                if wasUploading, !uploading, !downloading, monitor.lastError == nil {
                    self.schedulePublish()
                }
                wasDownloading = downloading
                wasUploading = uploading
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Re-reads local counts.
    public func recount() {
        let counts = counter()
        items = counts.map { Item(name: $0.0, local: $0.1, expected: manifest?[$0.0]) }
    }

    /// Reads the manifest from iCloud.
    public func fetchManifest() async {
        do {
            let record = try await database.record(for: recordID)
            apply(record)
        } catch let error as CKError where error.code == .unknownItem {
            manifest = nil
        } catch {
            ErrorLog.shared.warning("Sync", "Couldn't read the sync manifest", error: error)
        }
        recount()
    }

    /// Publishes this device's counts a few seconds after uploads settle.
    public func schedulePublish() {
        publishTask?.cancel()
        publishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            await self.publish()
        }
    }

    /// Writes this device's counts as the manifest, unless that would lower a
    /// count another device published (this device may still be catching up).
    public func publish() async {
        await fetchManifest()
        let counts = Dictionary(counter(), uniquingKeysWith: { a, _ in a })
        if let manifest, manifestDevice != deviceID,
           manifest.contains(where: { counts[$0.key, default: 0] < $0.value }) {
            return
        }
        guard counts != manifest else { return }
        do {
            let record = (try? await database.record(for: recordID)) ?? CKRecord(recordType: "SyncManifest", recordID: recordID)
            record["countsJSON"] = String(decoding: try JSONEncoder().encode(counts), as: UTF8.self)
            record["deviceID"] = deviceID
            record["writtenAt"] = Date.now
            let saved = try await database.save(record)
            apply(saved)
            recount()
        } catch {
            ErrorLog.shared.warning("Sync", "Couldn't publish the sync manifest", error: error)
        }
    }

    private func apply(_ record: CKRecord) {
        guard let json = record["countsJSON"] as? String,
              let counts = try? JSONDecoder().decode([String: Int].self, from: Data(json.utf8)) else { return }
        manifest = counts
        manifestDevice = record["deviceID"] as? String
        manifestDate = record["writtenAt"] as? Date
    }
}
