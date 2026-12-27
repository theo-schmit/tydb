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

/// The site's phone layout: the media in a capped box under the header, the metadata in the band below.
/// The engine can place media with `mediaRect` so the faithful caption lands right under it.
public enum FaithfulLayout {
    /// feed-client.tsx MEDIA_CAP (55.3% of the viewport) and META_MIN (210pt kept for the text).
    public static let mediaCap = 0.553, metaMin = 210.0, gutter = 10.0, headerRow = 30.0, topGap = 5.0
    /// The topic line under the header row while a feed follows an anchor (10pt gap + 20pt line).
    public static let anchorLine = 30.0

    /// ponytail: a fixed box, not hugging the item's aspect (FeedItem has no dimensions); media is aspect-fit in it.
    public static func mediaRect(in size: CGSize, safeTop: CGFloat, safeBottom: CGFloat, anchored: Bool) -> CGRect {
        let top = safeTop + topGap + headerRow + (anchored ? anchorLine : 0) + gutter
        let height = max(120, min(size.height * mediaCap, size.height - top - safeBottom - metaMin - gutter))
        return CGRect(x: gutter, y: top, width: size.width - 2 * gutter, height: height)
    }
}

/// The key window's safe area, for overlays the engine may lay out edge to edge.
@MainActor enum WindowInsets {
    static var current: UIEdgeInsets {
        (UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets) ?? .zero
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
