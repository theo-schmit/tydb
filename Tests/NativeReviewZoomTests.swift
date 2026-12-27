import XCTest
@testable import tyDB

final class ZoomMathTests: XCTestCase {
    private let page = CGSize(width: 400, height: 800), media = CGSize(width: 400, height: 300)

    func testPinchKeepsWhatIsUnderTheFingers() {
        let start = CGPoint(x: 60, y: -40), now = CGPoint(x: 80, y: 10)
        for from in [Zoom.identity, Zoom(scale: 2, offset: CGPoint(x: 50, y: -20))] {
            let point = CGPoint(x: (start.x - from.offset.x) / from.scale, y: (start.y - from.offset.y) / from.scale)
            let z = from.pinched(by: 1.5, from: start, to: now)
            XCTAssertEqual(z.scale, from.scale * 1.5, accuracy: 0.001)
            XCTAssertEqual(point.x * z.scale + z.offset.x, now.x, accuracy: 0.001)
            XCTAssertEqual(point.y * z.scale + z.offset.y, now.y, accuracy: 0.001)
        }
    }

    func testScaleGivesPastItsLimitsWithoutAJump() {
        XCTAssertEqual(Zoom.banded(3), 3)
        XCTAssertLessThan(Zoom.banded(8), 6)
        XCTAssertGreaterThan(Zoom.banded(0.5), 0.7)
        for s: CGFloat in [0.8, 1, 2, 4, 4.6] { XCTAssertEqual(Zoom.banded(Zoom.unbanded(s)), s, accuracy: 0.001) }
    }

    func testSettles() {
        XCTAssertEqual(Zoom(scale: 1.04, offset: CGPoint(x: 9, y: 9)).settled(media: media, page: page), .identity)
        XCTAssertEqual(Zoom(scale: 0.8, offset: CGPoint(x: 9, y: 9)).settled(media: media, page: page), .identity)
        // Twice as large: 200 to either side, and up and down it still fits, so it stays in the middle.
        let z = Zoom(scale: 2, offset: CGPoint(x: 500, y: 90)).settled(media: media, page: page)
        XCTAssertEqual(z, Zoom(scale: 2, offset: CGPoint(x: 200, y: 0)))
        XCTAssertEqual(Zoom(scale: 5, offset: .zero).settled(media: media, page: page).scale, 4)
    }

    func testPanGivesAtTheEdge() {
        let z = Zoom(scale: 2, offset: .zero).panned(by: CGPoint(x: 260, y: 0), media: media, page: page)
        XCTAssertGreaterThan(z.offset.x, 200)
        XCTAssertLessThan(z.offset.x, 260)
    }
}

final class FlagReasonTests: XCTestCase {
    private func item(_ names: [String]?, _ reason: String?) -> FeedItem {
        FeedItem(id: "1", mediaType: .image, fileName: "", auditReason: reason, flaggedBy: names, url: URL(string: "about:blank")!)
    }
    func testWording() {
        XCTAssertEqual(FlagReason.lines(item(["A"], nil)).people, "flagged by A")
        XCTAssertEqual(FlagReason.lines(item(["A", "B"], nil)).people, "flagged by A and B")
        XCTAssertEqual(FlagReason.lines(item(["A", "B", "C"], "why")).people, "flagged by A, B, and C")
        XCTAssertEqual(FlagReason.lines(item(["A"], "why")).check, "why")
        XCTAssertNil(FlagReason.lines(item(nil, "why")).people)
        XCTAssertEqual(FlagReason.lines(item([], nil)).people, "flagged by user")
        XCTAssertNil(FlagReason.lines(item(nil, nil)).check)
    }
}

