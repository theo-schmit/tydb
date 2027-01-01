import Foundation

// SHARED CONTRACT (owned by the head).

/// Where feed pages come from. The engine only talks to this.
public protocol FeedSource: Sendable {
    func page(_ request: FeedPageRequest) async throws -> FeedPage
    func topics() async throws -> [Topic]
    /// One item by id (a `/v/<id>` link); nil when it no longer exists.
    func item(id: String) async throws -> FeedItem?
    /// Recent shared widget backlog in reverse chronological order (`/api/widget/history`).
    func widgetHistory(limit: Int) async throws -> [FeedItem]
    /// Flag for review, with the saved sharer name when there is one.
    func flag(_ item: FeedItem, name: String?) async throws
    /// Remove this user's own flag, passing the name used when flagging.
    func unflag(_ item: FeedItem, name: String?) async throws
    /// Like, or take it back; the new count.
    func like(_ id: String, _ liked: Bool) async throws -> Int
    /// The review queue's topics.
    func reviewTopics() async throws -> [Topic]
    /// Keep or delete a flagged meme, or undo that; undoing a keep hands back the receipt it gave.
    func review(_ id: String, _ action: ReviewAction, undoing: ReviewReceipt?) async throws -> ReviewReceipt
}

public extension FeedSource {
    func widgetHistory(limit: Int) async throws -> [FeedItem] { [] }
    func unflag(_ item: FeedItem, name: String?) async throws {}
    func like(_ id: String, _ liked: Bool) async throws -> Int { throw URLError(.unsupportedURL) }
    func reviewTopics() async throws -> [Topic] { [] }
    func review(_ id: String, _ action: ReviewAction, undoing: ReviewReceipt?) async throws -> ReviewReceipt { throw URLError(.unsupportedURL) }
}

/// The review queue of another source: the same feed, asked for from the other library.
struct ReviewSource: FeedSource {
    let base: any FeedSource
    /// The server does not have review mode: it sent something else than the queue.
    struct Unavailable: Error {}

    func page(_ request: FeedPageRequest) async throws -> FeedPage {
        var r = request
        r.library = .review
        let page = try await base.page(r)
        // An older server ignores the field and sends the main feed, which must never get delete buttons.
        guard page.library == .review else { throw Unavailable() }
        if let n = page.libraryCount { await ReviewStore.shared.counted(n) }
        return page
    }
    func topics() async throws -> [Topic] { try await base.reviewTopics() }
    func item(id: String) async throws -> FeedItem? { try await base.item(id: id) }
    func flag(_ item: FeedItem, name: String?) async throws { try await base.flag(item, name: name) }
    func unflag(_ item: FeedItem, name: String?) async throws { try await base.unflag(item, name: name) }
    func review(_ id: String, _ action: ReviewAction, undoing: ReviewReceipt?) async throws -> ReviewReceipt {
        try await base.review(id, action, undoing: undoing)
    }
}

/// The live site. If its feed API is ever missing (404), the main feed falls back to `/api/search?q=` (the Discord
/// bot's); links, flags and review fail visibly. `/api/review` and `library: review` are on the website branch
/// `estudio/native-review-api`: until that is deployed, review mode says it is not available.
/// `/api/like`, `likes` and the Top topic are on `estudio/likes`: until then there is no heart and no Top.
public struct LiveFeedSource: FeedSource {
    public var base: URL = TyDBSite.origin
    public var session: URLSession = TyDBSite.session
    public init() {}

    public func page(_ request: FeedPageRequest) async throws -> FeedPage {
        var r = URLRequest(url: URL(string: "/api/feed", relativeTo: base)!.absoluteURL, timeoutInterval: 12)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("tyDB-iOS/2", forHTTPHeaderField: "User-Agent")
        r.httpBody = try JSONEncoder().encode(request)
        let (data, resp) = try await session.data(for: r)
        if (resp as? HTTPURLResponse)?.statusCode == 404, request.library != .review {
            // No anchor: walk the stand-in topics, a different one per page and per launch.
            let words = Self.fallbackTopics
            let start = request.seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
            let q = request.anchor?.label ?? words[(start + request.seen.count / 12) % words.count].label
            var page = try await searchFallback(q, seen: Set(request.seen))
            if request.anchor == nil { page.items = Array(page.items.shuffled().prefix(12)); page.end = false }
            return page
        }
        try Self.check(resp)
        return try Self.decoder.decode(FeedPage.self, from: data)
    }

