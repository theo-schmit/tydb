import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// Lock Screen banner and Dynamic Island Live Activity for a random tyDB meme.
/// Coexists cleanly with `DownloadLiveActivity`.
struct MemeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MemeActivityAttributes.self) { context in
            let read = WidgetSharedStore.shared.loadLiveActivityImageAndReason(for: .lockScreen)
            MemeLockScreenView(state: context.state, image: read.image, reason: read.reason)
            .widgetURL(memeURL(for: context.state))
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let isVideo = state.mediaType == CachedMeme.MediaType.video.rawValue
            let islandRead = WidgetSharedStore.shared.loadLiveActivityImageAndReason(for: .expandedIsland)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    MemeExpandedIslandView(state: state, image: islandRead.image, reason: islandRead.reason)
                }
            } compactLeading: {
                Image(systemName: isVideo ? "play.rectangle.fill" : "photo.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            } compactTrailing: {
                Text("#\(state.memeId.suffix(6))")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
            } minimal: {
                Image(systemName: isVideo ? "play.fill" : "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .widgetURL(memeURL(for: state))
        }
    }

    private func memeURL(for state: MemeActivityAttributes.ContentState) -> URL {
        URL(string: state.url)
            ?? URL(string: "https://memes.marcomiralles.com/v/\(state.memeId)")!
    }
}

/// Lock Screen Live Activity (160pt max height, plain black background).
/// Media sits flush on the left, whole and uncropped; right panel holds title, `tyDB`, and Reroll.
struct MemeLockScreenView: View {
    let state: MemeActivityAttributes.ContentState
    let image: UIImage?
    var reason: String = ""

    private var isVideo: Bool {
        state.mediaType == CachedMeme.MediaType.video.rawValue
    }

    var body: some View {
        LiveActivityLeftMediaCard(
            image: image,
            reason: reason,
            isVideo: isVideo,
            title: state.title,
            height: 160,
            minRightWidth: 112,
            rerollVisualSize: 36,
            titleFontSize: 15,
            cornerRadius: 0
        )
    }
}

/// Expanded Dynamic Island view (112pt height <= 120pt limit, plain black background).
/// Same left-media / right-title + `tyDB` + Reroll arrangement as the Lock Screen banner.
struct MemeExpandedIslandView: View {
    let state: MemeActivityAttributes.ContentState
    let image: UIImage?
    var reason: String = ""

    private var isVideo: Bool {
        state.mediaType == CachedMeme.MediaType.video.rawValue
    }

    var body: some View {
        LiveActivityLeftMediaCard(
            image: image,
            reason: reason,
            isVideo: isVideo,
            title: state.title,
            height: 112,
            minRightWidth: 112,
            rerollVisualSize: 32,
            titleFontSize: 13.5,
            cornerRadius: 12
        )
    }
}

/// Pure geometry helper for the left-media Live Activity layout:
/// - Media fills full `totalHeight` when `totalHeight * aspect <= totalWidth - minRightWidth`.
/// - Wide memes that hit the right-panel reserve scale down to fit `maxMediaWidth` and
///   center vertically with zero cropping.
enum LiveActivityMediaLayout {
    static func mediaSize(
        imageAspect: CGFloat,
        totalWidth: CGFloat,
        totalHeight: CGFloat,
        minRightWidth: CGFloat
    ) -> CGSize {
        let safeAspect = imageAspect > 0 ? imageAspect : 1.0
        let maxMediaWidth = max(60, totalWidth - minRightWidth)
        let fullHeightWidth = totalHeight * safeAspect
        if fullHeightWidth <= maxMediaWidth {
            return CGSize(width: fullHeightWidth, height: totalHeight)
        } else {
            return CGSize(width: maxMediaWidth, height: maxMediaWidth / safeAspect)
        }
    }
}

/// Plain-black left-media card shared by the Lock Screen and Expanded Dynamic Island.
/// Draws at most ONE `UIImage` (no blurred duplicate). Media (or a placeholder when the image is
/// missing) is always on the left; title + `tyDB` + Reroll always on the right.
struct LiveActivityLeftMediaCard: View {
    let image: UIImage?
    var reason: String = ""
    let isVideo: Bool
    let title: String
    let height: CGFloat
    let minRightWidth: CGFloat
    let rerollVisualSize: CGFloat
    let titleFontSize: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            Color.black

            GeometryReader { geo in
                // A missing image keeps the same left-media layout with a square placeholder,
                // so the title never jumps to the left edge.
                let media = LiveActivityMediaLayout.mediaSize(
                    imageAspect: image?.aspect ?? 1,
                    totalWidth: geo.size.width,
                    totalHeight: geo.size.height,
                    minRightWidth: minRightWidth
                )

                HStack(spacing: 0) {
                    // Left: media flush to left edge, uncropped, vertically centered if wide.
                    ZStack {
                        Color.black
                        // Diagnostic: drawn under the media, so it only shows when there is no image
                        // or iOS drops the image while drawing. Says why, and which build drew it.
                        Text(reason)
                            .font(.system(size: 9, weight: .medium).monospaced())
                            .foregroundStyle(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .minimumScaleFactor(0.6)
                            .padding(4)
                            .frame(width: media.width, height: media.height, alignment: .bottom)
                        Group {
                            if let image {
                                Image(uiImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                            } else {
                                LiveActivityMediaPlaceholder(isVideo: isVideo)
                            }
                        }
                        .frame(width: media.width, height: media.height)
                        .overlay(alignment: .bottomLeading) {
                            if isVideo && image != nil {
                                PlayBadge()
                                    .padding(8)
                            }
                        }
                        .contentTransition(.identity)
                        .transaction { $0.animation = nil }
                    }
                    .frame(width: media.width, height: geo.size.height)

                    // Right: title (as many lines as fit), small tyDB label, bottom-right Reroll.
                    rightPanel
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var rightPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: titleFontSize, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(nil)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 4)

            HStack(alignment: .bottom, spacing: 6) {
                Text("tyDB")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.bottom, 6)

                Spacer(minLength: 4)

                LiveActivityRerollButton(visualSize: rerollVisualSize)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Stand-in for the meme when its thumbnail could not be read: a dim tile with the media glyph.
struct LiveActivityMediaPlaceholder: View {
    let isVideo: Bool

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            Image(systemName: isVideo ? "play.rectangle" : "photo")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.white.opacity(0.35))
        }
    }
}

struct LiveActivityRerollButton: View {
    let visualSize: CGFloat

    var body: some View {
        Button(intent: RerollMemeActivityIntent()) {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.18))
                    .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                    .frame(width: visualSize, height: visualSize)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: visualSize * 0.44, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reroll meme")
    }
}
