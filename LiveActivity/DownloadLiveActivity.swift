import ActivityKit
import SwiftUI
import WidgetKit

@main
struct tyDBLiveBundle: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivity()
        MemeLiveActivity()
        MemeWidget()
    }
}

private extension DownloadAttributes.ContentState {
    var percent: String { "\(Int((progress * 100).rounded()))%" }
    var symbol: String {
        switch phase {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        default: return "arrow.down.circle.fill"
        }
    }
    var tint: Color { phase == .done ? .green : phase == .failed ? .red : .white }
    var label: String {
        switch phase {
        case .done: return "Saved to Photos"
        case .failed: return "Couldn't save"
        case .saving: return "Saving…"
        case .downloading: return remaining > 0 ? "Downloading · \(remaining) more" : "Downloading"
        }
    }
}

struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadAttributes.self) { context in
            // Lock Screen / banner
            let s = context.state
            HStack(spacing: 12) {
                Image(systemName: s.symbol).font(.title2).foregroundStyle(s.tint)
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.label).font(.subheadline.weight(.semibold))
                    ProgressView(value: s.phase == .done ? 1 : s.progress).tint(s.tint)
                    Text(s.fileName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                if s.phase == .downloading {
                    Text(s.percent).font(.title3.monospacedDigit().weight(.semibold))
                }
            }
            .padding(16)
            .activityBackgroundTint(.black.opacity(0.55))
            .foregroundStyle(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: s.symbol).font(.title2).foregroundStyle(s.tint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if s.phase == .downloading { Text(s.percent).font(.title3.monospacedDigit().weight(.semibold)) }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(s.label).font(.subheadline.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ProgressView(value: s.phase == .done ? 1 : s.progress).tint(s.tint)
                }
            } compactLeading: {
                Image(systemName: s.symbol).foregroundStyle(s.tint)
            } compactTrailing: {
                if s.phase == .done { Image(systemName: "checkmark").foregroundStyle(.green) }
                else { Text(s.percent).font(.caption.monospacedDigit()).frame(width: 36) }
            } minimal: {
                Image(systemName: s.phase == .done ? "checkmark" : "arrow.down").foregroundStyle(s.tint)
            }
        }
    }
}
