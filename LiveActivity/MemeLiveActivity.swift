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
            MemeLockScreenView(
                state: context.state,
                image: WidgetSharedStore.shared.loadLiveActivityImage()
            )
            .widgetURL(memeURL(for: context.state))
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let isVideo = state.mediaType == CachedMeme.MediaType.video.rawValue
            let thumb = WidgetSharedStore.shared.loadLiveActivityImage()

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("tyDB")
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: RerollMemeActivityIntent()) {
                        ZStack {
                            Circle()
                                .fill(.white.opacity(0.2))
                                .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                                .frame(width: 34, height: 34)
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reroll meme")
                }
                DynamicIslandExpandedRegion(.bottom) {
                    LiveActivityMemeHero(
                        image: thumb,
                        isVideo: isVideo,
                        title: state.title,
                        height: 132,
                        cornerRadius: 14,
                        showsRerollOverlay: false
                    )
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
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

/// Full-width, full-bleed/fitted Lock Screen meme poster pushing iOS's ~160pt max Live Activity height.
/// Minimal translucent corner chrome: small PlayBadge bottom-left for videos, small Reroll button bottom-right.
struct MemeLockScreenView: View {
    let state: MemeActivityAttributes.ContentState
    let image: UIImage?

    private var isVideo: Bool {
        state.mediaType == CachedMeme.MediaType.video.rawValue
    }

    var body: some View {
        LiveActivityMemeHero(
            image: image,
            isVideo: isVideo,
            title: state.title,
            height: 160,
            cornerRadius: 0,
            showsRerollOverlay: true
        )
    }
}

/// Full-width meme hero canvas shared by the Lock Screen banner and Expanded Dynamic Island.
/// Applies `Framing.fills` (`cropLoss <= 0.01` for images) so edge captions are never clipped;
/// non-matching aspects fit whole over an ambient blur backdrop.
struct LiveActivityMemeHero: View {
    let image: UIImage?
    let isVideo: Bool
    let title: String
    let height: CGFloat
    let cornerRadius: CGFloat
    let showsRerollOverlay: Bool

    var body: some View {
        let mediaType: CachedMeme.MediaType = isVideo ? .video : .image

        ZStack {
            if let image {
                GeometryReader { geo in
                    let boxAspect = geo.size.height > 0 ? geo.size.width / geo.size.height : 2.2
                    if Framing.fills(image.aspect, in: boxAspect, mediaType) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .contentTransition(.identity)
                            .transaction { $0.animation = nil }
                    } else {
                        ZStack {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .blur(radius: 22, opaque: true)
                                .overlay(Color.black.opacity(0.42))
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()

                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(width: geo.size.width, height: geo.size.height)
                        }
                        .contentTransition(.identity)
                        .transaction { $0.animation = nil }
                    }
                }
            } else {
                Color.black
                    .overlay(alignment: .leading) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("tyDB")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.55))
                            Text(title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                        }
                        .padding(16)
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .overlay(alignment: .bottomLeading) {
            if isVideo && image != nil {
                PlayBadge()
                    .padding(10)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsRerollOverlay {
                Button(intent: RerollMemeActivityIntent()) {
                    ZStack {
                        Circle()
                            .fill(.black.opacity(0.6))
                            .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                            .frame(width: 36, height: 36)
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reroll meme")
                .padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
