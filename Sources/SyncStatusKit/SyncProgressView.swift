import SwiftUI

/// Bar + "27,102 of 36,154" for a download, with per-model rows on tap.
/// Without a manifest: an indeterminate bar and the running count.
public struct SyncProgressView: View {
    let progress: SyncProgress
    @State private var showsDetail = false

    public init(progress: SyncProgress) {
        self.progress = progress
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Button {
                showsDetail.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(countLine).monospacedDigit()
                    Image(systemName: showsDetail ? "chevron.up" : "chevron.down")
                        .imageScale(.small)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows each kind of record")
            if showsDetail {
                ForEach(progress.items) { item in
                    HStack {
                        Text(item.name)
                        Spacer()
                        Text(item.expected.map { "\(item.local.formatted()) of \($0.formatted())" }
                             ?? item.local.formatted())
                            .monospacedDigit()
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var countLine: String {
        guard let expected = progress.expected else {
            return "\(progress.local.formatted()) items so far"
        }
        if progress.local >= expected { return "\(expected.formatted()) of \(expected.formatted()), finishing up" }
        return "\(progress.local.formatted()) of \(expected.formatted())"
    }
}
