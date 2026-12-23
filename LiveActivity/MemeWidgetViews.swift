import AppIntents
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
            .widgetURL(entry.meme.flatMap { URL(string: $0.url) } ?? URL(string: "https://memes.marcomiralles.com/")!)
    }

    @ViewBuilder private var layout: some View {
        if let meme {
            let p = entry.isPlaceholder
            Group {
                switch family {
                case .systemMedium: MediumMemeView(meme: meme, image: entry.image, isPlaceholder: p)
                case .systemLarge:  LargeMemeView(meme: meme, image: entry.image, isPlaceholder: p)
                default:            SmallMemeView(meme: meme, image: entry.image, isPlaceholder: p)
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

// MARK: - Small: the meme alone

struct SmallMemeView: View {
    let meme: CachedMeme
    let image: UIImage?
    let isPlaceholder: Bool

    var body: some View {
        ZStack {
            if image == nil && !isPlaceholder {
                MemeTitleFallbackCard(meme: meme, compact: true)
            } else {
                MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 4, radius: 12)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if meme.mediaType == .video && !isPlaceholder && image != nil {
                PlayBadge().padding(8)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isPlaceholder {
                WidgetRerollButton(visualSize: 34)
                    .padding(4)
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

// MARK: - Medium: adaptive layout per meme shape (side-by-side for tall/square, bottom strip for wide)

enum MediumLayoutMode: Equatable, Sendable {
    /// Meme flush on the left, title (up to 2 lines) + Reroll cleanly separated on the right.
    case sideBySide
    /// Meme in the upper region, slim title + Reroll footer strip below the meme.
    case bottomStrip

    /// Picks the layout that keeps the meme largest for the Medium widget (~2.14:1).
    /// Tall, portrait, square, and 4:3 memes (`aspect < 1.4`) stay ~2x larger side-by-side;
    /// wide/landscape memes (`aspect >= 1.4`, e.g. 16:9) span cleanly above a slim bottom strip.
    static func choose(memeAspect: Double) -> MediumLayoutMode {
        let safeAspect = memeAspect > 0 ? memeAspect : 1.0
        return safeAspect >= 1.4 ? .bottomStrip : .sideBySide
    }
}

struct MediumMemeView: View {
    let meme: CachedMeme
    let image: UIImage?
    let isPlaceholder: Bool
    @Environment(\.colorScheme) private var scheme

    private var effectiveAspect: Double {
        if let image { return Double(image.aspect) }
        return meme.aspectRatio > 0 ? meme.aspectRatio : 1.0
    }

    var body: some View {
        let ink = Ink(scheme)
        if image == nil && !isPlaceholder {
            ZStack {
                MemeTitleFallbackCard(meme: meme, compact: false)
            }
            .overlay(alignment: .bottomTrailing) {
                WidgetRerollButton(visualSize: 34, style: .footer)
                    .padding(6)
            }
        } else {
            switch MediumLayoutMode.choose(memeAspect: effectiveAspect) {
            case .sideBySide:
                sideBySideLayout(ink: ink)
            case .bottomStrip:
                bottomStripLayout(ink: ink)
            }
        }
    }

    private func sideBySideLayout(ink: Ink) -> some View {
        GeometryReader { geo in
            let minRightWidth: CGFloat = 122
            let idealMediaWidth = geo.size.height * CGFloat(effectiveAspect)
            let mediaWidth = min(max(88, idealMediaWidth), max(88, geo.size.width - minRightWidth))

            HStack(spacing: 0) {
                MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 4, radius: 10)
                    .frame(width: mediaWidth, height: geo.size.height)
                    .overlay(alignment: .bottomLeading) {
                        if meme.mediaType == .video && !isPlaceholder && image != nil {
                            PlayBadge().padding(8)
                        }
                    }

                VStack(alignment: .leading, spacing: 6) {
                    Text(meme.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ink.primary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: 4)

                    HStack(alignment: .bottom, spacing: 4) {
                        Wordmark()
                            .padding(.bottom, 6)
                        Spacer(minLength: 4)
                        if !isPlaceholder {
                            WidgetRerollButton(visualSize: 34, style: .footer)
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
    }

    private func bottomStripLayout(ink: Ink) -> some View {
        VStack(spacing: 0) {
            MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 4, radius: 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomLeading) {
                    if meme.mediaType == .video && !isPlaceholder && image != nil {
                        PlayBadge().padding(8)
                    }
                }

            HStack(alignment: .center, spacing: 8) {
                Text(meme.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ink.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !isPlaceholder {
                    WidgetRerollButton(visualSize: 32, style: .footer)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 2)
            .frame(minHeight: 46)
        }
    }
}

// MARK: - Large: meme above slim title + Reroll footer (never on top of the meme)

struct LargeMemeView: View {
    let meme: CachedMeme
    let image: UIImage?
    let isPlaceholder: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = Ink(scheme)
        if image == nil && !isPlaceholder {
            ZStack {
                MemeTitleFallbackCard(meme: meme, compact: false)
            }
            .overlay(alignment: .bottomTrailing) {
                WidgetRerollButton(visualSize: 36, style: .footer)
                    .padding(8)
            }
        } else {
            VStack(spacing: 0) {
                MediaSlot(meme: meme, image: image, isPlaceholder: isPlaceholder, inset: 6, radius: 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomLeading) {
                        if meme.mediaType == .video && !isPlaceholder && image != nil {
                            PlayBadge().padding(12)
                        }
                    }

                HStack(alignment: .center, spacing: 8) {
                    Text(meme.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ink.primary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !isPlaceholder {
                        WidgetRerollButton(visualSize: 36, style: .footer)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .frame(minHeight: 50)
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

struct WidgetRerollButton: View {
    enum Style {
        /// Translucent dark glass circle for floating over a meme (Small widget).
        case overlay
        /// Clean surface circle that adapts to Light, Dark, and Tinted widget footers.
        case footer
    }

    /// Visible circle diameter (32–38pt) inside a >= 44×44pt hit target.
    let visualSize: CGFloat
    var style: Style = .overlay
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = Ink(scheme)
        Button(intent: RerollWidgetMemeIntent()) {
            ZStack {
                switch style {
                case .overlay:
                    Circle()
                        .fill(.black.opacity(0.6))
                        .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                        .frame(width: visualSize, height: visualSize)
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: visualSize * 0.44, weight: .semibold))
                        .foregroundStyle(.white)
                case .footer:
                    Circle()
                        .fill(ink.primary.opacity(0.10))
                        .overlay(Circle().strokeBorder(ink.primary.opacity(0.18), lineWidth: 0.75))
                        .frame(width: visualSize, height: visualSize)
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: visualSize * 0.44, weight: .semibold))
                        .foregroundStyle(ink.primary)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .widgetAccentable()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reroll meme")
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

struct MetaLine: View {
    let meme: CachedMeme
    let showsType: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            if showsType {
                if meme.mediaType == .video {
                    Image(systemName: "play.fill").font(.system(size: 7, weight: .black))
                }
                Text(meme.mediaType == .video ? "Video ·" : "Image ·")
            }
            Text("#\(meme.id.suffix(6))").monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Ink(scheme).secondary)
        .lineLimit(1)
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
    MemeWidgetEntry(date: .now, meme: .sample, image: nil, isPlaceholder: false)
    MemeWidgetEntry(date: .now, meme: nil, image: nil, isPlaceholder: false)
}
