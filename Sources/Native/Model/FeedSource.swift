import Foundation

// SHARED CONTRACT (owned by the head).

/// Where feed pages come from. The engine only talks to this.
public protocol FeedSource: Sendable {
    func page(_ request: FeedPageRequest) async throws -> FeedPage
    func topics() async throws -> [Topic]
}

/// The live site. `/api/feed` (POST FeedPageRequest → FeedPage) and `/api/topics` (GET → [Topic]) are on the
/// website branch `estudio/native-feed-api`, NOT deployed yet; until they are, topic/search anchors fall back to
/// `/api/search?q=` (deployed, used by the Discord bot) and the random feed is unavailable.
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
        if (resp as? HTTPURLResponse)?.statusCode == 404, let anchor = request.anchor, anchor.kind != .video {
            return try await searchFallback(anchor.label, seen: Set(request.seen))
        }
        try Self.check(resp)
        return try Self.decoder.decode(FeedPage.self, from: data)
    }

    public func topics() async throws -> [Topic] {
        let (data, resp) = try await session.data(from: URL(string: "/api/topics", relativeTo: base)!.absoluteURL)
        try Self.check(resp)
        return try Self.decoder.decode([Topic].self, from: data)
    }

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
