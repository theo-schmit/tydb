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

    private func makeItem(id: String = "4242") -> FeedItem {
        FeedItem(
            id: id,
            mediaType: .image,
            url: URL(string: "https://media.test/\(id).jpg")!,
            poster: nil,
            title: "Test Meme",
            description: "Description",
            transcript: nil,
            transcriptOriginal: nil,
            transcriptLanguage: nil,
            songTitle: nil,
            songArtist: nil,
            dateUploaded: nil,
            fileName: "\(id).jpg"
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
    func testFlagStoreRestoreOnServerError() {
        let store = FlagStore(defaults: defaults)
        store.restoreFlagged("999", name: "Silas")
        XCTAssertTrue(store.isFlagged("999"))
        XCTAssertEqual(store.savedName(for: "999"), "Silas")
    }

    func testLiveFeedSourceUnflagPostsFlaggedFalseWithName() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        let source = LiveFeedSource(base: URL(string: "https://memes.test")!, session: session)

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
