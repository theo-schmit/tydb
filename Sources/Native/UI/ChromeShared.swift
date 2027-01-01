import SwiftUI
import UIKit

// OWNED BY THE UI WORKER. What both chrome styles share: caption text rules ported from the site, the session's
// flag decisions, copy-link, and the faithful media geometry.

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

    /// The site's `toLocaleDateString()`.
    static func date(_ iso: String?) -> String? {
        guard let iso, let d = try? Date(iso, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: iso.contains("."))) else { return nil }
        return d.formatted(date: .numeric, time: .omitted)
    }

    /// "es" → "Spanish"; full names ("Spanish", "English") pass through.
    static func languageName(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        if code.count <= 3, let name = Locale(identifier: "en").localizedString(forLanguageCode: code) { return name }
        return code.prefix(1).uppercased() + code.dropFirst()
    }

    /// Captions already parsed: a caption is redrawn each time its page changes state. One bold font is in use.
    nonisolated(unsafe) private static let parsed = { let c = NSCache<NSString, Parsed>(); c.countLimit = 200; return c }()
    private final class Parsed: Sendable { let text: AttributedString; init(_ t: AttributedString) { text = t } }

    /// Inline markdown (the analysis bolds the nouns the joke turns on). `bold` restyles strong runs, for fonts
    /// SwiftUI cannot embolden by itself (Inter is registered as separate faces).
    static func markdown(_ text: String, bold: Font? = nil) -> AttributedString {
        if bold != nil, let done = parsed.object(forKey: text as NSString) { return done.text }
        var s = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        s.link = nil     // the site renders links as plain words; a blue one here would steal the caption's tap
        if let bold {
            for run in s.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                s[run.range].font = bold
            }
            parsed.setObject(Parsed(s), forKey: text as NSString)
        }
        return s
    }
}

/// Why a meme is in the review queue (review-actions.tsx): people's names, else what the content check said, else that
/// somebody reported it.
enum FlagReason {
    static func names(_ item: FeedItem) -> String? {
        guard let n = item.flaggedBy?.filter({ !$0.isEmpty }), !n.isEmpty else { return nil }
        let list = switch n.count {
        case 1: n[0]
        case 2: "\(n[0]) and \(n[1])"
        default: n.dropLast().joined(separator: ", ") + ", and " + n[n.count - 1]
        }
        return "flagged by \(list)"
    }
    /// The people's line, and the check's (drawn with the robot).
    static func lines(_ item: FeedItem) -> (people: String?, check: String?) {
        let check = item.auditReason.flatMap { $0.isEmpty ? nil : $0 }
        return (names(item) ?? (check == nil ? "flagged by user" : nil), check)
    }
}

/// Holding the wordmark, "random", "topic" or the title for two seconds opens review mode (splash.tsx REVIEW_HOLD_MS).
enum ReviewHold {
    static let seconds = 2.0, slop: CGFloat = 12
}

/// Flag-for-review decisions persisted locally in `UserDefaults` so scrolling away,
/// switching lanes, or relaunching the app remembers which memes this user flagged
/// (along with the sharer name used) and lets them unflag their own flag cleanly.
@MainActor @Observable
public final class FlagStore {
    public static let shared = FlagStore()
    static let defaultsKey = "tydbFlaggedIDs"

    private let defaults: UserDefaults
    private var entries: [String: String]
    /// Items explicitly unflagged during this session (overrides stale `item.flaggedBy` on in-memory models).
    private var clearedByUser: Set<String> = []
    /// Per-item tail task so rapid flag/unflag requests execute strictly in order.
    @ObservationIgnored private var pendingByItem: [String: Task<Void, Never>] = [:]