/// Answers slowly, and on request not at all or like a server without review mode.
private final class ReviewServer: FeedSource, @unchecked Sendable {
    let real = FixtureFeedSource()
    var old = false, refuses = false
    private(set) var asked: [ReviewAction] = []
    private(set) var receipts: [ReviewReceipt?] = []
    func page(_ r: FeedPageRequest) async throws -> FeedPage {
        var r = r
        if old { r.library = nil }
        var p = try await real.page(r)
        if old { p.library = nil }
        return p
    }
    func topics() async throws -> [Topic] { try await real.topics() }
    func item(id: String) async throws -> FeedItem? { try await real.item(id: id) }
    func flag(_ item: FeedItem, name: String?) async throws {}
    @MainActor func review(_ id: String, _ action: ReviewAction, undoing: ReviewReceipt?) async throws -> ReviewReceipt {
        asked.append(action); receipts.append(undoing)
        try await Task.sleep(for: .milliseconds(60))
        if refuses { throw URLError(.badServerResponse) }
        return ReviewReceipt(count: 5, previousFlags: action == .keep ? 3 : nil, previousFlaggedBy: action == .keep ? ["Sammy"] : nil)
    }
}

@MainActor
final class NativeReviewTests: XCTestCase {
    private func until(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0..<800 { if ok() { return }; try await Task.sleep(for: .milliseconds(10)) }
        XCTFail("timed out: \(what)"); throw CancellationError()
    }

    func testDecisionsEndAsTheLastTapSays() async throws {
        let server = ReviewServer(), s = ReviewStore.shared
        s.decide("a", .kept, source: server) { XCTFail() }
        try await until("under way") { server.asked == [.keep] }
        s.decide("a", nil, source: server) { XCTFail() }
        s.decide("a", .deleted, source: server) { XCTFail() }
        XCTAssertEqual(s.decisions["a"], .deleted)
        try await until("sent") { server.asked.count == 3 }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(server.asked, [.keep, .unkeep, .delete])
        XCTAssertEqual(server.receipts[1]?.previousFlags, 3)
        XCTAssertEqual(server.receipts[1]?.previousFlaggedBy, ["Sammy"])
        XCTAssertEqual(s.decisions["a"], .deleted)
        XCTAssertEqual(s.count, 5)
        s.begin()
        XCTAssertNil(s.decisions["a"])
    }

    func testARefusedDecisionIsTakenBackAndUndoingItAsksNothing() async throws {
        let server = ReviewServer(), s = ReviewStore.shared
        server.refuses = true
        var said = 0
        s.decide("b", .deleted, source: server) { said += 1 }
        try await until("refused") { said == 1 }
        XCTAssertNil(s.decisions["b"])
        s.decide("b", nil, source: server) { said += 1 }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(server.asked, [.delete])
        XCTAssertEqual(said, 1)
    }

    private func pager(_ source: any FeedSource) async throws -> (PagerViewController, UIWindow) {
        let p = PagerViewController(source: source, chrome: ChromeFactory.make())
        let w = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        w.rootViewController = p
        w.makeKeyAndVisible()
        try await until("feed") { p.coordinator.playingCount == 1 }
        return (p, w)
    }

    func testReviewModeAndBack() async throws {
        await FixtureQueue.shared.reset()
        let (p, w) = try await pager(FixtureFeedSource())
        defer { p.coordinator.activate(nil); w.isHidden = true }
        p.setOffset(p.view.bounds.height, axis: .vertical); p.release(velocity: 0); p.stepSpring(to: 2)
        XCTAssertEqual(p.store.current?.id, "fmain-1")
        XCTAssertNil(p.actions.vote)
        p.actions.enterReview()
        try await until("review") { p.headerState.isReview && p.coordinator.activeID == "freview-0" }
        XCTAssertEqual(p.store.lane.items.prefix(4).map { FlagReason.lines($0).people }, ["flagged by Theo", "flagged by user", "flagged by Sammy and Marco", "flagged by A, B, and C"])
        XCTAssertTrue(p.store.lane.items.dropFirst(4).allSatisfy { FlagReason.lines($0).people == nil }, "the content check's come after")
        XCTAssertEqual(ReviewStore.shared.count, 12)
        XCTAssertLessThanOrEqual(p.coordinator.playingCount, 1)

        // Autoplay: only a decision moves on.
        NativeSettings.shared.autoplay = true
        defer { NativeSettings.shared.autoplay = false }
        XCTAssertFalse(p.coordinator.onEnded(), "a video loops")
        p.actions.vote?(try XCTUnwrap(p.store.current), .kept)
        XCTAssertTrue(p.isSettling)
        p.stepSpring(to: 2)
        XCTAssertEqual(p.store.current?.id, "freview-1")
        p.actions.vote?(try XCTUnwrap(p.store.lane.items.first), nil)
        XCTAssertFalse(p.isSettling, "undo stays")

        p.actions.exitReview()
        XCTAssertFalse(p.headerState.isReview)
        XCTAssertEqual(p.store.current?.id, "fmain-1", "back where it was")
        XCTAssertNil(p.actions.vote)
        try await until("plays on") { p.coordinator.activeID == "fmain-1" && p.coordinator.playingCount == 1 }
    }

