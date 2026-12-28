import Security
import UIKit
import WidgetKit
import XCTest

/// The hourly meme everyone shares: what the widget schedules, sends and falls back to. No real server is reached.
final class SharedWidgetTests: XCTestCase {
    private var dir: URL!
    private var suite: String!
    private var store: MemeWidgetStore!
    private var shared: WidgetSharedStore!
    private let server = MockServer()

    /// The server's side: one meme per version ("m1", "m2", ...), an hour each, by its own clock.
    private final class MockServer: @unchecked Sendable {
        private let lock = NSLock()
        private var _version = 1, _skew: TimeInterval = 0, _left: TimeInterval = 3600
        private var _batch = 0, _mode = "shared", _type = "image", _nextType = "image"
        private var _timelineSupported = true, _largeImages = false
        var version: Int { get { lock.withLock { _version } } set { lock.withLock { _version = newValue } } }
        var skew: TimeInterval { get { lock.withLock { _skew } } set { lock.withLock { _skew = newValue } } }
        var left: TimeInterval { get { lock.withLock { _left } } set { lock.withLock { _left = newValue } } }
        var mode: String { get { lock.withLock { _mode } } set { lock.withLock { _mode = newValue } } }   // shared | old | offline | broken
        var type: String { get { lock.withLock { _type } } set { lock.withLock { _type = newValue } } }
        var nextType: String { get { lock.withLock { _nextType } } set { lock.withLock { _nextType = newValue } } }
        var timelineSupported: Bool { get { lock.withLock { _timelineSupported } } set { lock.withLock { _timelineSupported = newValue } } }
        var largeImages: Bool { get { lock.withLock { _largeImages } } set { lock.withLock { _largeImages = newValue } } }

        static let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image {
            UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }.jpegData(compressionQuality: 0.8)!