    public var flagged: Set<String> { Set(entries.keys) }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.entries = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
    }

    public func isFlagged(_ id: String) -> Bool { entries[id] != nil }

    /// True if flagged locally in `UserDefaults`, or if the server already lists `currentName`
    /// in `item.flaggedBy` (e.g. flagged on an older build before local persistence existed)
    /// and the user has not unflagged it in this session.
    public func isFlagged(_ item: FeedItem, currentName: String? = SharerName.current) -> Bool {
        if entries[item.id] != nil { return true }
        if clearedByUser.contains(item.id) { return false }
        guard let clean = currentName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clean.isEmpty,
              let names = item.flaggedBy else { return false }
        return names.contains(clean)
    }

    public func savedName(for id: String) -> String? {
        guard let raw = entries[id], !raw.isEmpty else { return nil }
        return raw
    }

    public func toggle(_ item: FeedItem, _ actions: FeedActions, currentName: String? = SharerName.current) {
        let cleanCurrent = currentName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveCurrent = (cleanCurrent?.isEmpty == false) ? cleanCurrent : nil
        if isFlagged(item, currentName: effectiveCurrent) {
            let name = savedName(for: item.id) ?? effectiveCurrent
            unflag(item.id)
            actions.unflag(item, name)
        } else {
            clearedByUser.remove(item.id)
            entries[item.id] = effectiveCurrent ?? ""
            persist()
            actions.flag(item)
        }
    }

    func flag(_ item: FeedItem, _ actions: FeedActions) {
        guard !isFlagged(item) else { return }
        clearedByUser.remove(item.id)
        entries[item.id] = SharerName.current ?? ""
        persist()
        actions.flag(item)
    }

    public func restoreFlagged(_ id: String, name: String?) {
        clearedByUser.remove(id)
        entries[id] = name ?? ""
        persist()
    }

    public func unflag(_ id: String) {
        clearedByUser.insert(id)
        guard entries.removeValue(forKey: id) != nil else { return }
        persist()
    }

    /// Serializes async flag/unflag work per item so a quick unflag never overtakes an in-flight flag.
    @discardableResult
    public func enqueue(itemId: String, operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = pendingByItem[itemId]
        let task = Task { @MainActor in
            _ = await previous?.value
            await operation()
        }
        pendingByItem[itemId] = task
        return task
    }

    private func persist() {
        defaults.set(entries, forKey: Self.defaultsKey)
    }
}

enum ChromeClipboard {
    /// The site copies the item's own page, `/v/:id`.
    @MainActor static func copyLink(_ item: FeedItem) { UIPasteboard.general.url = item.pageURL }
}

/// The site's phone layout: the media in a capped box under the header, the metadata right below it (feed-client.tsx).
public enum FaithfulLayout {
    public static let gutter: CGFloat = 10, headerRow: CGFloat = 30, topGap: CGFloat = 0, cornerRadius: CGFloat = 17.385
    /// The media starts 42pt under the safe area (0pt top gap + 30pt header row + 12pt gap), 30pt lower with the topic line showing.
    static let mediaTop: CGFloat = 42, anchorLine: CGFloat = 30
    /// Review mode's line above the header row (feed-header.tsx).
    static let reviewLine: CGFloat = 19
    /// META_MIN: kept for the text whatever the media's shape.
    static let metaMin: CGFloat = 210
    /// How far the header's touch targets reach above and below its 30pt row, without moving anything.
    static let headerReach: CGFloat = 8

    public static func mediaRect(in size: CGSize, safeTop: CGFloat, anchored: Bool, review: Bool = false) -> CGRect {
        let top = safeTop + mediaTop + (anchored ? anchorLine : 0) + (review ? reviewLine : 0)
        // --media-cap: 55.3svh + 71px - 5px. The title line's room comes out of the caption, never out of the media.
        let height = max(120, min(size.height * 0.553 + 66, size.height - (safeTop + mediaTop) - metaMin))
        return CGRect(x: gutter, y: top, width: size.width - 2 * gutter, height: height)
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

/// Which points of a chrome's hosting view are really controls. SwiftUI buttons have no UIView of their own (on iOS 26
/// a hit on one returns the hosting view itself), so a host that passes empty areas through to the page cannot tell a
/// button from nothing. Every control in the chromes carries a marker view; the host asks here:
///
///     let v = super.hitTest(point, with: event)
///     if v === self { return nil }
///     return v === hostingView && !ChromeTarget.contains(point, in: self) ? nil : v
@MainActor
public enum ChromeTarget {
    public static func contains(_ point: CGPoint, in view: UIView) -> Bool {
        view.subviews.contains { sub in
            guard !sub.isHidden else { return false }
            let p = view.convert(point, to: sub)
            return (sub is Marker && sub.bounds.contains(p)) || contains(p, in: sub)
        }
    }
    final class Marker: UIView {}
    struct Representable: UIViewRepresentable {
        let on: Bool
        func makeUIView(context: Context) -> Marker { let v = Marker(); v.isUserInteractionEnabled = false; return v }
        func updateUIView(_ v: Marker, context: Context) { v.isHidden = !on }
    }
}

extension View {
    /// Marks this view's bounds as a control for the passthrough host.
    func chromeTarget(_ on: Bool = true) -> some View { background(ChromeTarget.Representable(on: on).accessibilityHidden(true)) }

    /// A touch target larger than what is drawn; the layout does not change.
    func reach(_ e: EdgeInsets) -> some View {
        padding(e).contentShape(Rectangle()).chromeTarget()
            .padding(EdgeInsets(top: -e.top, leading: -e.leading, bottom: -e.bottom, trailing: -e.trailing))
    }
}
