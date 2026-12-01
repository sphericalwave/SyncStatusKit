#if os(iOS)
import BackgroundTasks
import DiagnosticsKit
import UIKit

/// Lets CloudKit sync run to completion without the app on screen (iOS).
///
/// - While charging: a `BGProcessingTask` that only runs on power and
///   network. Opening the store starts CloudKit's own import and export; this
///   waits for them to go quiet, then records the outcome for the banner.
///   Large imports (whole-zone re-fetches after a schema change take
///   5–30 min) can't finish in a silent push's ~30 s.
/// - Leaving the app mid-sync: `beginBackgroundTask` buys the usual ~30 s so
///   the batch in flight can finish cleanly.
///
/// The app lists `taskIdentifier` under `BGTaskSchedulerPermittedIdentifiers`
/// and `processing` under `UIBackgroundModes`.
@MainActor
public final class BackgroundSync {
    public let taskIdentifier: String
    /// Upper bound for one run; the system may expire it sooner.
    private static let runTimeout: Duration = .seconds(45 * 60)
    /// Earliest gap between runs, so a caught-up phone isn't woken all night.
    private static let minimumGap: TimeInterval = 60 * 60

    /// Returns the live monitor, opening the store if a background launch
    /// hasn't yet; nil when there's no live store (tests, recovery screen).
    private let monitor: @MainActor () -> SyncMonitor?
    /// Saves pending edits, which queues them for upload.
    private let save: @MainActor () -> Void
    private var graceTask: UIBackgroundTaskIdentifier = .invalid
    private var graceWait: Task<Void, Never>?

    public init(taskIdentifier: String,
                monitor: @escaping @MainActor () -> SyncMonitor?,
                save: @escaping @MainActor () -> Void) {
        self.taskIdentifier = taskIdentifier
        self.monitor = monitor
        self.save = save
    }

    /// Must run before launch finishes (the App's init).
    public func register() {
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.run(task)
            }
        }
        if !registered { ErrorLog.shared.warning("Sync", "Background sync task not registered") }
    }

    /// Asks for the next charging + network run (replaces any pending one).
    public func schedule() {
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.minimumGap)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Simulator and some states refuse; nothing to recover.
            ErrorLog.shared.warning("Sync", "Couldn't schedule background sync", error: error)
        }
    }

    /// App moved to the background: schedule the charging run, and if a sync
    /// is mid-flight, hold the app awake briefly so it can finish.
    public func didEnterBackground() {
        guard let monitor = monitor() else { return }
        schedule()
        guard monitor.isBusy, graceTask == .invalid else { return }
        graceTask = UIApplication.shared.beginBackgroundTask(withName: "iCloud sync") { [weak self] in
            MainActor.assumeIsolated { self?.endGrace() }
        }
        guard graceTask != .invalid else { return }
        graceWait = Task { [weak self] in
            // Short quiet window: the system cuts this off at ~30 s anyway.
            _ = await monitor.waitForQuiet(3, timeout: .seconds(60))
            self?.endGrace()
        }
    }

    /// Back on screen: the grace time isn't needed any more.
    public func didBecomeActive() {
        endGrace()
        monitor()?.showBackgroundRunIfNew()
    }

    private func endGrace() {
        graceWait?.cancel()
        graceWait = nil
        guard graceTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(graceTask)
        graceTask = .invalid
    }

    private func run(_ task: BGProcessingTask) {
        guard let monitor = monitor() else {
            task.setTaskCompleted(success: false)
            return
        }
        schedule()
        let start = Date.now
        save()
        let wait = Task {
            let quiet = await monitor.waitForQuiet(timeout: Self.runTimeout)
            return quiet && monitor.caughtUp(since: start)
        }
        task.expirationHandler = { wait.cancel() }
        Task {
            let caughtUp = await wait.value
            monitor.recordBackgroundRun(caughtUp: caughtUp)
            task.setTaskCompleted(success: caughtUp)
        }
    }
}
#endif
