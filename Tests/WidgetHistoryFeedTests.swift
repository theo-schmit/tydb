import UIKit
import XCTest
@testable import tyDB

/// Tests for the Widget History backlog lane: `/api/widget/history`, App Group offline fallback,
/// reverse-chronological swipe-up ordering, and `?from=widget` deep-link routing in `PagerViewController`.
final class WidgetHistoryFeedTests: XCTestCase {
    private var dir: URL!
    private var suite: String!
    private var widgetStore: tyDB.MemeWidgetStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("widget-history-feed-\(UUID().uuidString)")
        suite = "widget-history-feed-\(UUID().uuidString)"
        widgetStore = tyDB.MemeWidgetStore(
            cacheDirectory: dir,
            userDefaults: UserDefaults(suiteName: suite)!
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private func makeFeedItem(_ id: String) -> FeedItem {
        FeedItem(
            id: id,
            mediaType: .image,
            fileName: "\(id).jpg",
            title: "Widget \(id)",
            likes: 3,
            url: URL(string: "https://media.test/\(id)/\(id).jpg")!,
            thumbnail: URL(string: "https://media.test/\(id)/thumbnails/0.jpg")!
        )
    }

    private struct StubSource: FeedSource {
        var history: [FeedItem] = []
        var historyError: (any Error)?
        var itemsByID: [String: FeedItem] = [:]
        var randomItems: [FeedItem] = []

        func page(_ request: FeedPageRequest) async throws -> FeedPage {
            FeedPage(items: randomItems, anchorSpent: true, end: randomItems.isEmpty)
        }
        func topics() async throws -> [Topic] { [] }
        func item(id: String) async throws -> FeedItem? { itemsByID[id] }
        func flag(_ item: FeedItem, name: String?) async throws {}
        func widgetHistory(limit: Int) async throws -> [FeedItem] {
            if let historyError { throw historyError }
            return Array(history.prefix(limit))
        }
    }

    func testLiveFeedSourceFetchesWidgetHistoryAndHandles404() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        MockURLProtocol.store.reset { request, _ in
            XCTAssertEqual(request.url?.path, "/api/widget/history")
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "limit" })?.value, "20")
            let payload: [String: Any] = [
                "version": 12,
                "items": [
                    [
                        "id": "105",
                        "mediaType": "image",
                        "fileName": "105.jpg",
                        "title": "Latest Widget",
                        "likes": 7,
                        "url": "https://media.test/105/105.jpg",
                        "thumbnail": "https://media.test/105/thumbnails/0.jpg",
                    ],
                    [
                        "id": "104",
                        "mediaType": "image",
                        "fileName": "104.jpg",
                        "title": "Previous Widget",
                        "likes": 2,
                        "url": "https://media.test/104/104.jpg",
                        "thumbnail": "https://media.test/104/thumbnails/0.jpg",
                    ],
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        var source = LiveFeedSource()
        source.base = URL(string: "https://memes.test")!
        source.session = session

        let items = try await source.widgetHistory(limit: 20)
        XCTAssertEqual(items.map(\.id), ["105", "104"])
        XCTAssertEqual(items.first?.likes, 7)

        // Older server without `/api/widget/history` returns 404 → empty array without throwing.
        MockURLProtocol.store.reset { request, _ in
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let fallback = try await source.widgetHistory(limit: 20)
        XCTAssertTrue(fallback.isEmpty)
    }

    @MainActor
    func testResolveAndShowWidgetHistoryStartsAtTappedAndStepsBackward() async {
        let history = ["5", "4", "3", "2", "1"].map(makeFeedItem)
        let source = StubSource(history: history, randomItems: [makeFeedItem("99")])

        // Tapping current widget (5) starts at 5, swiping up steps backward 5 -> 4 -> 3 -> 2 -> 1.
        let resolved = await FeedStore.resolveWidgetHistory(tappedID: "5", source: source, widgetStore: widgetStore)
        XCTAssertEqual(resolved.map(\.id), ["5", "4", "3", "2", "1"])

        let feedStore = FeedStore(source: source)
        feedStore.showWidgetHistory(resolved)
        XCTAssertEqual(feedStore.lane.anchor, .widgetHistory)
        XCTAssertEqual(feedStore.lane.anchor?.label, "Widget")
        XCTAssertEqual(feedStore.item?.id, "5")
        XCTAssertEqual(feedStore.neighbor(.down)?.id, "4")

        // Swiping up commits `.down`, stepping backward to the previous widget.
        feedStore.commit(.down)
        XCTAssertEqual(feedStore.item?.id, "4")
        XCTAssertEqual(feedStore.neighbor(.down)?.id, "3")
        XCTAssertEqual(feedStore.neighbor(.up)?.id, "5")

        // Tapping a slightly stale widget (3) starts at 3 and steps strictly backward (3 -> 2 -> 1).
        let stale = await FeedStore.resolveWidgetHistory(tappedID: "3", source: source, widgetStore: widgetStore)
        XCTAssertEqual(stale.map(\.id), ["3", "2", "1"])
    }

    @MainActor
    func testOfflineFallbackUsesAppGroupHydratedAndRecordedHistory() async {
        let onlineSource = StubSource(history: ["20", "19", "18"].map(makeFeedItem))
        _ = await FeedStore.resolveWidgetHistory(tappedID: "20", source: onlineSource, widgetStore: widgetStore)

        // Simulate a newer widget ("21") seen by the widget extension before going offline.
        let newer = tyDB.CachedMeme(
            id: "21",
            title: "Widget 21",
            mediaType: .image,
            thumbnailUrl: "https://media.test/21/thumbnails/0.jpg",
            url: "https://memes.test/v/21",
            aspectRatio: 1.0
        )
        widgetStore.recordSharedHistory(newer)

        // Now completely offline: falls back to App Group cache starting at "21" -> "20" -> "19" -> "18".
        let offlineSource = StubSource(historyError: URLError(.notConnectedToInternet))
        let resolved = await FeedStore.resolveWidgetHistory(tappedID: "21", source: offlineSource, widgetStore: widgetStore)
        XCTAssertEqual(resolved.map(\.id), ["21", "20", "19", "18"])
        // Hydrated items keep their metadata (e.g. likes).
        XCTAssertEqual(resolved[1].likes, 3)
    }

    @MainActor
    func testOlderServerFallbackUsesSingleItemWhenNoHistoryAvailable() async {
        let single = makeFeedItem("77")
        let olderServer = StubSource(history: [], itemsByID: ["77": single])
        let resolved = await FeedStore.resolveWidgetHistory(tappedID: "77", source: olderServer, widgetStore: widgetStore)
        XCTAssertEqual(resolved.map(\.id), ["77"])
    }

    @MainActor
    func testPagerOpensWidgetHistoryLaneFromWidgetDeepLink() async {
        let history = ["30", "29", "28"].map(makeFeedItem)
        let source = StubSource(history: history, itemsByID: ["30": history[0]])
        let pager = PagerViewController(source: source, chrome: ChromeFactory.make())
        pager.loadViewIfNeeded()

        pager.open(URL(string: "https://memes.marcomiralles.com/v/30?from=widget")!)

        // Wait briefly for the async Task inside `open(_:)` to settle.
        for _ in 0..<20 {
            if pager.store.lane.anchor == .widgetHistory { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(pager.store.lane.anchor, .widgetHistory)
        XCTAssertEqual(pager.store.item?.id, "30")
        XCTAssertEqual(pager.store.neighbor(.down)?.id, "29")
    }
}
