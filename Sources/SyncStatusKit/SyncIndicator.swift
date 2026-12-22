import SwiftUI

extension SyncMonitor {
    /// The toolbar icon's SF Symbol, or nil when there's nothing to say:
    /// routine syncs and "Up to date" stay silent.
    public var indicatorSymbol: String? {
        switch status {
        case .syncing: "icloud.and.arrow.down"
        case .failed, .background(caughtUp: false): "exclamationmark.icloud"
        case .off: "icloud.slash"
        case .idle, .synced, .background(caughtUp: true): lastUploadFailed ? "exclamationmark.icloud" : nil
        }
    }

    var indicatorIsProblem: Bool { indicatorSymbol != nil && status != .syncing }

    var indicatorLabel: String {
        switch status {
        case .syncing: "Syncing with iCloud"
        case .off: "iCloud sync is off"
        default: indicatorIsProblem ? "iCloud sync didn't finish" : "iCloud sync"
        }
    }
}

/// The iCloud icon and its popover (status, any error, last synced, Sync Now).
/// Always visible: use `.syncIndicator(…)`, or show it only while
/// `monitor.indicatorSymbol` is set or `isPresented` is true, so the popover
/// doesn't close when the sync it's showing finishes.
public struct SyncIndicatorButton: View {
    let monitor: SyncMonitor
    /// When given, the popover shows "n of N" with a bar during a download.
    let progress: SyncProgress?
    let problemColor: Color
    @Binding var isPresented: Bool
    let save: () -> Void

    /// `save` runs on Sync Now: saving queues an upload for pending edits.
    /// `problemColor` is for bars that orange doesn't show up on.
    public init(monitor: SyncMonitor, progress: SyncProgress? = nil, problemColor: Color = .orange,
                isPresented: Binding<Bool>, save: @escaping () -> Void) {
        self.monitor = monitor
        self.progress = progress
        self.problemColor = problemColor
        _isPresented = isPresented
        self.save = save
    }

    public var body: some View {
        Button {
            isPresented = true
        } label: {
            icon
                .frame(minWidth: 32, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(monitor.indicatorLabel)
        .accessibilityIdentifier("SyncIndicatorBtn")
        .help(monitor.indicatorLabel)
        .popover(isPresented: $isPresented) {
            SyncIndicatorDetails(monitor: monitor, progress: progress, save: save)
        }
    }

    /// `problemColor` for a problem, otherwise the bar's own button color: a fixed one
    /// could vanish on a colored bar. No symbol animation: a pulse redraws
    /// every frame while it runs.
    @ViewBuilder private var icon: some View {
        let image = Image(systemName: monitor.indicatorSymbol ?? "icloud")
        if monitor.indicatorIsProblem {
            image.foregroundStyle(problemColor)
        } else {
            image
        }
    }
}

private struct SyncIndicatorDetails: View {
    let monitor: SyncMonitor
    let progress: SyncProgress?
    let save: () -> Void

    var body: some View {
        let details = VStack(alignment: .leading, spacing: 12) {
            if monitor.status == .syncing {
                Text("Lists may be incomplete until this finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let progress { SyncProgressView(progress: progress) }
            }
            SyncStatusRow(monitor: monitor, save: save)
        }
        .padding()
        .frame(width: 300, alignment: .leading)
        // Not the bar's: Sync Now would be white on white under a white-tinted bar.
        .tint(.accentColor)
        if #available(iOS 16.4, macOS 13.3, *) {
            details.presentationCompactAdaptation(.popover)
        } else {
            details
        }
    }
}

/// `SyncIndicatorButton` for a header that isn't a toolbar: takes no space
/// until there's something to show.
public struct SyncIndicator: View {
    let monitor: SyncMonitor
    let progress: SyncProgress?
    let save: () -> Void
    @State private var showsDetail = false

    public init(monitor: SyncMonitor, progress: SyncProgress? = nil, save: @escaping () -> Void) {
        self.monitor = monitor
        self.progress = progress
        self.save = save
    }

    public var body: some View {
        if monitor.indicatorSymbol != nil || showsDetail {
            SyncIndicatorButton(monitor: monitor, progress: progress, isPresented: $showsDetail, save: save)
        }
    }
}

private struct SyncIndicatorModifier: ViewModifier {
    let monitor: SyncMonitor
    let progress: SyncProgress?
    let problemColor: Color
    let save: () -> Void
    @State private var showsDetail = false

    func body(content: Content) -> some View {
        // The whole item comes and goes: an empty one leaves a blank glass
        // capsule in the iOS 26 bar.
        let isShown = monitor.indicatorSymbol != nil || showsDetail
        content.toolbar {
            if isShown {
                ToolbarItem(placement: .navigation) {
                    SyncIndicatorButton(monitor: monitor, progress: progress, problemColor: problemColor,
                                        isPresented: $showsDetail, save: save)
                }
            }
        }
    }
}

extension View {
    /// A small iCloud icon at the nav bar's leading edge, only while a long
    /// import runs, after a failure, or while sync is off. Tap for the
    /// details and Sync Now. Goes on a root screen, inside its NavigationStack.
    public func syncIndicator(_ monitor: SyncMonitor, progress: SyncProgress? = nil,
                              problemColor: Color = .orange, save: @escaping () -> Void) -> some View {
        modifier(SyncIndicatorModifier(monitor: monitor, progress: progress, problemColor: problemColor, save: save))
    }
}
