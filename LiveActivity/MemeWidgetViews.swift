import SwiftUI
import UIKit
import WidgetKit

// MARK: - Entry view

struct MemeWidgetEntryView: View {
    let entry: MemeWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    private var meme: CachedMeme? { entry.isPlaceholder ? .sample : entry.meme }

    var body: some View {
        layout
            .containerBackground(for: .widget) { Ink(scheme).ground }
            .widgetURL(entry.meme.map { TyDBSite.widgetMemeURL(from: $0.url, fallbackID: $0.id) } ?? TyDBSite.origin)
    }

    @ViewBuilder private var layout: some View {
        if let meme {
            let p = entry.isPlaceholder
            Group {
                switch family {
                case .systemMedium:
                    MediumMemeView(meme: meme, image: entry.image, isPlaceholder: p, showTitle: entry.showTitle)
                case .systemLarge:
                    LargeMemeView(meme: meme, image: entry.image, isPlaceholder: p, showTitle: entry.showTitle)
                default:
                    SmallMemeView(meme: meme, image: entry.image, isPlaceholder: p, showTitle: entry.showTitle)
                }
            }
            .redacted(reason: p ? .placeholder : [])
            .accessibilityElement(children: .contain)
            .accessibilityLabel(p ? "Loading" : "\(meme.title), \(meme.mediaType.rawValue)")
        } else {
            EmptyStateView(family: family)
        }
    }
}

// MARK: - Immersive-styled title header (rendered above the image when Show Meme Title is enabled)

/// Matches the immersive view title (`Inter.semibold(14)`, single-line / compact above the media).
struct WidgetTitleHeader: View {
    let title: String
    var lineLimit: Int = 1
    var horizontalPadding: CGFloat = 12
    var topPadding: CGFloat = 10
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Ink(scheme).primary)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalPadding)
            .padding(.top, topPadding)
    }
}

// MARK: - Small widget (read-only: optional immersive title above image, or clean image-only)

struct SmallMemeView: View {
    let meme: CachedMeme
    let image: UIImage?
    let isPlaceholder: Bool
    var showTitle: Bool = true

    var body: some View {
        if image == nil && !isPlaceholder {
            MemeTitleFallbackCard(meme: meme, compact: true)
        } else if showTitle {
            VStack(alignment: .leading, spacing: 4) {
                WidgetTitleHeader(title: meme.title, lineLimit: 1, horizontalPadding: 10, topPadding: 8)
                MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 4, radius: 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomLeading) {
                        if meme.mediaType == .video && !isPlaceholder && image != nil {
                            PlayBadge().padding(8)
                        }
                    }
            }
        } else {
            MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 4, radius: 12)
                .overlay(alignment: .bottomLeading) {
                    if meme.mediaType == .video && !isPlaceholder && image != nil {
                        PlayBadge().padding(8)
                    }
                }
        }
    }
}

struct MemeTitleFallbackCard: View {
    let meme: CachedMeme
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = Ink(scheme)
        VStack(alignment: .leading, spacing: 4) {
            Wordmark()
            Spacer(minLength: 6)
            Text(meme.title)
                .font(.system(size: compact ? 15 : 17, weight: .semibold))
                .foregroundStyle(ink.primary)
                .lineLimit(compact ? 4 : 3)
            Text("Not downloaded")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ink.secondary)
        }
        .padding(compact ? 14 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Medium widget (read-only: optional immersive title above image, or clean image-only)

struct MediumMemeView: View {
    let meme: CachedMeme
    let image: UIImage?
    let isPlaceholder: Bool
    var showTitle: Bool = true

    var body: some View {
        if image == nil && !isPlaceholder {
            MemeTitleFallbackCard(meme: meme, compact: false)
        } else if showTitle {
            VStack(alignment: .leading, spacing: 4) {
                WidgetTitleHeader(title: meme.title, lineLimit: 1, horizontalPadding: 12, topPadding: 9)
                MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 4, radius: 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomLeading) {
                        if meme.mediaType == .video && !isPlaceholder && image != nil {
                            PlayBadge().padding(8)
                        }
                    }
            }
        } else {
            MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 4, radius: 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomLeading) {
                    if meme.mediaType == .video && !isPlaceholder && image != nil {
                        PlayBadge().padding(8)
                    }
                }
        }
    }
}

// MARK: - Large widget (read-only: optional immersive title above image, or clean image-only)

struct LargeMemeView: View {
    let meme: CachedMeme
    let image: UIImage?
    let isPlaceholder: Bool
    var showTitle: Bool = true

    var body: some View {
        if image == nil && !isPlaceholder {
            MemeTitleFallbackCard(meme: meme, compact: false)
        } else if showTitle {
            VStack(alignment: .leading, spacing: 6) {
                WidgetTitleHeader(title: meme.title, lineLimit: 2, horizontalPadding: 14, topPadding: 12)
                MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 6, radius: 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomLeading) {
                        if meme.mediaType == .video && !isPlaceholder && image != nil {
                            PlayBadge().padding(12)
                        }
                    }
            }
        } else {
            MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 6, radius: 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomLeading) {
                    if meme.mediaType == .video && !isPlaceholder && image != nil {
                        PlayBadge().padding(12)
                    }
                }
        }
    }
}