        static let largeJPEG: Data = {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            return UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200), format: format).image { ctx in
                UIColor.systemIndigo.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
            }.jpegData(compressionQuality: 0.85)!
        }()

        func answer(_ request: URLRequest, _ body: Data?) throws -> (HTTPURLResponse, Data) {
            let path = request.url!.path
            func reply(_ code: Int, _ data: Data) -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, data)
            }
            if mode == "offline" { throw URLError(.notConnectedToInternet) }
            if path.hasSuffix(".jpg") { return reply(200, largeImages ? Self.largeJPEG : Self.jpeg) }
            if mode == "broken" { return reply(500, Data("{}".utf8)) }
            func item(_ id: String, _ type: String) -> [String: String] {
                ["id": id, "title": "Meme \(id)", "mediaType": type, "thumbnailUrl": "https://media.test/\(id).jpg", "url": "https://memes.test/v/\(id)"]
            }
            if path == "/api/widget" {
                let first = lock.withLock { _batch += 12; return _batch - 11 }   // b1...b12, then b13...b24
                return reply(200, try JSONSerialization.data(withJSONObject: ["items": [item("video", "video")] + (first..<first + 12).map { item("b\($0)", "image") }]))
            }
            if mode == "old" { return reply(404, Data("<html>".utf8)) }
            if path == "/api/widget/timeline" {
                if !timelineSupported { return reply(404, Data("<html>".utf8)) }
                let queryItems = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                let hours = min(24, max(1, Int(queryItems?.first(where: { $0.name == "hours" })?.value ?? "12") ?? 12))
                let now = Date.now.addingTimeInterval(skew), style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                let slot0End = now.addingTimeInterval(left)
                let slot0Start = slot0End.addingTimeInterval(-3600)
                let entries: [[String: Any]] = (0..<hours).map { h in
                    let start = slot0Start.addingTimeInterval(Double(h) * 3600)
                    let end = slot0End.addingTimeInterval(Double(h) * 3600)
                    let slotType = h == 0 ? type : nextType
                    return [
                        "slotStart": start.formatted(style),
                        "expiresAt": end.formatted(style),
                        "version": version + h,
                        "meme": item("m\(version + h)", slotType),
                    ]
                }
                return reply(200, try JSONSerialization.data(withJSONObject: [
                    "entries": entries,
                    "serverNow": now.formatted(style),
                ] as [String: Any]))
            }
            if path == "/api/widget/reroll", let body, let sent = try JSONSerialization.jsonObject(with: body) as? [String: Int], sent["version"] == version {
                version += 1; left = 3600
            }
            let now = Date.now.addingTimeInterval(skew), style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            return reply(200, try JSONSerialization.data(withJSONObject: [
                "meme": item("m\(version)", type), "next": item("m\(version + 1)", nextType), "version": version,
                "expiresAt": now.addingTimeInterval(left).formatted(style), "serverNow": now.formatted(style),
            ] as [String: Any]))
        }
    }

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shared-widget-\(UUID().uuidString)")
        suite = "shared-widget-\(UUID().uuidString)"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        store = MemeWidgetStore(cacheDirectory: dir, userDefaults: UserDefaults(suiteName: suite)!, session: URLSession(configuration: config))
        shared = WidgetSharedStore(service: suite)
        let server = server
        MockURLProtocol.store.reset { try server.answer($0, $1) }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private final class SyncRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _memes: [CachedMeme] = []
        var ids: [String] { lock.withLock { _memes.map(\.id) } }
        var memes: [CachedMeme] { lock.withLock { _memes } }
        func record(_ meme: CachedMeme) { lock.withLock { _memes.append(meme) } }
    }

    private func timeline(
        at now: Date = .now,
        jitter: TimeInterval = 30,
        sync: SyncRecorder? = nil
    ) async -> Timeline<MemeWidgetEntry> {
        await MemeTimelineProvider.buildTimeline(
            store: store,
            sharedStore: shared,
            now: now,
            jitter: jitter,
            syncLiveActivity: { meme in sync?.record(meme) }
        )
    }
    private func ids(_ t: Timeline<MemeWidgetEntry>) -> [String?] { t.entries.map { $0.meme?.id } }
    private func reload(_ t: Timeline<MemeWidgetEntry>, after now: Date) -> TimeInterval {
        // TimelineReloadPolicy keeps its date to itself; Mirror finds it.
        func date(in value: Any) -> Date? { (value as? Date) ?? Mirror(reflecting: value).children.lazy.compactMap { date(in: $0.value) }.first }
        return date(in: t.policy)?.timeIntervalSince(now) ?? -1
    }
    private var calls: [String] {
        MockURLProtocol.store.requests.map { "\($0.request.httpMethod!) \($0.request.url!.path)" }.filter { $0.contains("/api/") }
    }
    private func at(hour: Int) -> Date { Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now)! }

    // MARK: Schedule

    func testShowsTheSharedMemeAndSwitchesOnTheHourByItself() async {
        let now = Date.now
        let t = await timeline(at: now, jitter: 30)
        XCTAssertEqual(ids(t), (1...12).map { "m\($0)" })
        XCTAssertTrue(t.entries.allSatisfy { $0.image != nil && $0.meme?.mediaType == .image })
        for h in 1..<12 {
            XCTAssertEqual(t.entries[h].date.timeIntervalSince(now), Double(h) * 3600, accuracy: 3)
        }
        XCTAssertEqual(reload(t, after: now), 4 * 3600 + 30, accuracy: 3)
        XCTAssertEqual(calls, ["GET /api/widget/timeline"])
    }

    func testTwelveTimelineEntriesStayWellBelowWidgetKitMemoryBudget() async {
        server.largeImages = true
        let now = Date.now
        let t = await timeline(at: now)
        XCTAssertEqual(t.entries.count, 12)

        var totalDecodedBytes = 0
        for entry in t.entries {
            guard let cg = entry.image?.cgImage else {
                XCTFail("Missing decoded CGImage for \(entry.meme?.id ?? "nil")")
                continue
            }
            XCTAssertLessThanOrEqual(max(cg.width, cg.height), MemeWidgetStore.maxThumbnailPixelSize)
            totalDecodedBytes += cg.bytesPerRow * cg.height
        }
        let totalMB = Double(totalDecodedBytes) / (1024 * 1024)
        print(String(format: "12-entry timeline decoded RGBA memory: %.2f MiB (%d bytes)", totalMB, totalDecodedBytes))
        // WidgetKit Jetsam ceiling is 30 MB; 12 downsampled 540px entries must stay well under 20 MiB.
        XCTAssertLessThan(totalDecodedBytes, 20 * 1024 * 1024)
    }

    func testOfflineFallbackServesRemainingFutureHourlySlotsFromCache() async {
        let start = Date.now
        server.left = 3600
        let initial = await timeline(at: start)
        XCTAssertEqual(ids(initial), (1...12).map { "m\($0)" })

        // Go offline and advance 5h30m: slots m1..m5 have elapsed, m6 is active now, m7..m12 remain.
        server.mode = "offline"
        let later = start.addingTimeInterval(5 * 3600 + 1800)
        let offline = await timeline(at: later)
        XCTAssertEqual(ids(offline), (6...12).map { "m\($0)" })
        XCTAssertTrue(offline.entries.allSatisfy { $0.image != nil })
        XCTAssertEqual(offline.entries[0].date.timeIntervalSince(later), 0, accuracy: 1)
        for i in 1..<offline.entries.count {
            let expectedOffset = 1800 + Double(i - 1) * 3600
            XCTAssertEqual(offline.entries[i].date.timeIntervalSince(later), expectedOffset, accuracy: 3)
        }
        XCTAssertEqual(reload(offline, after: later), MemeTimelineProvider.timelineRetryInterval, accuracy: 1)
    }

    func testTimeline404GracefullyFallsBackToCurrentEndpoint() async {
        server.timelineSupported = false
        let now = Date.now
        let t = await timeline(at: now, jitter: 25)
        XCTAssertEqual(ids(t), ["m1", "m2"])
        XCTAssertTrue(t.entries.allSatisfy { $0.image != nil })
        XCTAssertEqual(t.entries[1].date.timeIntervalSince(now), 3600, accuracy: 3)
        XCTAssertEqual(reload(t, after: now), 3625, accuracy: 3)
        XCTAssertEqual(calls, ["GET /api/widget/timeline", "GET /api/widget/current"])
    }

    func testEveryPreScheduledTimelineEntryTargetsItsOwnWidgetDeepLinkURL() async {
        let t = await timeline()
        XCTAssertEqual(t.entries.count, 12)
        for (index, entry) in t.entries.enumerated() {
            let meme = try! XCTUnwrap(entry.meme)
            let url = TyDBSite.widgetMemeURL(from: meme.url, fallbackID: meme.id)
            XCTAssertEqual(url.path, "/v/m\(index + 1)")
            XCTAssertTrue(TyDBSite.isWidgetDeepLink(url))
        }
    }

    func testChecksWithinTheHourAndJustAfterTheSwitch() {
        let noon = at(hour: 12), night = at(hour: 3)
        func wait(_ now: Date, left: TimeInterval) -> TimeInterval {
            MemeTimelineProvider.nextCheck(now: now, switchAt: now.addingTimeInterval(left), jitter: 40).timeIntervalSince(now)
        }
        XCTAssertEqual(wait(noon, left: 3600), 1200)
        XCTAssertEqual(wait(noon, left: 2400), 1200)
        XCTAssertEqual(wait(noon, left: 1200), 1240)      // one reload for the rest of the hour, after the switch
        XCTAssertEqual(wait(noon, left: 10), 50)
        XCTAssertEqual(wait(noon, left: -100), 40)
        XCTAssertEqual(wait(night, left: 3600), 3640)     // at night only the switches
    }

    func testADayStaysInsideTheReloadBudget() {
        let start = at(hour: 0), end = start.addingTimeInterval(86_400)
        var now = start, switchAt = start.addingTimeInterval(1800), reloads = 0
        while now < end {
            reloads += 1
            while switchAt <= now { switchAt += 3600 }
            now = MemeTimelineProvider.nextCheck(now: now, switchAt: switchAt, jitter: 5)
        }
        print("reloads in a day: \(reloads)")
        XCTAssertLessThanOrEqual(reloads, 60)
        XCTAssertGreaterThanOrEqual(reloads, 40)
    }

    func testAWrongPhoneClockDoesNotMoveTheSwitch() async {
        for skew: TimeInterval in [-3 * 86_400, 0, 5 * 3600] {
            server.skew = skew; server.left = 1500
            UserDefaults().removePersistentDomain(forName: suite)
            let now = Date.now
            let t = await timeline(at: now)
            XCTAssertEqual(t.entries[1].date.timeIntervalSince(now), 1500, accuracy: 3, "server off by \(skew)")
        }
        // The clock is set back a day after the answer: still no more than an hour of waiting.
        let state = store.sharedState!, yesterday = Date.now.addingTimeInterval(-86_400)
        let t = MemeTimelineProvider.sharedTimeline(state, store: store, now: yesterday, jitter: 0)
        XCTAssertEqual(t.entries[1].date.timeIntervalSince(yesterday), 3600, accuracy: 1)
    }

    // MARK: Reroll

    func testRerollShowsTheNewMemeWithoutAnotherRequest() async {
        _ = await timeline()
        await MemeWidgetReroll.reroll(widgetStore: store, sharedStore: shared)
        let t = await timeline()
        XCTAssertEqual(t.entries.first?.meme?.id, "m2")
        XCTAssertNotNil(t.entries.first?.image)
        XCTAssertEqual(calls, ["GET /api/widget/timeline", "POST /api/widget/reroll"])
    }

    func testRerollAfterSomebodyElsesTakesTheirsInsteadOfSkippingIt() async {
        _ = await timeline()
        server.version = 5
        await MemeWidgetReroll.reroll(widgetStore: store, sharedStore: shared)
        XCTAssertEqual(store.sharedState?.version, 5)
        XCTAssertEqual(server.version, 5)
    }

    func testRerollAfterTheSwitchSendsTheVersionOnScreen() async throws {
        server.left = 0
        _ = await timeline()                       // m1 is over: the widget has moved on to m2
        XCTAssertEqual(store.sharedState?.shown(at: .now).meme.id, "m2")
        server.version = 2                         // as the server does at the switch
        await MemeWidgetReroll.reroll(widgetStore: store, sharedStore: shared)
        XCTAssertEqual(store.sharedState?.meme.id, "m3")
    }

    func testRerollWithoutConnectionChangesNothing() async {
        _ = await timeline()
        server.mode = "offline"
        await MemeWidgetReroll.reroll(widgetStore: store, sharedStore: shared)
        XCTAssertEqual(store.sharedState?.meme.id, "m1")
        XCTAssertEqual(server.version, 1)
    }

    // MARK: Trouble

    func testWithoutConnectionTheLastMemeStaysAndTheHourStillSwitches() async {
        _ = await timeline()
        for mode in ["offline", "broken"] {
            server.mode = mode
            let soon = Date.now.addingTimeInterval(600)
            let t = await timeline(at: soon)
            XCTAssertEqual(ids(t), (1...12).map { "m\($0)" })
            XCTAssertEqual(reload(t, after: soon), MemeTimelineProvider.timelineRetryInterval, accuracy: 1)
            let later = Date.now.addingTimeInterval(9 * 3600)
            let l = await timeline(at: later)
            XCTAssertEqual(ids(l), ["m10", "m11", "m12"])
            XCTAssertTrue(l.entries.allSatisfy { $0.image != nil })
            XCTAssertEqual(reload(l, after: later), MemeTimelineProvider.timelineRetryInterval, accuracy: 1)
        }
    }

    func testVideosAreRefused() async {
        _ = await timeline()
        server.version = 2; server.type = "video"
        let t = await timeline(at: .now.addingTimeInterval(60))
        XCTAssertEqual(t.entries.first?.meme?.id, "m1")
        server.type = "image"; server.nextType = "video"
        let u = await timeline(at: .now.addingTimeInterval(60))
        XCTAssertEqual(ids(u), ["m2"])
    }

    func testAnOlderAnswerDoesNotReplaceANewerOne() async throws {
        server.version = 7
        _ = try await store.fetchShared()
        server.version = 6; server.skew = -30
        let kept = try await store.fetchShared()
        XCTAssertEqual(kept.version, 7)
        XCTAssertEqual(store.sharedState?.version, 7)
    }

    // MARK: A server without the shared widget

    func testOldServerFallsBackToTheBatchByTheHourAndSwitchesOverLater() async {
        server.mode = "old"
        // What an older build stored for its refresh rate (30 seconds) no longer counts.
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: suite!, kSecAttrAccount: "widget-refresh-seconds",
                    kSecValueData: Data("30".utf8)] as CFDictionary, nil)
        defer { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: suite!] as CFDictionary) }

        let now = Date.now
        let expectedSwitch = MemeTimelineProvider.nextTopOfHour(after: now)
        let t = await timeline(at: now)
        XCTAssertEqual(ids(t), (1...12).map { "b\($0)" })
        XCTAssertEqual(t.entries[1].date.timeIntervalSince(expectedSwitch), 0, accuracy: 1)
        XCTAssertEqual(reload(t, after: now), expectedSwitch.timeIntervalSince(now), accuracy: 1)

        await MemeWidgetReroll.reroll(widgetStore: store, sharedStore: shared)
        let r = await timeline()
        XCTAssertEqual(r.entries.first?.meme?.id, "b2")

        server.mode = "shared"
        let s = await timeline()
        XCTAssertEqual(ids(s), (1...12).map { "m\($0)" })
    }

    /// The old loop: rerolls put used memes back in the batch, and fast timelines went round it five times.
    func testOldServerRerollsNeverRepeatABatch() async {
        server.mode = "old"
        var seen = [await timeline().entries[0].meme!.id]
        for _ in 0..<40 {
            await MemeWidgetReroll.reroll(widgetStore: store, sharedStore: shared)
            let t = await timeline()
            XCTAssertEqual(Set(ids(t)).count, t.entries.count, "a timeline shows the same meme twice")
            seen.append(t.entries[0].meme!.id)
            try? await Task.sleep(for: .milliseconds(30))   // the refill runs in the background
        }
        XCTAssertEqual(Set(seen).count, 41, "repeated: \(seen)")
    }

    func testOneMemeUntilTheServerSaysOtherwise() async {
        for minute in stride(from: 0.0, to: 60, by: 10) {
            server.left = 3600 - minute * 60
            let t = await timeline(at: .now.addingTimeInterval(35))   // past "just received"
            XCTAssertEqual(ids(t), (1...12).map { "m\($0)" }, "pre-scheduled hourly slots only, no random batch")
        }
        XCTAssertFalse(calls.contains("GET /api/widget"), "the batch is never loaded")
        XCTAssertTrue(store.loadCachedMemes().isEmpty)
    }

    func testFirstRunWithoutConnectionTriesAgainSoon() async {
        server.mode = "offline"
        let now = Date.now
        let t = await timeline(at: now)
        XCTAssertEqual(ids(t), [nil])
        XCTAssertEqual(reload(t, after: now), 900, accuracy: 1)
    }

    // MARK: Live Activity sync with the widget

    func testWidgetTimelineAndRerollSyncLiveActivityOnFetchRotationAndReroll() async {
        let synced = SyncRecorder()

        // Initial fetch syncs the Live Activity to m1 (image-only).
        let t1 = await timeline(sync: synced)
        XCTAssertEqual(t1.entries.first?.meme?.id, "m1")
        XCTAssertEqual(synced.ids, ["m1"])
        XCTAssertEqual(synced.memes.last?.mediaType, .image)

        // Widget Reroll advances to m2 and syncs the Live Activity immediately.
        await MemeWidgetReroll.reroll(
            widgetStore: store,
            sharedStore: shared,
            syncLiveActivity: { synced.record($0) }
        )
        XCTAssertEqual(synced.ids, ["m1", "m2"])
        // Let the background prefetch of m3's image finish before going offline.
        try? await Task.sleep(for: .milliseconds(50))

        // Offline Reroll changes nothing for widget or Live Activity.
        server.mode = "offline"
        await MemeWidgetReroll.reroll(
            widgetStore: store,
            sharedStore: shared,
            syncLiveActivity: { synced.record($0) }
        )
        XCTAssertEqual(synced.ids, ["m1", "m2"])

        // Offline across the hour: widget rolls over to next (m3) and syncs Live Activity to m3.
        let afterHour = Date.now.addingTimeInterval(3605)
        let t2 = await timeline(at: afterHour, sync: synced)
        XCTAssertEqual(t2.entries.first?.meme?.id, "m3")
        XCTAssertEqual(synced.ids, ["m1", "m2", "m3"])

        // Back online after someone else rerolled to version 8: widget refresh syncs Live Activity to m8.
        server.mode = "shared"
        server.version = 8
        let t3 = await timeline(at: .now.addingTimeInterval(60), sync: synced)
        XCTAssertEqual(t3.entries.first?.meme?.id, "m8")
        XCTAssertEqual(synced.ids, ["m1", "m2", "m3", "m8"])
        XCTAssertTrue(synced.memes.allSatisfy { $0.mediaType == .image })
    }

    func testLiveActivityDisplayedVersionTracksCurrentAndNextMeme() async {
        let manager = MemeLiveActivityManager(store: shared, widgetStore: store)
        _ = await timeline()   // version 1: meme = m1, next = m2
        XCTAssertEqual(manager.displayedSharedVersion(activeMemeId: "m1"), 1)
        XCTAssertEqual(manager.displayedSharedVersion(activeMemeId: "m2"), 2)
        // If active activity was somehow on an older meme, falls back to what the widget shows now.
        XCTAssertEqual(manager.displayedSharedVersion(activeMemeId: "m0", now: .now), 1)
        XCTAssertEqual(manager.displayedSharedVersion(activeMemeId: "m0", now: .now.addingTimeInterval(3605)), 2)
    }

    // MARK: Widget history deep link & App Group cache

    func testWidgetDeepLinkURLTaggingAndDetection() {
        let tagged = TyDBSite.widgetMemeURL(from: "https://memes.marcomiralles.com/v/42", fallbackID: "42")
        XCTAssertEqual(tagged.absoluteString, "https://memes.marcomiralles.com/v/42?from=widget")
        XCTAssertTrue(TyDBSite.isWidgetDeepLink(tagged))

        // Idempotent: never duplicates `from=widget`.
        let retagged = TyDBSite.widgetMemeURL(from: tagged.absoluteString, fallbackID: "42")
        XCTAssertEqual(retagged.absoluteString, "https://memes.marcomiralles.com/v/42?from=widget")

        // Fallback when rawURL is nil.
        let fallback = TyDBSite.widgetMemeURL(from: nil, fallbackID: "99")
        XCTAssertTrue(TyDBSite.isWidgetDeepLink(fallback))
        XCTAssertEqual(fallback.path, "/v/99")

        // Plain `/v/<id>` share links are NOT widget deep links.
        XCTAssertFalse(TyDBSite.isWidgetDeepLink(URL(string: "https://memes.marcomiralles.com/v/42")!))
    }

    func testSharedHistoryRecordsReverseChronologicalDeduplicatedUpTo20() async {
        // Fetch m1, then reroll through m2..m25 so >20 distinct shared widgets are seen.
        _ = await timeline()
        for _ in 0..<24 {
            await MemeWidgetReroll.reroll(widgetStore: store, sharedStore: shared)
        }
        let history = store.loadSharedHistory()
        XCTAssertEqual(history.count, MemeWidgetStore.maxHistoryCount)
        XCTAssertEqual(history.map(\.id), (6...25).reversed().map { "m\($0)" })

        // Recording an already-seen meme moves it to the front without duplicating.
        let older = history.last!
        store.recordSharedHistory(older)
        let afterRevisit = store.loadSharedHistory()
        XCTAssertEqual(afterRevisit.count, MemeWidgetStore.maxHistoryCount)
        XCTAssertEqual(afterRevisit.first?.id, older.id)
        XCTAssertEqual(Set(afterRevisit.map(\.id)).count, afterRevisit.count)
    }

    func testNextTopOfHourAlignsStrictlyToTopOfHour() {
        let midHour = Date(timeIntervalSince1970: 1_798_413_432) // 2026-12-27T23:17:12Z
        let next = MemeTimelineProvider.nextTopOfHour(after: midHour)
        XCTAssertEqual(Int(next.timeIntervalSince1970) % 3600, 0)
        XCTAssertEqual(next.timeIntervalSince(midHour), 42 * 60 + 48, accuracy: 0.5)

        let exactHour = Date(timeIntervalSince1970: 1_798_416_000) // :00:00
        let following = MemeTimelineProvider.nextTopOfHour(after: exactHour)
        XCTAssertEqual(following.timeIntervalSince(exactHour), 3600, accuracy: 0.5)
    }

    func testShowWidgetTitleDefaultsTruePersistsAndFlowsIntoTimeline() async {
        XCTAssertTrue(store.showWidgetTitle, "Show Meme Title should default to true")
        let tShown = await timeline()
        XCTAssertTrue(tShown.entries.allSatisfy { $0.showTitle })

        store.showWidgetTitle = false
        XCTAssertFalse(store.showWidgetTitle)
        let tHidden = await timeline(at: .now.addingTimeInterval(6))
        XCTAssertTrue(tHidden.entries.allSatisfy { !$0.showTitle })
    }
}