    func testAnOldServerNeverGetsDeleteButtons() async throws {
        let server = ReviewServer()
        server.old = true
        let (p, w) = try await pager(server)
        defer { p.coordinator.activate(nil); w.isHidden = true }
        p.actions.enterReview()
        try await until("says so") { p.presentedViewController is UIAlertController }
        XCTAssertFalse(p.headerState.isReview)
        XCTAssertNil(p.actions.vote)
        p.dismiss(animated: false)
    }

    /// The wire format of the live source.
    func testRequestSaysTheLibraryOnlyInReview() throws {
        var r = FeedPageRequest(anchor: nil, seed: "s", seen: [])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(r), as: UTF8.self).contains("library"))
        r.library = .review
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(r), as: UTF8.self).contains(#""library":"review""#))
        let page = try JSONDecoder().decode(FeedPage.self, from: Data(#"{"items":[],"anchorSpent":true,"end":true,"library":"review","libraryCount":3}"#.utf8))
        XCTAssertEqual(page.libraryCount, 3)
    }
}

@MainActor
final class LikeStoreTests: XCTestCase {
    private final class Server: FeedSource, @unchecked Sendable {
        var refuses = false, likes = 4, asked: [Bool] = []
        func page(_ r: FeedPageRequest) async throws -> FeedPage { FeedPage(items: []) }
        func topics() async throws -> [Topic] { [] }
        func item(id: String) async throws -> FeedItem? { nil }
        func flag(_ item: FeedItem, name: String?) async throws {}
        @MainActor func like(_ id: String, _ liked: Bool) async throws -> Int {
            asked.append(liked)
            try await Task.sleep(for: .milliseconds(50))
            if refuses { throw URLError(.badServerResponse) }
            likes += liked ? 1 : -1
            return likes
        }
    }
    private let item = FeedItem(id: "7", mediaType: .image, fileName: "", likes: 4, url: URL(string: "about:blank")!)

    func testLikesAreRememberedAndCounted() async throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "likes-test"))
        d.removePersistentDomain(forName: "likes-test")
        let s = LikeStore(defaults: d), server = Server()
        XCTAssertEqual(s.count("7", loaded: 4), 4)
        s.toggle(item, source: server)
        XCTAssertTrue(s.isLiked("7"))
        XCTAssertEqual(s.count("7", loaded: 4), 5, "at once")
        XCTAssertTrue(LikeStore(defaults: d).isLiked("7"), "remembered")
        try await Task.sleep(for: .milliseconds(20))
        s.toggle(item, source: server); s.toggle(item, source: server); s.toggle(item, source: server)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(server.asked, [true, false], "the last tap wins")
        XCTAssertFalse(s.isLiked("7"))
        XCTAssertEqual(s.count("7", loaded: 4), 4)
        server.refuses = true
        s.toggle(item, source: server)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(s.isLiked("7"), "taken back")
        XCTAssertEqual(s.count("7", loaded: 4), 4)
        XCTAssertFalse(LikeStore(defaults: d).isLiked("7"))
    }
}
