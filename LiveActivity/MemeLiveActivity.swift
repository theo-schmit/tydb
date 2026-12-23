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
            MemeLockScreenView(state: context.state)
                .widgetURL(memeURL(for: context.state))
                .activityBackgroundTint(Color.black.opacity(0.84))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let isVideo = state.mediaType == CachedMeme.MediaType.video.rawValue
            let thumb = WidgetSharedStore.shared.loadLiveActivityImage()

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    MemeActivityThumbnail(
                        image: thumb,
                        isVideo: isVideo,
                        size: CGSize(width: 54, height: 54),
                        cornerRadius: 10
                    )
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(state.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        HStack(spacing: 4) {
                            Text("tyDB")
                                .fontWeight(.semibold)
                            Text("· #\(state.memeId.suffix(6))")
                                .monospacedDigit()
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: RerollMemeActivityIntent()) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reroll meme")
                    .padding(.trailing, 4)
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

/// Lock Screen banner card matching tyDB's dark aesthetic.
/// Left: adaptive thumbnail loaded from Keychain `"live-activity-image"` with `cropLoss <= 0.01` for images.
/// Right: `tyDB` wordmark, 2-line title, `#id`, and a crisp `Reroll` `Button(intent:)`.
struct MemeLockScreenView: View {
    let state: MemeActivityAttributes.ContentState

    private var isVideo: Bool {
        state.mediaType == CachedMeme.MediaType.video.rawValue
    }

    var body: some View {
        let image = WidgetSharedStore.shared.loadLiveActivityImage()

        HStack(spacing: 12) {
            MemeActivityThumbnail(
                image: image,
                isVideo: isVideo,
                size: CGSize(width: 72, height: 72),
                cornerRadius: 12
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("tyDB")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(.white.opacity(0.6))
                    Text("#\(state.memeId.suffix(6))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                    Spacer(minLength: 4)
                }

                Text(state.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 2)

                HStack {
                    if isVideo {
                        Label("Video", systemImage: "play.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    Button(intent: RerollMemeActivityIntent()) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Reroll")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.16), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reroll meme")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .foregroundStyle(.white)
    }
}

/// Adaptive thumbnail that applies `Framing.fills` (`cropLoss <= 0.01` for images)
/// so edge captions on image memes are never cropped.
struct MemeActivityThumbnail: View {
    let image: UIImage?
    let isVideo: Bool
    let size: CGSize
    let cornerRadius: CGFloat

    var body: some View {
        let mediaType: CachedMeme.MediaType = isVideo ? .video : .image
        let boxAspect = size.height > 0 ? size.width / size.height : 1

        ZStack(alignment: .bottomTrailing) {
            if let image {
                if Framing.fills(image.aspect, in: boxAspect, mediaType) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 14, opaque: true)
                            .overlay(Color.black.opacity(0.45))
                            .frame(width: size.width, height: size.height)
                            .clipped()
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(3)
                            .frame(width: size.width, height: size.height)
                    }
                }
            } else {
                Color.white.opacity(0.1)
                    .overlay {
                        Image(systemName: isVideo ? "play.rectangle" : "photo")
                            .font(.system(size: 18))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .frame(width: size.width, height: size.height)
            }

            if isVideo && image != nil {
                PlayBadge().padding(4)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
        )
    }
}
