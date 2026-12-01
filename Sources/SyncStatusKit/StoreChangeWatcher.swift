import Foundation
import CoreData
import SwiftData
import DiagnosticsKit

/// Calls `onChange` when a save or an iCloud import touches one of the
/// watched model types, and stays quiet otherwise.
///
/// Every save, local or imported, lands in the store's history. After each
/// save CloudKit also writes its own bookkeeping while it exports, posting a
/// remote-change notification every 200–400 ms for 3–9 s (measured on an
/// iPhone 12) without changing any model. Reacting to every notification
/// redid whole-ledger work 2–3 times a second in wealth; reading the history
/// since the last check and matching entity names doesn't.
///
/// Store history needs iOS 18 / macOS 15.
@available(iOS 18, macOS 15, *)
@MainActor
public final class StoreChangeWatcher {
    /// Which transactions count.
    public enum Origin: Sendable {
        /// Local saves and iCloud imports.
        case all
        /// iCloud imports only, for code that already handles its own saves.
        case imports
    }

    private let container: ModelContainer
    private let entityNames: Set<String>
    private let origin: Origin
    private let onChange: () -> Void
    /// Newest history transaction already checked.
    private var lastToken: DefaultHistoryToken?
    /// Before the first token: only transactions after this count.
    private let since = Date.now
    private var checkQueued = false
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    public init(container: ModelContainer,
                watching types: [any PersistentModel.Type],
                origin: Origin = .all,
                onChange: @escaping () -> Void) {
        self.container = container
        self.entityNames = Set(types.map { Schema.entityName(for: $0) })
        self.origin = origin
        self.onChange = onChange
        let center = NotificationCenter.default
        let names: [Notification.Name] = origin == .all
            ? [ModelContext.didSave, .NSPersistentStoreRemoteChange]
            : [.NSPersistentStoreRemoteChange]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.queueCheck() }
            })
        }
    }

    nonisolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// One history read per run-loop turn, however many notifications came.
    private func queueCheck() {
        guard !checkQueued else { return }
        checkQueued = true
        Task { [weak self] in
            self?.checkQueued = false
            self?.check()
        }
    }

    private func check() {
        var descriptor = HistoryDescriptor<DefaultHistoryTransaction>()
        if let token = lastToken {
            descriptor.predicate = #Predicate { $0.token > token }
        } else {
            let since = since
            descriptor.predicate = #Predicate { $0.timestamp > since }
        }
        let transactions: [DefaultHistoryTransaction]
        do {
            transactions = try ModelContext(container).fetchHistory(descriptor)
        } catch {
            // Can't tell what changed: assume it matters.
            ErrorLog.shared.warning("StoreChanges", "Couldn't read store history", error: error)
            onChange()
            return
        }
        guard let newest = transactions.map(\.token).max() else { return }
        lastToken = newest
        let touched = transactions.contains { transaction in
            guard origin == .all || Self.isImport(transaction) else { return false }
            return transaction.changes.contains { entityNames.contains($0.changedPersistentIdentifier.entityName) }
        }
        if touched { onChange() }
    }

    /// CloudKit's mirroring delegate authors its imports
    /// ("NSCloudKitMirroringDelegate.import").
    private static func isImport(_ transaction: DefaultHistoryTransaction) -> Bool {
        transaction.author?.hasPrefix("NSCloudKitMirroringDelegate") == true
    }
}
