import Foundation
import XCTest
@testable import tyDB

final class FlagToggleTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suiteName = "flag-toggle-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func makeItem(id: String = "4242", flaggedBy: [String]? = nil) -> FeedItem {
        FeedItem(
            id: id,
            mediaType: .image,
            fileName: "\(id).jpg",
            title: "Test Meme",
            description: "Description",
            flaggedBy: flaggedBy,
            url: URL(string: "https://media.test/\(id).jpg")!
        )
    }

    @MainActor
    func testFlagStoreTogglesPersistsAcrossRelaunchAndPreservesFlaggerName() {
        let item = makeItem(id: "777")
        let store = FlagStore(defaults: defaults)

        var flagCalls = 0
        var unflagCalls: [(String, String?)] = []
        var actions = FeedActions()
        actions.flag = { _ in flagCalls += 1 }
        actions.unflag = { item, name in unflagCalls.append((item.id, name)) }

        XCTAssertFalse(store.isFlagged(item.id))

        // First tap flags with Silas's name
        store.toggle(item, actions, currentName: "Silas")
        XCTAssertTrue(store.isFlagged(item.id))
        XCTAssertEqual(store.savedName(for: item.id), "Silas")
        XCTAssertEqual(flagCalls, 1)
        XCTAssertTrue(unflagCalls.isEmpty)

        // Simulate app relaunch with a fresh FlagStore backed by the same UserDefaults
        let relaunched = FlagStore(defaults: defaults)
        XCTAssertTrue(relaunched.isFlagged(item.id))
        XCTAssertEqual(relaunched.savedName(for: item.id), "Silas")

        // Tapping flag again after relaunch unflags using the saved name ("Silas")
        relaunched.toggle(item, actions, currentName: "SomeoneElse")
        XCTAssertFalse(relaunched.isFlagged(item.id))
        XCTAssertEqual(unflagCalls.count, 1)
        XCTAssertEqual(unflagCalls[0].0, "777")
        XCTAssertEqual(unflagCalls[0].1, "Silas")

        // Relaunch again: stays unflagged
        let afterUnflag = FlagStore(defaults: defaults)
        XCTAssertFalse(afterUnflag.isFlagged(item.id))
    }

    @MainActor
    func testFlagStoreRecognizesServerFlaggedByFromOlderBuildAndUnflagsIt() {
        // Older TestFlight build flagged item "888" as "Silas" with nothing in UserDefaults
        let item = makeItem(id: "888", flaggedBy: ["Marco", "Silas"])
        let store = FlagStore(defaults: defaults)

        XCTAssertFalse(store.isFlagged(item.id))
        XCTAssertTrue(store.isFlagged(item, currentName: "Silas"))
        XCTAssertFalse(store.isFlagged(item, currentName: "Theo"))

        var unflagCalls: [(String, String?)] = []
        var actions = FeedActions()
        actions.unflag = { item, name in unflagCalls.append((item.id, name)) }

        store.toggle(item, actions, currentName: "Silas")
        XCTAssertFalse(store.isFlagged(item, currentName: "Silas"))
        XCTAssertEqual(unflagCalls.count, 1)
        XCTAssertEqual(unflagCalls[0].0, "888")
        XCTAssertEqual(unflagCalls[0].1, "Silas")
    }

    @MainActor
    func testFlagStoreRestoreOnServerError() {
        let store = FlagStore(defaults: defaults)
        store.restoreFlagged("999", name: "Silas")
        XCTAssertTrue(store.isFlagged("999"))
        XCTAssertEqual(store.savedName(for: "999"), "Silas")
    }

    @MainActor
    func testFlagStoreSerializesRapidFlagThenUnflagPerItem() async {
        let store = FlagStore(defaults: defaults)
        var events: [String] = []

        let t1 = store.enqueue(itemId: "123") {
            events.append("flag:start")
            try? await Task.sleep(nanoseconds: 40_000_000)
            events.append("flag:end")
        }
        let t2 = store.enqueue(itemId: "123") {
            events.append("unflag:start")
            events.append("unflag:end")
        }
        _ = await t1.value
        _ = await t2.value

        XCTAssertEqual(events, ["flag:start", "flag:end", "unflag:start", "unflag:end"])
    }

    func testReviewSourceForwardsUnflag() async throws {
        final class SpySource: FeedSource, @unchecked Sendable {
            private let lock = NSLock()
            var unflagged: [(String, String?)] = []
            func page(_ request: FeedPageRequest) async throws -> FeedPage { FeedPage(items: []) }
            func topics() async throws -> [Topic] { [] }
            func item(id: String) async throws -> FeedItem? { nil }
            func flag(_ item: FeedItem, name: String?) async throws {}
            func unflag(_ item: FeedItem, name: String?) async throws {
                lock.withLock { unflagged.append((item.id, name)) }
            }
        }
        let spy = SpySource()
        let review = ReviewSource(base: spy)
        try await review.unflag(makeItem(id: "321"), name: "Theo")
        XCTAssertEqual(spy.unflagged.count, 1)
        XCTAssertEqual(spy.unflagged[0].0, "321")
        XCTAssertEqual(spy.unflagged[0].1, "Theo")
    }

    func testLiveFeedSourceUnflagPostsFlaggedFalseWithName() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        var source = LiveFeedSource()
        source.base = URL(string: "https://memes.test")!
        source.session = session

        final class Capture: @unchecked Sendable {
            private let lock = NSLock()
            var method: String?
            var path: String?
            var body: [String: Any]?
            func set(_ req: URLRequest, _ data: Data?) {
                lock.withLock {
                    method = req.httpMethod
                    path = req.url?.path
                    body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                }
            }
        }
        let capture = Capture()
        MockURLProtocol.store.reset { req, data in
            capture.set(req, data)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{\"ok\":true}".utf8))
        }

        try await source.unflag(makeItem(id: "555"), name: "Silas")
        XCTAssertEqual(capture.method, "POST")
        XCTAssertEqual(capture.path, "/api/flag")
        XCTAssertEqual(capture.body?["id"] as? String, "555")
        XCTAssertEqual(capture.body?["flagged"] as? Bool, false)
        XCTAssertEqual(capture.body?["name"] as? String, "Silas")
    }
}
