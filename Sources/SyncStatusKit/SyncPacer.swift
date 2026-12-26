import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import IOKit.ps
#endif

/// Groups frequent small changes into one save, so iCloud uploads run every
/// few minutes instead of after every change.
///
/// CloudKit-backed stores have no "pause sync" switch: every save queues an
/// upload, which wakes the radio here and pushes a download to the other
/// devices. The only lever is saving less often. Use this for changes the app
/// makes by itself, over and over (play counts, progress); save what the
/// person typed right away, as before.
///
/// Call `changed()` instead of saving. The pacer calls `save` once the oldest
/// unsaved change is `onPower` old when plugged in, `onBattery` old otherwise
/// (Low Power Mode counts as battery). Any other successful save of the same
/// context must call `saved()`, and the app calls `flush()` when the activity
/// ends or it may be suspended.
///
/// Until the save, changes live only in memory. If losing them in a crash
/// matters, the app keeps its own journal.
@MainActor
public final class SyncPacer {
    private let onPower: TimeInterval
    private let onBattery: TimeInterval
    private let isPluggedIn: @MainActor () -> Bool
    private let save: @MainActor () -> Bool

    /// When the oldest unsaved change was made; nil when nothing is waiting.
    private(set) var waitingSince: Date?
    private var timer: Task<Void, Never>?

    /// `save` returns whether it succeeded; a failed one is tried again.
    public convenience init(onPower: TimeInterval = 5 * 60,
                            onBattery: TimeInterval = 30 * 60,
                            save: @escaping @MainActor () -> Bool) {
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        #endif
        self.init(onPower: onPower, onBattery: onBattery, isPluggedIn: Self.devicePluggedIn, save: save)
    }

    init(onPower: TimeInterval, onBattery: TimeInterval,
         isPluggedIn: @escaping @MainActor () -> Bool,
         save: @escaping @MainActor () -> Bool) {
        self.onPower = onPower
        self.onBattery = onBattery
        self.isPluggedIn = isPluggedIn
        self.save = save
    }

    /// Something changed and hasn't been saved.
    public func changed() {
        guard waitingSince == nil else { return }
        waitingSince = .now
        // Checks once per `onPower`, so plugging in is noticed too.
        let step = onPower
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(step), tolerance: .seconds(step / 10))
                guard !Task.isCancelled, let self else { return }
                self.saveIfDue()
            }
        }
    }

    /// Saves now if anything is waiting.
    public func flush() {
        guard waitingSince != nil else { return }
        if save() { saved() }
    }

    /// The waiting changes were saved, by this or any other save.
    public func saved() {
        waitingSince = nil
        timer?.cancel()
        timer = nil
    }

    func saveIfDue(now: Date = .now) {
        guard let waitingSince,
              now.timeIntervalSince(waitingSince) >= (isPluggedIn() ? onPower : onBattery)
        else { return }
        flush()
    }

    private static func devicePluggedIn() -> Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return false }
        #if os(iOS)
        return [.charging, .full].contains(UIDevice.current.batteryState)
        #elseif os(macOS)
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        return source == kIOPMACPowerKey
        #else
        return false
        #endif
    }
}
