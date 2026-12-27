import ActivityKit
import SwiftUI
import UIKit
import WidgetKit
import os

/// Lock Screen banner and Dynamic Island Live Activity for the shared hourly tyDB meme (read-only).
/// Coexists cleanly with `DownloadLiveActivity`.
struct MemeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MemeActivityAttributes.self) { context in
            let read = liveActivityMedia(for: .lockScreen, state: context.state)
            MemeLockScreenView(state: context.state, image: read.image, reason: read.reason)
                .widgetURL(memeURL(for: context.state))
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let isVideo = state.mediaType == CachedMeme.MediaType.video.rawValue
            let islandRead = liveActivityMedia(for: .expandedIsland, state: state)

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
        TyDBSite.widgetMemeURL(from: state.url, fallbackID: state.memeId)
    }
}

private let mediaLog = Logger(subsystem: "com.theoschmit.estudio.tydb", category: "live-activity")

/// The image to draw and a short line saying where it came from: the sharp App Group file for this exact
/// meme + image version first, then the Keychain (unreachable from the Live Activity sandbox on device,
/// -25291), then the small thumbnail carried in the activity's own state.
func liveActivityMedia(
    for surface: LiveActivitySurface,
    state: MemeActivityAttributes.ContentState
) -> (image: UIImage?, reason: String) {
    let group = WidgetSharedStore.loadGroupImage(for: surface, memeID: state.memeId, version: state.imageVersion)
    if let image = group.image {
        mediaLog.notice("\(surface.rawValue, privacy: .public) src=\(group.reason, privacy: .public)")
        return (image, "src=\(group.reason) \(WidgetSharedStore.buildTag)")
    }
    let kc = WidgetSharedStore.shared.loadLiveActivityImageAndReason(for: surface)
    let result: (image: UIImage?, reason: String)
    if let image = kc.image {
        result = (image, "src=keychain \(kc.reason)")
    } else if let thumb = state.thumb, let image = UIImage(data: thumb) {
        result = (image, "src=state \(thumb.count)B \(Int(image.size.width))x\(Int(image.size.height)) \(group.reason) kc \(kc.reason)")
    } else {
        result = (nil, "src=none thumb=\(state.thumb?.count ?? 0)B \(group.reason) kc \(kc.reason)")
    }
    mediaLog.notice("\(surface.rawValue, privacy: .public) \(result.reason, privacy: .public)")
    return result
}

/// Lock Screen Live Activity (160pt max height, plain black background, read-only).
/// Respects the shared "Show Meme Title" setting: immersive-styled title above image, or clean image-only.
struct MemeLockScreenView: View {
    let state: MemeActivityAttributes.ContentState
    let image: UIImage?
    var reason: String = ""

    private var isVideo: Bool {
        state.mediaType == CachedMeme.MediaType.video.rawValue
    }

    private var showTitle: Bool {
        state.showTitle ?? MemeWidgetStore.shared.showWidgetTitle
    }

    var body: some View {
        LiveActivityMemeCard(
            image: image,
            reason: reason,
            isVideo: isVideo,
            title: state.title,
            showTitle: showTitle,
            height: 160,
            cornerRadius: 0
        )
    }
}

/// Expanded Dynamic Island view (112pt height <= 120pt limit, plain black background, read-only).
/// Respects the shared "Show Meme Title" setting: immersive-styled title above image, or clean image-only.
struct MemeExpandedIslandView: View {
    let state: MemeActivityAttributes.ContentState
    let image: UIImage?
    var reason: String = ""

    private var isVideo: Bool {
        state.mediaType == CachedMeme.MediaType.video.rawValue
    }

    private var showTitle: Bool {
        state.showTitle ?? MemeWidgetStore.shared.showWidgetTitle
    }

    var body: some View {
        LiveActivityMemeCard(
            image: image,
            reason: reason,
            isVideo: isVideo,
            title: state.title,
            showTitle: showTitle,
            height: 112,
            cornerRadius: 12
        )
    }
}

/// Pure geometry helper for the Live Activity media box: fits the image whole and uncropped inside
/// the available `(totalWidth, availableHeight)` region.
enum LiveActivityMediaLayout {
    static func mediaSize(
        imageAspect: CGFloat,
        totalWidth: CGFloat,
        availableHeight: CGFloat
    ) -> CGSize {
        let safeAspect = imageAspect > 0 ? imageAspect : 1.0
        let safeW = max(1, totalWidth)
        let safeH = max(1, availableHeight)
        let widthAtFullHeight = safeH * safeAspect
        if widthAtFullHeight <= safeW {
            return CGSize(width: widthAtFullHeight, height: safeH)
        } else {
            return CGSize(width: safeW, height: safeW / safeAspect)
        }
    }
}

/// Plain-black read-only card shared by the Lock Screen and Expanded Dynamic Island.
/// Draws at most ONE `UIImage` (no blurred duplicate). When `showTitle` is true, renders the
/// immersive-styled title (`14pt semibold`, white, single-line) above the uncropped image;
/// when false, renders the clean image-only layout.
struct LiveActivityMemeCard: View {
    let image: UIImage?
    var reason: String = ""
    let isVideo: Bool
    let title: String
    let showTitle: Bool
    let height: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: showTitle ? 6 : 0) {
            if showTitle {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }

            GeometryReader { geo in
                let media = LiveActivityMediaLayout.mediaSize(
                    imageAspect: image?.aspect ?? 1,
                    totalWidth: geo.size.width,
                    availableHeight: geo.size.height
                )

                ZStack {
                    Color.black
                    // Diagnostic: drawn under the media, so it only shows when there is no image
                    // or iOS drops the image while drawing.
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
                .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
            }
            .padding(.bottom, showTitle ? 6 : 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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
