import CloudKit
import CoreData
import Foundation
import Observation
import SwiftUI

/// After a delete and reinstall the store is empty until CloudKit's first
/// import lands. This holds the app on a "Restoring from iCloud" screen for
/// that import instead of showing empty lists or onboarding.
///
/// Waits only when the store is empty and an iCloud account is available.
/// Done when the store has data, when an import finishes and the store is
/// still empty after a quiet moment (nothing to restore), when setup fails,
/// or when the user chooses not to wait.
@Observable
@MainActor
public final class RestoreGate {
    public enum Phase: Equatable, Sendable {
        case checking
        case restoring
        /// Still waiting after a while: offer to go on without it.
        case takingLonger
        case done
    }

    public private(set) var phase: Phase = .done

    public var isWaiting: Bool { phase != .done }

    @ObservationIgnored private let containerIdentifier: String
    @ObservationIgnored private let quietDelay: Duration
    @ObservationIgnored private let takingLongerDelay: Duration
    @ObservationIgnored private var isEmpty: () -> Bool = { false }
    @ObservationIgnored private var importing = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var quietTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    public init(containerIdentifier: String,
                quietDelay: Duration = .seconds(2.5),
                takingLongerDelay: Duration = .seconds(12)) {
        self.containerIdentifier = containerIdentifier
        self.quietDelay = quietDelay
        self.takingLongerDelay = takingLongerDelay
    }

    nonisolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Call once at launch, before the first frame, for the live store only.
    /// `isEmpty` says whether the store has none of the user's data yet.
    public func begin(isEmpty: @escaping () -> Bool) {
        self.isEmpty = isEmpty
        guard isEmpty() else {
            phase = .done
            return
        }
        phase = .checking
        observe()
        tasks.append(Task { [weak self, containerIdentifier] in
            let status = (try? await CKContainer(identifier: containerIdentifier).accountStatus()) ?? .couldNotDetermine
            guard let self else { return }
            switch status {
            case .available, .temporarilyUnavailable:
                if self.phase == .checking { self.phase = .restoring }
            default:
                self.finish()
            }
        })
        tasks.append(Task { [weak self, takingLongerDelay] in
            try? await Task.sleep(for: takingLongerDelay)
            guard let self, !Task.isCancelled else { return }
            if self.phase == .checking || self.phase == .restoring { self.phase = .takingLonger }
        })
    }

    /// The user chose not to wait.
    public func continueWithoutWaiting() {
        finish()
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event else { return }
            let type = event.type
            let ended = event.endDate != nil
            let succeeded = event.succeeded
            MainActor.assumeIsolated { self?.apply(type: type, ended: ended, succeeded: succeeded) }
        })
        observers.append(center.addObserver(
            forName: .NSPersistentStoreRemoteChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkStore() }
        })
    }

    private func apply(type: NSPersistentCloudKitContainer.EventType, ended: Bool, succeeded: Bool) {
        guard isWaiting else { return }
        switch type {
        case .setup:
            if ended && !succeeded { finish() }
        case .import:
            if !ended {
                importing = true
                quietTask?.cancel()
                if phase == .checking { phase = .restoring }
                return
            }
            importing = false
            guard succeeded else { return }
            checkStore()
            guard isWaiting else { return }
            // Imported and still empty: if nothing else starts, there was
            // nothing to restore.
            quietTask?.cancel()
            quietTask = Task { [weak self, quietDelay] in
                try? await Task.sleep(for: quietDelay)
                guard let self, !Task.isCancelled, !self.importing else { return }
                self.finish()
            }
        default:
            break
        }
    }

    private func checkStore() {
        if isWaiting, !isEmpty() { finish() }
    }

    private func finish() {
        tasks.forEach { $0.cancel() }
        tasks = []
        quietTask?.cancel()
        quietTask = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        phase = .done
    }
}

/// Full-screen wait shown while a `RestoreGate` waits for the first import.
public struct RestoreGateView: View {
    let gate: RestoreGate
    let appName: String

    public init(gate: RestoreGate, appName: String = SyncBanner.defaultAppName) {
        self.gate = gate
        self.appName = appName
    }

    public var body: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Restoring your data from iCloud…")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Keep \(appName) open. This can take a few minutes the first time.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if gate.phase == .takingLonger {
                Text("This is taking a while. You can carry on; your data keeps arriving in the background.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Continue Without Waiting") { gate.continueWithoutWaiting() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .padding(32)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
