import SwiftUI
import UIKit

// OWNED BY THE UI WORKER. What both chrome styles share: caption text rules ported from the site, the session's
// flag decisions, copy-link, and the faithful media geometry the engine can adopt.

/// The caption fields as the site derives them (components/feed/feed-meta.tsx, lib/transcript.ts).
enum Caption {
    /// lib/transcript.ts `spokenTranscript`: Gemini's "No transcript available."-style notes count as none.
    static func spoken(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard text.count <= 120 else { return text }
        return text.wholeMatch(of: placeholder) == nil ? text : nil
    }
    nonisolated(unsafe) private static let placeholder =
        /(?i)^\W*(?:none|n\/a|not\s+applicable|no(?:\s+\w+){0,2}\s+(?:transcript|audio|dialogue|speech|spoken|caption|text|words|voice)s?\b.*|transcript\s+(?:is\s+)?(?:not\s+available|unavailable)\b.*)\W*$/

    /// English transcript, and the original only when there is an English one to toggle from (as the site does).
    static func transcripts(_ item: FeedItem) -> (english: String, original: String?)? {
        guard let english = spoken(item.transcript) else { return nil }
        return (english, spoken(item.transcriptOriginal))
    }

    /// The site's song field: only when both title and artist are known, "<title> by <artist>".
    static func song(_ item: FeedItem) -> String? {
        guard let t = item.songTitle, let a = item.songArtist, !t.isEmpty, !a.isEmpty else { return nil }
        return "\(t) by \(a)"
    }

    /// The site's title fallback.
    static func title(_ item: FeedItem) -> String { item.title ?? "Processing..." }

    /// "es" → "Spanish"; full names ("Spanish", "English") pass through.
    static func languageName(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        if code.count <= 3, let name = Locale(identifier: "en").localizedString(forLanguageCode: code) { return name }
        return code.prefix(1).uppercased() + code.dropFirst()
    }

    /// Inline markdown (the analysis bolds the nouns the joke turns on). `bold` restyles strong runs, for fonts
    /// SwiftUI cannot embolden by itself (Inter is registered as separate faces).
    static func markdown(_ text: String, bold: Font? = nil) -> AttributedString {
        var s = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        if let bold {
            for run in s.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                s[run.range].font = bold
            }
        }
        return s
    }
}

/// Flag-for-review decisions for this session, so scrolling away and back keeps the filled flag (the site's
/// `sessionDecisions`). The engine's `flag` action does the network write.
@MainActor @Observable
final class FlagStore {
    static let shared = FlagStore()
    private(set) var flagged: Set<String> = []
    func flag(_ item: FeedItem, _ actions: FeedActions) {
        guard !flagged.contains(item.id) else { return }
        flagged.insert(item.id)
        actions.flag(item)
    }
}

enum ChromeClipboard {
    /// The site copies the item's own page, `/v/:id`.
    @MainActor static func copyLink(_ item: FeedItem) { UIPasteboard.general.url = item.pageURL }
}

/// Media aspect ratios (width / height) by item id. `FeedItem` carries no dimensions, so whoever draws the media
/// reports them once known (poster size or the player's presentation size); the faithful caption then sits right under
/// the picture, as on the site. Unknown = the full box.
@MainActor @Observable
public final class MediaAspects {
    public static let shared = MediaAspects()
    private var byID: [String: CGFloat] = [:]
    public subscript(id: String) -> CGFloat? {
        get { byID[id] }
        set { if byID[id] != newValue { byID[id] = newValue } }
    }
    /// Convenience for a natural size; ignores empty ones.
    public func report(_ size: CGSize, for id: String) {
        if size.width > 0, size.height > 0 { self[id] = size.width / size.height }
    }
}

/// The site's phone layout: the media hugging its own shape in a capped box under the header, the metadata below it.
/// The engine places media with `mediaRect` (faithful style, not immersive) so the caption lands right under it.
public enum FaithfulLayout {
    public static let gutter: CGFloat = 10, headerRow: CGFloat = 30, topGap: CGFloat = 5, cornerRadius: CGFloat = 17.385
    /// feed-client.tsx: the media starts 42pt under the header's top gap, 30pt lower with the topic line showing.
    static let mediaTop: CGFloat = 47, anchorLine: CGFloat = 30
    /// feed-client.tsx META_MIN: kept for the text whatever the media's shape.
    static let metaMin: CGFloat = 210
    /// The engine's player controls row above the safe area. The site has no such row; the media gives up the room.
    public static func controlsHeight(safeBottom: CGFloat) -> CGFloat { max(safeBottom, 8) + 36 }

    public static func mediaRect(in size: CGSize, safeTop: CGFloat, safeBottom: CGFloat, anchored: Bool, aspect: CGFloat? = nil) -> CGRect {
        let top = safeTop + mediaTop + (anchored ? anchorLine : 0)
        // --media-cap: 55.3svh + 71px - 5px.
        let cap = max(120, min(size.height * 0.553 + 66, size.height - top - controlsHeight(safeBottom: safeBottom) - metaMin))
        let full = size.width - 2 * gutter
        guard let aspect, aspect > 0 else { return CGRect(x: gutter, y: top, width: full, height: cap) }
        let width = min(full, cap * aspect)
        return CGRect(x: (size.width - width) / 2, y: top, width: width, height: width / aspect)
    }
}

/// The key window's safe area, for overlays the engine may lay out edge to edge.
@MainActor enum WindowInsets {
    static var current: UIEdgeInsets {
        (UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            .flatMap { $0.keyWindow ?? $0.windows.first }?.safeAreaInsets) ?? .zero
    }
}

extension View {
    /// Liquid Glass on iOS 26, a material on 18–25.
    @ViewBuilder func glass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.14), lineWidth: 0.5))
        }
    }
}

/// What the feed can be doing instead of showing items. The engine draws it with `ChromeFactory.status`.
public enum FeedStatus: Equatable {
    case loading
    case empty
    case error(String)
}
