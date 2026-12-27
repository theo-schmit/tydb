import Foundation

// SHARED CONTRACT (owned by the head). Deterministic offline feed for tests and screenshots (`-tydbFixtures 1`).
// Media are the bundled Fixtures/ files (Debug builds only): 8 videos (counter pattern, a white flash + 1 kHz beep
// in the first 0.1 s of every second for A/V sync checks, 9:16 / 16:9 / 1:1 / 4:5) and 2 images.

public struct FixtureFeedSource: FeedSource {
    public static let videoNames = (1...8).map { "fixture-v\($0)" }
    public static let imageNames = ["fixture-img-pink", "fixture-img-yellow"]
    public var pageSize = 6
    /// Artificial network delay per page, to exercise loading paths.
    public var delay: Duration = .zero
    public init() {}

    /// Item n of an endless sequence; every 5th item is an image. Ids are stable: "f<lane>-<n>".
    public static func item(_ n: Int, lane: String = "main") -> FeedItem? {
        let isImage = n % 5 == 4
        let name = isImage ? imageNames[(n / 5) % imageNames.count] : videoNames[n % videoNames.count]
        guard let url = Bundle.main.url(forResource: name, withExtension: isImage ? "jpg" : "mp4") else { return nil }
        return FeedItem(id: "f\(lane)-\(n)", mediaType: isImage ? .image : .video, fileName: url.lastPathComponent,
                        title: "Fixture \(lane) #\(n)", description: "Test item \(n) in the **\(lane)** lane (\(name)). See https://example.com/\(n) for more." + String(repeating: " A longer line, so that the open caption has something to scroll through.", count: n % 3 == 0 ? 12 : 0),
                        transcript: n % 2 == 0 ? "Hello there" : nil, transcriptOriginal: n % 2 == 0 ? "Hola" : nil, transcriptLanguage: n % 2 == 0 ? "Spanish" : nil,
                        songTitle: "Song \(n)", songArtist: "Artist", dateUploaded: "2026-03-07T12:08:10.251Z",
                        likes: lane == "topictop" ? max(0, 5 - n) : n % 3,
                        url: url, thumbnail: nil)
    }

    public func page(_ request: FeedPageRequest) async throws -> FeedPage {
        if delay > .zero { try await Task.sleep(for: delay) }
        if request.library == .review, request.anchor == nil { return await queue(seen: Set(request.seen)) }
        let lane = request.anchor.map { "\($0.kind.rawValue)\($0.key)".filter { $0.isLetter || $0.isNumber } } ?? "main"
        let seen = Set(request.seen)
        var items: [FeedItem] = []
        var n = 0
        while items.count < pageSize, n < 10_000 {
            if let item = Self.item(n, lane: lane), !seen.contains(item.id) { items.append(item) }
            n += 1
        }
        var page = FeedPage(items: items, anchorSpent: true, end: false, from: items.last?.id)
        page.library = request.library ?? .main
        return page
    }

    /// The review queue: twelve memes, the four that people reported first, then the content check's.
    private func queue(seen: Set<String>) async -> FeedPage {
        let gone = await FixtureQueue.shared.gone
        let names: [[String]?] = [["Theo"], nil, ["Sammy", "Marco"], ["A", "B", "C"]]
        let all = (0..<12).compactMap { n -> FeedItem? in
            guard var i = Self.item(n, lane: "review") else { return nil }
            i.flaggedBy = n < 4 ? names[n] : nil
            if n == 2 || n >= 4 { i.auditReason = "Test reason \(n)" }
            return i
        }.filter { !gone.contains($0.id) }
        let items = Array(all.filter { !seen.contains($0.id) }.prefix(pageSize))
        var page = FeedPage(items: items, end: items.isEmpty)
        page.library = .review
        page.libraryCount = all.count
        return page
    }

    public func reviewTopics() async throws -> [Topic] { [Topic(id: "latest", label: "Latest"), Topic(id: "cats", label: "Cats")] }

    public func review(_ id: String, _ action: ReviewAction, undoing: ReviewReceipt?) async throws -> ReviewReceipt {
        await FixtureQueue.shared.decide(id, action)
    }

    /// "fmain-12" back to its item.
    public func item(id: String) async throws -> FeedItem? {
        guard let dash = id.lastIndex(of: "-"), let n = Int(id[id.index(after: dash)...]) else { return nil }
        return Self.item(n, lane: String(id[id.index(after: id.startIndex)..<dash]))
    }

    public func widgetHistory(limit: Int) async throws -> [FeedItem] {
        (0..<max(1, limit)).compactMap { Self.item($0, lane: "widget") }
    }

    public func flag(_ item: FeedItem, name: String?) async throws {}

    public func like(_ id: String, _ liked: Bool) async throws -> Int {
        let had = try await item(id: id)?.likes ?? 0
        return had + (liked ? 1 : 0)
    }

    public func topics() async throws -> [Topic] {
        ["Top", "Latest", "Cats", "Family Guy", "Spongebob", "Minecraft", "Anime"].map { Topic(id: $0.lowercased().replacingOccurrences(of: " ", with: "-"), label: $0) }
    }
}

/// What has been kept or deleted from the fixtures' review queue since launch.
actor FixtureQueue {
    static let shared = FixtureQueue()
    private(set) var gone: Set<String> = []
    private(set) var log: [ReviewAction] = []
    func reset() { gone = []; log = [] }
    func decide(_ id: String, _ action: ReviewAction) -> ReviewReceipt {
        log.append(action)
        switch action {
        case .keep, .delete: gone.insert(id)
        case .unkeep, .undelete: gone.remove(id)
        }
        return ReviewReceipt(count: 12 - gone.count, previousFlags: action == .keep ? 1 : nil)
    }
}
