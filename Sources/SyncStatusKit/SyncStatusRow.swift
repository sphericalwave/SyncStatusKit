import SwiftUI

/// One line saying what iCloud sync is doing: a spinner while it runs, when
/// it last finished, or that something is wrong. For a sidebar footer or a
/// Settings row.
public struct SyncStatusLabel: View {
    let monitor: SyncMonitor

    public init(monitor: SyncMonitor) {
        self.monitor = monitor
    }

    public var body: some View {
        // Re-render each minute so "Synced 2 min ago" stays true.
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            HStack(spacing: 6) {
                icon
                Text(title)
                    .foregroundStyle(isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            .font(.callout)
        }
        .accessibilityElement(children: .combine)
    }

    private var isProblem: Bool {
        monitor.activity == nil && (monitor.offReason != nil || monitor.lastError != nil)
    }

    @ViewBuilder private var icon: some View {
        if monitor.activity != nil {
            ProgressView().controlSize(.small)
        } else if monitor.offReason != nil {
            Image(systemName: "icloud.slash").foregroundStyle(.orange)
        } else if monitor.lastError != nil {
            Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
        } else if monitor.lastSynced != nil {
            Image(systemName: "checkmark.icloud").foregroundStyle(.secondary)
        } else {
            Image(systemName: "icloud").foregroundStyle(.secondary)
        }
    }

    private var title: String {
        switch monitor.activity {
        case .uploading: return "Uploading to iCloud…"
        case .downloading: return "Downloading from iCloud…"
        case .connecting: return "Connecting to iCloud…"
        case nil: break
        }
        if monitor.offReason != nil { return "iCloud sync is off" }
        if monitor.lastError != nil { return "iCloud sync problem" }
        if let date = monitor.lastSynced {
            return Date.now.timeIntervalSince(date) < 60
                ? "Synced just now"
                : "Synced \(date.formatted(.relative(presentation: .numeric)))"
        }
        return "Waiting for iCloud"
    }
}

/// Settings › Data: iCloud sync status, "Last synced", the error spelled
/// out, and Sync Now.
public struct SyncStatusRow: View {
    let monitor: SyncMonitor
    let save: () -> Void

    @State private var refreshing = false
    @State private var outcome: String?

    /// `save` runs on Sync Now: saving queues an upload for pending edits.
    public init(monitor: SyncMonitor, save: @escaping () -> Void) {
        self.monitor = monitor
        self.save = save
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("iCloud sync") {
                SyncStatusLabel(monitor: monitor)
            }
            if let reason = monitor.offReason {
                Text("Your data opened without iCloud sync this launch, so changes stay on this device. Quit and reopen to try again. \(reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else if let error = monitor.lastError {
                Text("\(error) It retries on its own; keep the app open on Wi-Fi.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let last = monitor.lastSynced {
                Text("Last synced \(SyncFormat.when(last))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if monitor.offReason == nil {
                HStack(spacing: 8) {
                    Button {
                        Task { await syncNow() }
                    } label: {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath.icloud")
                    }
                    .disabled(refreshing)
                    if refreshing { ProgressView().controlSize(.small) }
                    if let outcome {
                        Text(outcome).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func syncNow() async {
        refreshing = true
        outcome = nil
        let finished = await monitor.refresh(save: save)
        refreshing = false
        outcome = finished ? "Done." : "iCloud hasn't answered yet; it keeps trying."
    }
}