    public func topics() async throws -> [Topic] {
        let (data, resp) = try await session.data(from: URL(string: "/api/topics", relativeTo: base)!.absoluteURL)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return Self.fallbackTopics }
        try Self.check(resp)
        return try Self.decoder.decode([Topic].self, from: data)
    }

    public func like(_ id: String, _ liked: Bool) async throws -> Int {
        struct Body: Encodable { var id: String, liked: Bool }
        struct Answer: Decodable { var likes: Int }
        var r = URLRequest(url: URL(string: "/api/like", relativeTo: base)!.absoluteURL, timeoutInterval: 12)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(Body(id: id, liked: liked))
        let (data, resp) = try await session.data(for: r)
        try Self.check(resp)
        return try Self.decoder.decode(Answer.self, from: data).likes
    }

    public func reviewTopics() async throws -> [Topic] {
        let (data, resp) = try await session.data(from: URL(string: "/api/topics?library=review", relativeTo: base)!.absoluteURL)
        try Self.check(resp)
        return try Self.decoder.decode([Topic].self, from: data)
    }

    public func review(_ id: String, _ action: ReviewAction, undoing: ReviewReceipt?) async throws -> ReviewReceipt {
        struct Body: Encodable { var id: String, action: ReviewAction, previousFlags: Int?, previousFlaggedBy: [String]? }
        var r = URLRequest(url: URL(string: "/api/review", relativeTo: base)!.absoluteURL, timeoutInterval: 12)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(Body(id: id, action: action, previousFlags: undoing?.previousFlags, previousFlaggedBy: undoing?.previousFlaggedBy))
        let (data, resp) = try await session.data(for: r)
        try Self.check(resp)
        return try Self.decoder.decode(ReviewReceipt.self, from: data)
    }

    public func item(id: String) async throws -> FeedItem? {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
        let (data, resp) = try await session.data(from: URL(string: "/api/feed/\(id)", relativeTo: base)!.absoluteURL)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return nil }
        try Self.check(resp)
        return try Self.decoder.decode(FeedItem.self, from: data)
    }

    public func widgetHistory(limit: Int = MemeWidgetStore.maxHistoryCount) async throws -> [FeedItem] {
        struct Answer: Decodable { var items: [FeedItem]; var version: Int }
        var c = URLComponents(url: URL(string: "/api/widget/history", relativeTo: base)!.absoluteURL, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "limit", value: "\(max(1, min(50, limit)))")]
        var r = URLRequest(url: c.url!, timeoutInterval: 12)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("tyDB-iOS/2", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: r)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return [] }
        try Self.check(resp)
        return try Self.decoder.decode(Answer.self, from: data).items
    }

    public func flag(_ item: FeedItem, name: String?) async throws {
        var r = URLRequest(url: URL(string: "/api/flag", relativeTo: base)!.absoluteURL, timeoutInterval: 12)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(["id": item.id, "name": name].compactMapValues { $0 })
        let (_, resp) = try await session.data(for: r)
        try Self.check(resp)
    }

    public func unflag(_ item: FeedItem, name: String?) async throws {
        var r = URLRequest(url: URL(string: "/api/flag", relativeTo: base)!.absoluteURL, timeoutInterval: 12)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        struct UnflagBody: Encodable {
            let id: String
            let flagged: Bool
            let name: String?
        }
        r.httpBody = try JSONEncoder().encode(UnflagBody(id: item.id, flagged: false, name: name))
        let (_, resp) = try await session.data(for: r)
        try Self.check(resp)
    }

    static let fallbackTopics = ["Cats", "Family Guy", "Spongebob", "Minecraft", "Anime", "Dogs", "Gaming", "Music"]
        .map { Topic(id: $0.lowercased(), label: $0) }

    /// `/api/search` returns `{ results: [site FeedItem] }` without media URLs; build them like lib/media-url.ts.
    private func searchFallback(_ q: String, seen: Set<String>) async throws -> FeedPage {
        var c = URLComponents(url: URL(string: "/api/search", relativeTo: base)!.absoluteURL, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "limit", value: "50")]
        let (data, resp) = try await session.data(from: c.url!)
        try Self.check(resp)
        struct Raw: Decodable { var id: String; var mediaType: FeedItem.MediaType; var fileName: String; var title: String?; var description: String?; var transcript: String?; var songTitle: String?; var songArtist: String? }
        struct Results: Decodable { var results: [Raw] }
        let items = try Self.decoder.decode(Results.self, from: data).results.filter { !seen.contains($0.id) }.map {
            FeedItem(id: $0.id, mediaType: $0.mediaType, fileName: $0.fileName, title: $0.title, description: $0.description,
                     transcript: $0.transcript, songTitle: $0.songTitle, songArtist: $0.songArtist,
                     url: MediaCDN.media(id: $0.id, fileName: $0.fileName), thumbnail: MediaCDN.thumbnail(id: $0.id))
        }
        return FeedPage(items: items, anchorSpent: true, end: items.isEmpty)
    }

    static let decoder = JSONDecoder()
    static func check(_ resp: URLResponse) throws {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw URLError(.badServerResponse) }
    }
}

/// lib/media-url.ts with NEXT_PUBLIC_MEDIA_URL = https://media.marcomiralles.com.
public enum MediaCDN {
    public static let base = URL(string: "https://media.marcomiralles.com")!
    public static func media(id: String, fileName: String) -> URL {
        base.appendingPathComponent(id).appendingPathComponent(fileName)
    }
    public static func thumbnail(id: String) -> URL { base.appendingPathComponent("\(id)/thumbnails/0.jpg") }
}
