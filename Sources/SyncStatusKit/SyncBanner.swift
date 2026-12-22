import SwiftUI

/// Bar pinned above a list while iCloud is importing, so an empty or short
/// list isn't read as the real one. Shows a brief "Up to date" when a visible
/// import finishes, and stays up after a failure until the next try.
public struct SyncBanner: View {
    let monitor: SyncMonitor
    let appName: String
    /// When given, a download shows "n of N" with a bar.
    let progress: SyncProgress?

    public init(monitor: SyncMonitor, appName: String = SyncBanner.defaultAppName, progress: SyncProgress? = nil) {
        self.monitor = monitor
        self.appName = appName
        self.progress = progress
    }

    /// The progress block, only while an import is showing.
    private var showsProgress: Bool { status == .syncing && progress != nil }

    /// The bundle's display name, for "Keep … open".
    public static var defaultAppName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "the app"
    }

    private var status: SyncMonitor.Status { monitor.status }

    public var body: some View {
        HStack(spacing: 12) {
            icon
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if showsProgress, let progress {
                    SyncProgressView(progress: progress)
                }
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.15))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var icon: some View {
        switch status {
        case .syncing: ProgressView().controlSize(.small)
        case .synced, .background(caughtUp: true):
            Image(systemName: "checkmark.icloud.fill").foregroundStyle(.green)
        case .failed, .background(caughtUp: false):
            Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(.orange)
        case .off: Image(systemName: "icloud.slash.fill").foregroundStyle(.orange)
        case .idle: EmptyView()
        }
    }

    private var tint: Color {
        switch status {
        case .synced, .background(caughtUp: true): .green
        case .failed, .background(caughtUp: false), .off: .orange
        default: .accentColor
        }
    }

    private var title: String {
        switch status {
        case .syncing: showsProgress ? "Downloading from iCloud…" : "Syncing with iCloud…"
        case .synced: "Up to date"
        case .failed: "iCloud sync didn't finish"
        case .background(caughtUp: true): "Caught up while charging"
        case .background(caughtUp: false): "Background sync didn't finish"
        case .off: "iCloud sync is off"
        case .idle: ""
        }
    }

    private var lastLine: String? {
        guard let lastSynced = monitor.lastSynced else { return nil }
        return "Last synced \(SyncFormat.when(lastSynced))."
    }

    /// The last background run, when it was within the past day.
    private var backgroundLine: String? {
        guard let run = monitor.lastBackgroundRun, run.endedAt.timeIntervalSinceNow > -86_400 else { return nil }
        let time = run.endedAt.formatted(date: .omitted, time: .shortened)
        return run.caughtUp ? "Background sync caught up at \(time)." : "Background sync at \(time) didn't finish."
    }

    private var detail: String? {
        let lines: [String?]
        switch status {
        case .syncing:
            lines = ["Lists may be incomplete. Keep \(appName) open until this finishes.", lastLine, backgroundLine]
        case .failed:
            lines = ["Lists may be out of date. It will retry next time.", lastLine, backgroundLine]
        case .synced, .background(caughtUp: true):
            lines = [lastLine]
        case .background(caughtUp: false):
            lines = ["It will try again next time it's charging.", lastLine]
        case .off:
            lines = ["Your data opened on this device only. Changes won't reach your other devices until \(appName) reopens with sync.", lastLine]
        case .idle:
            lines = []
        }
        let text = lines.compactMap { $0 }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}

private struct SyncBannerModifier: ViewModifier {
    let monitor: SyncMonitor
    let appName: String
    let progress: SyncProgress?

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if monitor.status != .idle {
                SyncBanner(monitor: monitor, appName: appName, progress: progress)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.default, value: monitor.status)
    }
}

extension View {
    /// The old full-width banner; the standard is `.syncIndicator` since 2026-12-05.
    /// Pins the iCloud sync banner above this list while an import runs, on
    /// failure, or while sync is off.
    /// With `progress`, a download shows "n of N" and a bar.
    @available(*, deprecated, message: "Use .syncIndicator(_:save:) inside the NavigationStack")
    public func syncBanner(_ monitor: SyncMonitor, appName: String = SyncBanner.defaultAppName,
                           progress: SyncProgress? = nil) -> some View {
        modifier(SyncBannerModifier(monitor: monitor, appName: appName, progress: progress))
    }
}

enum SyncFormat {
    /// "3:12 AM" today, "Nov 8, 11:40 PM" before.
    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}
