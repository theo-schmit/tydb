import Foundation

// SHARED CONTRACT (owned by the head). Engine and UI workers read these types; change them only through the head.

/// One meme in the feed, as `/api/feed` returns it (the site's `FeedItem` plus absolute media + poster URLs).
public struct FeedItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var mediaType: MediaType
    public var fileName: String
    public var title: String?
    public var description: String?
    public var transcript: String?
    public var transcriptOriginal: String?
    public var transcriptLanguage: String?
    public var songTitle: String?
    public var songArtist: String?
    /// ISO 8601, as the site's JSON has it.
    public var dateUploaded: String?
    /// How many readers like it; nil from a server that does not count, and then there is no heart.
    public var likes: Int?
    /// Smart Captions: nil = unscanned, true = burned-in captions present, false = no burned-in captions.
    public var hasCaptions: Bool?
    /// True when timestamped subtitle cues exist on the server (`/api/subtitles/[id]`).
    public var hasSubtitles: Bool?
    /// Why the content check flagged it, and who reported it by name: shown in review mode.
    public var auditReason: String?
    public var flaggedBy: [String]?
    /// Absolute media URL (CDN) and poster/thumbnail URL. Fixtures use file:// URLs.
    public var url: URL
    public var thumbnail: URL?

    public enum MediaType: String, Codable, Sendable { case image, video }
    public var isVideo: Bool { mediaType == .video }
    /// Strictly requires a video explicitly classified as having no burned-in captions (`hasCaptions == false`).
    public var isEligibleForSmartCaptions: Bool { isVideo && hasCaptions == false }
    /// The start screen, which the pager treats as the page above the first meme.
    public static let start = FeedItem(id: "start", mediaType: .image, fileName: "", url: URL(string: "about:blank")!)
    public var isStart: Bool { id == Self.start.id }
    /// The site's page for this meme (share links, universal links).
    public var pageURL: URL { TyDBSite.url("/v/\(id)") }

    public init(id: String, mediaType: MediaType, fileName: String, title: String? = nil, description: String? = nil,
                transcript: String? = nil, transcriptOriginal: String? = nil, transcriptLanguage: String? = nil,
                songTitle: String? = nil, songArtist: String? = nil, dateUploaded: String? = nil, likes: Int? = nil,
                hasCaptions: Bool? = nil, hasSubtitles: Bool? = nil,
                auditReason: String? = nil, flaggedBy: [String]? = nil, url: URL, thumbnail: URL? = nil) {
        self.id = id; self.mediaType = mediaType; self.fileName = fileName; self.title = title
        self.description = description; self.transcript = transcript; self.transcriptOriginal = transcriptOriginal
        self.transcriptLanguage = transcriptLanguage; self.songTitle = songTitle; self.songArtist = songArtist; self.dateUploaded = dateUploaded
        self.likes = likes; self.hasCaptions = hasCaptions; self.hasSubtitles = hasSubtitles
        self.auditReason = auditReason; self.flaggedBy = flaggedBy; self.url = url; self.thumbnail = thumbnail
    }
}

/// What a feed is anchored to, mirroring the site's `FeedAnchor` (lib/feed-anchor.ts).
/// Vertical swipes walk the current anchor's feed; a horizontal swipe opens the side lane
/// (`.video(id)` = related to the current item, or the next topic).
public struct FeedAnchor: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case video, topic, search }
    public var kind: Kind
    public var key: String
    public var label: String
    public init(kind: Kind, key: String, label: String) { self.kind = kind; self.key = key; self.label = label }
    public static func related(to item: FeedItem) -> FeedAnchor { .init(kind: .video, key: item.id, label: item.title ?? item.id) }
    /// The shared widget history backlog lane, opened from Home Screen widgets and synced Live Activities.
    public static let widgetHistory = FeedAnchor(kind: .topic, key: "widget", label: "Widget")
}

/// The site's `FeedPage`.
public struct FeedPage: Codable, Sendable {
    public var items: [FeedItem]
    public var anchorSpent: Bool
    public var end: Bool
    public var from: String?
    /// Which library it came from, and how many memes that has. Servers before the review API do not say.
    public var library: FeedLibrary?
    public var libraryCount: Int?
    public init(items: [FeedItem], anchorSpent: Bool = true, end: Bool = false, from: String? = nil) {
        self.items = items; self.anchorSpent = anchorSpent; self.end = end; self.from = from
    }
}

/// The site's `Library`: the memes everyone sees, or the flagged ones waiting for a decision.
public enum FeedLibrary: String, Codable, Sendable { case main, review }

/// A decision in review mode, or taking one back (`/api/review`).
public enum ReviewAction: String, Codable, Sendable { case keep, unkeep, delete, undelete }

/// The server's answer to a decision: how many are left, and for a keep what undoing it needs.
public struct ReviewReceipt: Codable, Sendable, Equatable {
    public var count: Int
    public var previousFlags: Int?
    public var previousFlaggedBy: [String]?
    public init(count: Int, previousFlags: Int? = nil, previousFlaggedBy: [String]? = nil) {
        self.count = count; self.previousFlags = previousFlags; self.previousFlaggedBy = previousFlaggedBy
    }
}

/// A topic pill (`getTopics`): `{ id, label }`.
public struct Topic: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public init(id: String, label: String) { self.id = id; self.label = label }
}

public struct FeedPageRequest: Codable, Sendable {
    public var anchor: FeedAnchor?
    public var seed: String
    public var seen: [String]
    public var anchorSpent: Bool
    public var from: String?
    /// nil = main.
    public var library: FeedLibrary?
    public init(anchor: FeedAnchor?, seed: String, seen: [String], anchorSpent: Bool = false, from: String? = nil) {
        self.anchor = anchor; self.seed = seed; self.seen = seen; self.anchorSpent = anchorSpent; self.from = from
    }
}