// MARK: - Media framing

enum Framing {
    /// Fraction of the image lost when an image of aspect `image` fills a box of aspect `box`.
    static func cropLoss(_ image: CGFloat, in box: CGFloat) -> CGFloat {
        guard image > 0, box > 0 else { return 1 }
        return 1 - min(image, box) / max(image, box)
    }

    /// Fill only when the crop can't reach a caption. Image memes often place
    /// text right at the edges, so only fill when the shape virtually matches
    /// (<= 1% total, <= 0.5% per edge); otherwise fit whole on the ambient blur.
    static func fills(_ image: CGFloat, in box: CGFloat, _ type: CachedMeme.MediaType) -> Bool {
        cropLoss(image, in: box) <= (type == .image ? 0.01 : 0.15)
    }
}

/// The meme in whatever box it is given: fill when the crop is harmless, otherwise fit on its own blur.
struct MediaSlot: View {
    let meme: CachedMeme
    let image: UIImage?
    let isPlaceholder: Bool
    var inset: CGFloat = 0
    var radius: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = Ink(scheme)
        if isPlaceholder {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(ink.hairline)
                .padding(inset)
        } else if let image {
            GeometryReader { geo in
                let box = geo.size.height > 0 ? geo.size.width / geo.size.height : 1
                if Framing.fills(image.aspect, in: box, meme.mediaType) {
                    MemeImage(image: image, fill: true).fillFrame()
                } else {
                    MemeImage(image: image, fill: false)
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .padding(inset)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .background { AmbientBlur(image: image) }
                }
            }
        } else {
            ZStack {
                ink.hairline
                Image(systemName: meme.mediaType == .video ? "play.rectangle" : "photo")
                    .font(.system(size: 18))
                    .foregroundStyle(ink.secondary)
            }
        }
    }
}

struct MemeImage: View {
    let image: UIImage
    let fill: Bool

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .widgetAccentedRenderingMode(.desaturated) // keeps caption brightness in Tinted mode
            .aspectRatio(contentMode: fill ? .fill : .fit)
            .contentTransition(.identity)
            .transaction { $0.animation = nil }
    }
}

/// The meme blurred behind itself. Hidden outside full color: Tinted mode gets a clean ground.
struct AmbientBlur: View {
    let image: UIImage
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        if mode == .fullColor {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .blur(radius: 24, opaque: true)
                .overlay(Ink(scheme).veil)
                .fillFrame()
        }
    }
}

// MARK: - Chrome

struct PlayBadge: View {
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 7, weight: .black))
            .foregroundStyle(.white)
            .offset(x: 0.5) // optical centre of the triangle
            .frame(width: 18, height: 18)
            .background(Circle().fill(.black.opacity(0.55)))
            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

struct Wordmark: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text("tyDB")
            .font(.system(size: 11, weight: .semibold))
            .tracking(-0.2)
            .foregroundStyle(Ink(scheme).secondary)
            .widgetAccentable()
    }
}

// MARK: - Empty / no connection

struct EmptyStateView: View {
    let family: WidgetFamily
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = Ink(scheme)
        let small = family == .systemSmall
        VStack(alignment: .leading, spacing: 2) {
            Wordmark()
            Spacer(minLength: 8)
            Image(systemName: "wifi.slash")
                .font(.system(size: family == .systemLarge ? 22 : 17, weight: .medium))
                .foregroundStyle(ink.secondary)
                .widgetAccentable()
                .padding(.bottom, 6)
            Text("Nothing cached yet")
                .font(.system(size: small ? 13 : 15, weight: .semibold))
                .foregroundStyle(ink.primary)
            Text(small ? "Open tyDB to load" : "Open tyDB while online to load the library")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ink.secondary)
        }
        .padding(small ? 14 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Tokens & helpers

struct Ink {
    let scheme: ColorScheme
    init(_ scheme: ColorScheme) { self.scheme = scheme }

    var ground: Color    { scheme == .dark ? .black : .white }
    var primary: Color   { scheme == .dark ? .white : .black }
    var secondary: Color { primary.opacity(0.5) }
    var hairline: Color  { primary.opacity(0.08) }
    var veil: Color      { ground.opacity(scheme == .dark ? 0.55 : 0.45) }
}

extension UIImage {
    /// Natural width / height (`size` already accounts for orientation).
    var aspect: CGFloat { size.height > 0 ? size.width / size.height : 1 }
}

extension View {
    /// Fill exactly the proposed size; an oversized `.fill` child can't grow the layout.
    func fillFrame() -> some View { Color.clear.overlay { self }.clipped() }
}

// MARK: - Previews

#Preview("Small", as: .systemSmall) { MemeWidget() } timeline: {
    MemeWidgetEntry(date: .now, meme: nil, image: nil, isPlaceholder: true)
    MemeWidgetEntry(date: .now, meme: .sample, image: nil, isPlaceholder: false, showTitle: true)
    MemeWidgetEntry(date: .now, meme: .sample, image: nil, isPlaceholder: false, showTitle: false)
}
