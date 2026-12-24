import Foundation
import XCTest

private final class RecordedRequestStore: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [(request: URLRequest, body: Data?)] = []
    private var _handler: (@Sendable (URLRequest, Data?) throws -> (HTTPURLResponse, Data))?

    var requests: [(request: URLRequest, body: Data?)] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    func reset(handler: @escaping @Sendable (URLRequest, Data?) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        defer { lock.unlock() }
        _requests = []
        _handler = handler
    }

    func recordAndHandle(_ request: URLRequest, body: Data?) throws -> (HTTPURLResponse, Data) {
        lock.lock()
        _requests.append((request, body))
        let handler = _handler
        lock.unlock()
        guard let handler else {
            throw URLError(.badServerResponse)
        }
        return try handler(request, body)
    }
}

private final class MockURLProtocol: URLProtocol {
    static let store = RecordedRequestStore()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData = readBody(from: request)
        do {
            let (response, data) = try Self.store.recordAndHandle(request, body: bodyData)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        return data
    }
}

final class ResolverRoutingTests: XCTestCase {
    private let mockWebhookURL = "http://127.0.0.1:1/mock-webhook"
    private let resolverURL = "https://tydb-resolver.vercel.app/api/resolve"
    private let resolverKey = "default-vercel-key-123"
    private let mediaURL = "https://tydb-resolver.vercel.app/api/media?t=tok"

    // Every kind of link the app shares, YouTube included: all must take the same path.
    private let links = [
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        "https://www.youtube.com/shorts/abc123XYZ",
        "https://youtu.be/dQw4w9WgXcQ",
        "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
        "https://x.com/user/status/1234567890",
        "https://twitter.com/user/status/1234567890",
        "https://www.tiktok.com/@creator/video/123456789",
        "https://vm.tiktok.com/ZM8abc123/",
        "https://www.instagram.com/reel/ABC123/",
    ]

    fileprivate static func mockConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return config
    }

    private func makeMockSession() -> URLSession {
        URLSession(configuration: Self.mockConfiguration())
    }

    @MainActor
    private func makeQueue(config: IngestConfig) -> (ShareQueue, URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tydb-resolver-routing-test-\(UUID().uuidString)")
        let queue = ShareQueue(containerURL: tempDir)
        queue.urlSession = makeMockSession()
        queue.saveConfig(config)
        return (queue, tempDir)
    }

    private var config: IngestConfig {
        IngestConfig(discordWebhookURL: mockWebhookURL, resolverEndpointURL: resolverURL, resolverKey: resolverKey)
    }

    /// The webhook URL as configured: posts add `?wait=true` to get the message back.
    fileprivate static func plain(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "?wait=true", with: "")
    }

    private static func ok(_ url: URL, _ status: Int = 200, _ type: String? = nil, _ body: String = "") -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: type.map { ["Content-Type": $0] })!, Data(body.utf8))
    }

    // MARK: - Config

    func testLegacyConfigWithYouTubeFieldsDecodesAndDropsThemOnSave() throws {
        let legacyJSON = #"{"discordWebhookURL":"http://127.0.0.1:1/mock-webhook","resolverEndpointURL":"https://tydb-resolver.vercel.app/api/resolve","resolverKey":"k1","youtubeResolverEndpointURL":"https://yt.example.com/api/resolve","youtubeResolverKey":"old-yt-key"}"#
        let decoded = try JSONDecoder().decode(IngestConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.resolverEndpointURL, "https://tydb-resolver.vercel.app/api/resolve")
        XCTAssertEqual(decoded.resolverKey, "k1")
        let reencoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        XCTAssertFalse(reencoded.contains("youtube"), "Legacy YouTube resolver fields must not be persisted again")
        XCTAssertFalse(reencoded.contains("old-yt-key"))
    }

    // MARK: - End-to-End ShareQueue Routing (Local Mock Only)

    @MainActor
    func testEveryLinkIncludingYouTubeGoesToTheOneResolver() async throws {
        let (resolverURL, mediaURL, webhookURL) = (resolverURL, mediaURL, mockWebhookURL)

        for raw in links {
            // A fresh queue per link: several of these are the same post, which a queue would share only once.
            let (queue, tempDir) = makeQueue(config: config)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            MockURLProtocol.store.reset { request, _ in
                let url = request.url!
                switch Self.plain(url) {
                case resolverURL: return Self.ok(url, 200, "application/json", #"{"media_url":"\#(mediaURL)","ext":"mp4"}"#)
                case mediaURL: return Self.ok(url, 200, "video/mp4", "fake-mp4-bytes")
                case webhookURL: return Self.ok(url, 204)
                default:
                    XCTFail("Unexpected request to \(url.absoluteString) for \(raw)")
                    return Self.ok(url, 500)
                }
            }

            let item = queue.enqueueURL(URL(string: raw)!)
            await queue.processItem(id: item.id)

            XCTAssertEqual(queue.items.first(where: { $0.id == item.id })?.status, .uploaded, "Expected uploaded for \(raw)")
            let requests = MockURLProtocol.store.requests
            let resolveReq = requests.first { $0.request.url?.absoluteString == resolverURL }
            XCTAssertNotNil(resolveReq, "Resolver was not called for \(raw)")
            XCTAssertEqual(resolveReq?.request.value(forHTTPHeaderField: "Authorization"), "Bearer \(resolverKey)")
            let sent = try JSONSerialization.jsonObject(with: resolveReq?.body ?? Data()) as? [String: Any]
            XCTAssertEqual(sent?["url"] as? String, raw)
            XCTAssertEqual(Set(requests.compactMap { $0.request.url?.host }), ["tydb-resolver.vercel.app", "127.0.0.1"],
                           "The app must only talk to the resolver and the webhook for \(raw)")
        }
    }

    @MainActor
    func testResolverFailureFallsBackToLinkOnly() async throws {
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (resolverURL, webhookURL) = (resolverURL, mockWebhookURL)

        for (raw, failure) in [("https://www.youtube.com/watch?v=dQw4w9WgXcQ", 422), ("https://youtu.be/9bZkp7q19f0", 0), ("https://x.com/u/status/1", 422)] {
            MockURLProtocol.store.reset { request, _ in
                let url = request.url!
                if url.absoluteString == resolverURL {
                    if failure == 0 { throw URLError(.timedOut) }
                    return Self.ok(url, failure, "application/json", #"{"error":"extract_failed"}"#)
                }
                if Self.plain(url) == webhookURL { return Self.ok(url, 204) }
                XCTFail("Unexpected request to \(url.absoluteString)")
                return Self.ok(url, 500)
            }

            let item = queue.enqueueURL(URL(string: raw)!)
            await queue.processItem(id: item.id)

            let processed = queue.items.first(where: { $0.id == item.id })
            XCTAssertEqual(processed?.status, .linkOnly, raw)
            XCTAssertEqual(processed?.status.label, "Link only")
            let urls = MockURLProtocol.store.requests.compactMap { $0.request.url.map(Self.plain) }
            XCTAssertEqual(urls, [resolverURL, webhookURL], raw)
        }
    }

    // MARK: - No duplicate link posts

    private func webhookPosts() -> Int {
        MockURLProtocol.store.requests.filter { $0.request.httpMethod == "POST" && $0.request.url.map(Self.plain) == mockWebhookURL }.count
    }

    @MainActor
    func testOwnSiteLinkIsNeverResolvedOrPosted() async throws {
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        // Own-site items left in a queue by an older build (no linkPosted key), in any status.
        let legacy = #"[{"id":"7E57AAAA-0000-0000-0000-000000000001","createdAt":0,"kind":"socialLink","title":"t","sourceURL":"https://memes.marcomiralles.com/v/5707","status":"linkOnly"},{"id":"7E57AAAA-0000-0000-0000-000000000002","createdAt":0,"kind":"socialLink","title":"t","sourceURL":"https://memes.marcomiralles.com/v/1","status":"uploading"}]"#
        try Data(legacy.utf8).write(to: tempDir.appendingPathComponent("queue.json"))
        queue.reload()
        XCTAssertEqual(queue.items.count, 2, "Old queue JSON must still decode")
        MockURLProtocol.store.reset { request, _ in Self.ok(request.url!, 204) }

        let item = queue.enqueueURL(URL(string: "https://memes.marcomiralles.com/v/7176")!)
        XCTAssertEqual(item.statusDetail, "Already on tyDB")
        await queue.processItem(id: item.id)
        await queue.processPending(retryLinkOnly: true)
        await queue.processPending(retryLinkOnly: true)
        XCTAssertEqual(queue.enqueueURL(URL(string: "https://memes.marcomiralles.com/v/7176")!).id, item.id)

        XCTAssertEqual(MockURLProtocol.store.requests.count, 0, "No resolver call and no webhook post for tyDB's own links")
        XCTAssertTrue(queue.items.allSatisfy { $0.status == .uploaded && $0.statusDetail == "Already on tyDB" })
        XCTAssertTrue(ShareQueue.isTyDBLink("https://www.memes.marcomiralles.com/x"))
        XCTAssertFalse(ShareQueue.isTyDBLink("https://notmemes.marcomiralles.com/v/1"))
    }

    @MainActor
    func testLinkOnlyRetriesNeverRepostTheLink() async throws {
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (resolverURL, mediaURL) = (resolverURL, mediaURL)
        let resolves = ResolveSwitch()
        MockURLProtocol.store.reset { request, _ in
            let url = request.url!
            switch url.absoluteString {
            case resolverURL:
                return resolves.on ? Self.ok(url, 200, "application/json", #"{"media_url":"\#(mediaURL)","ext":"mp4"}"#)
                                   : Self.ok(url, 400, "application/json", #"{"error":"unsupported"}"#)
            case mediaURL: return Self.ok(url, 200, "video/mp4", "fake-mp4-bytes")
            default: return request.httpMethod == "POST" ? Self.ok(url, 200, "application/json", #"{"id":"111"}"#) : Self.ok(url, 204)
            }
        }
        let raw = URL(string: "https://x.com/u/status/42")!
        let item = queue.enqueueURL(raw)
        await queue.processItem(id: item.id)
        XCTAssertEqual(webhookPosts(), 1)
        XCTAssertEqual(queue.items.first?.linkPosted, true)

        await queue.processPending(retryLinkOnly: true)   // Retry All / Save & Retry Queue
        await queue.processPending(retryLinkOnly: true)
        let again = queue.enqueueURL(raw)                 // the same URL shared again
        XCTAssertEqual(again.id, item.id)
        await queue.processItem(id: again.id)
        XCTAssertEqual(webhookPosts(), 1, "The plain link must never be posted a second time")
        XCTAssertEqual(queue.items.count, 1)
        XCTAssertEqual(queue.items.first?.status, .linkOnly)

        resolves.on = true                                // once it resolves, the media replaces the link
        await queue.processPending(retryLinkOnly: true)
        XCTAssertEqual(webhookPosts(), 2)
        XCTAssertEqual(MockURLProtocol.store.requests.filter { $0.request.httpMethod == "DELETE" }.map { $0.request.url!.path },
                       ["/mock-webhook/messages/111"])
        XCTAssertEqual(queue.items.first?.status, .uploaded)
    }

    @MainActor
    func testLegacyLinkOnlyItemIsNotRepostedOnRetry() async throws {
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let legacy = #"[{"id":"7E57AAAA-0000-0000-0000-000000000003","createdAt":0,"kind":"socialLink","title":"t","sourceURL":"https://x.com/u/status/7","status":"linkOnly"}]"#
        try Data(legacy.utf8).write(to: tempDir.appendingPathComponent("queue.json"))
        let resolverURL = resolverURL
        MockURLProtocol.store.reset { request, _ in
            request.url!.absoluteString == resolverURL ? Self.ok(request.url!, 400) : Self.ok(request.url!, 204)
        }
        await queue.processPending(retryLinkOnly: true)
        await queue.processPending(retryLinkOnly: true)
        XCTAssertEqual(webhookPosts(), 0)
        XCTAssertEqual(queue.items.first?.status, .linkOnly)
    }

    @MainActor
    func testBackgroundHandoffIsNotUploadedAgainByTheApp() async throws {
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        XCTAssertEqual(queue.config.validWebhookURL?.host, "127.0.0.1", "Background session must only reach the mock")
        MockURLProtocol.store.reset { request, _ in Thread.sleep(forTimeInterval: 0.5); return Self.ok(request.url!, 204) }
        queue.backgroundConfiguration = { _ in Self.mockConfiguration() }
        let item = try queue.enqueueData(Data("fake-png".utf8), fileName: "a.png")
        queue.scheduleBackgroundWebhookUploadIfPossible(for: item.id)   // share sheet closed before the upload ran
        await queue.processPending(retryLinkOnly: true)                 // the app opens later
        await queue.processItem(id: item.id)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(webhookPosts(), 1, "Only the background session posts this file")
    }
}

private final class ResolveSwitch: @unchecked Sendable {
    var on = false
}

/// Each share is one Discord message. A mock webhook on 127.0.0.1 counts the messages; nothing real is ever reached.
final class OneMessagePerShareTests: XCTestCase {
    private let webhook = "http://127.0.0.1:1/mock-webhook"
    private let resolverURL = "https://tydb-resolver.vercel.app/api/resolve"
    private let mediaURL = "https://tydb-resolver.vercel.app/api/media?t=tok"
    private let discord = MockDiscord()

    @MainActor
    private func makeQueue(resolver: Bool = true, dir: URL? = nil) -> (ShareQueue, URL) {
        let tempDir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("tydb-one-message-\(UUID().uuidString)")
        let queue = ShareQueue(containerURL: tempDir)
        queue.urlSession = URLSession(configuration: ResolverRoutingTests.mockConfiguration())
        queue.backgroundConfiguration = { _ in ResolverRoutingTests.mockConfiguration() }
        queue.saveConfig(IngestConfig(discordWebhookURL: webhook, resolverEndpointURL: resolver ? resolverURL : "none"))
        XCTAssertEqual(queue.config.validWebhookURL?.host, "127.0.0.1")
        return (queue, tempDir)
    }

    /// The resolver answers per `discord.resolves`; webhook posts get message ids 1, 2, 3…; deletes are recorded.
    private func serve() {
        let (resolverURL, mediaURL, webhook, discord) = (resolverURL, mediaURL, webhook, discord)
        MockURLProtocol.store.reset { request, _ in
            let url = request.url!
            func reply(_ status: Int, _ body: String = "") -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            switch ResolverRoutingTests.plain(url) {
            case resolverURL: return discord.resolves ? reply(200, #"{"media_url":"\#(mediaURL)","ext":"mp4"}"#) : reply(422)
            case mediaURL: return reply(200, "fake-mp4-bytes")
            case webhook: return try discord.post(request)
            default:
                if url.host == "127.0.0.1", request.httpMethod == "DELETE" {
                    discord.deleted.append(url.lastPathComponent)
                    return reply(204)
                }
                XCTFail("Unexpected request to \(url.absoluteString)")
                return reply(500)
            }
        }
    }

    private var posts: Int {
        MockURLProtocol.store.requests.filter { $0.request.httpMethod == "POST" && $0.request.url?.host == "127.0.0.1" }.count
    }

    /// Messages still in the channel: accepted minus deleted.
    private var messages: Int { discord.accepted - discord.deleted.count }

    func testTrackingVariantsAreOneShare() {
        let same: [[String]] = [
            ["https://x.com/fishfulthought/status/2134670024749273559?LW=abc", "https://x.com/fishfulthought/status/2134670024749273559?Ob=xyz",
             "https://twitter.com/someone/status/2134670024749273559?s=20&t=k", "https://mobile.twitter.com/i/web/status/2134670024749273559"],
            ["https://www.instagram.com/reel/DAbc123/?igsh=MTc4", "https://instagram.com/p/DAbc123/", "https://www.instagram.com/someone/reel/DAbc123"],
            ["https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=xyz", "https://youtu.be/dQw4w9WgXcQ?si=abc", "https://m.youtube.com/watch?v=dQw4w9WgXcQ&feature=share",
             "https://www.youtube.com/shorts/dQw4w9WgXcQ"],
            ["https://www.tiktok.com/@creator/video/7312345678901234567?is_from_webapp=1", "https://tiktok.com/@other/video/7312345678901234567"],
            ["https://example.com/a?id=1&utm_source=ig&fbclid=z", "https://example.com/a?id=1", "https://EXAMPLE.com/a?gclid=q&id=1"],
        ]
        for group in same {
            XCTAssertEqual(Set(group.map(ShareQueue.shareKey)).count, 1, "\(group)")
        }
        XCTAssertNotEqual(ShareQueue.shareKey("https://example.com/a?id=1"), ShareQueue.shareKey("https://example.com/a?id=2"),
                          "Real query parameters must keep pages apart")
        XCTAssertNotEqual(ShareQueue.shareKey("https://example.com/a?t=1"), ShareQueue.shareKey("https://example.com/a?t=2"),
                          "`t` is only a tracking parameter on X")
        XCTAssertNotEqual(ShareQueue.shareKey("https://youtu.be/aaaaaaaaaaa"), ShareQueue.shareKey("https://youtu.be/bbbbbbbbbbb"))
    }

    @MainActor
    func testSameXPostSharedWithDifferentShareParametersPostsOnce() async {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        let first = queue.enqueueURL(URL(string: "https://x.com/fishfulthought/status/2134670024749273559?LW=abc")!)
        await queue.processItem(id: first.id)
        let second = queue.enqueueURL(URL(string: "https://x.com/fishfulthought/status/2134670024749273559?Ob=xyz")!)
        await queue.processItem(id: second.id)
        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(second.statusDetail, "Already shared")
        XCTAssertEqual(posts, 1)
    }

    @MainActor
    func testRetryAllTwiceSendsOnlyWhatNeverReachedDiscord() async throws {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        let uploaded = queue.enqueueURL(URL(string: "https://x.com/u/status/1")!)
        await queue.processItem(id: uploaded.id)                       // media
        discord.resolves = false
        let linkOnly = queue.enqueueURL(URL(string: "https://x.com/u/status/2")!)
        await queue.processItem(id: linkOnly.id)                       // plain link
        discord.refuse = true
        let failed = try queue.enqueueData(Data("png".utf8), fileName: "a.png")
        await queue.processItem(id: failed.id)                         // HTTP 500: definitely not posted
        XCTAssertEqual(queue.items.first { $0.id == failed.id }?.status, .failed)
        XCTAssertEqual(posts, 3)
        discord.refuse = false

        await queue.processPending(retryLinkOnly: true)                // Retry All
        await queue.processPending(retryLinkOnly: true)                // and again
        XCTAssertEqual(posts, 4, "Only the share that never reached Discord is sent again")
        XCTAssertEqual(messages, 3)
        XCTAssertEqual(queue.items.first { $0.id == failed.id }?.status, .uploaded)
        XCTAssertEqual(queue.items.first { $0.id == linkOnly.id }?.status, .linkOnly)
    }

    @MainActor
    func testReshareOfLinkOnlyAndUploadedItemsPostsNothingEvenAfterClearCompleted() async {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        let media = URL(string: "https://www.instagram.com/reel/AAA/")!, link = URL(string: "https://www.instagram.com/reel/BBB/")!
        await queue.processItem(id: queue.enqueueURL(media).id)
        discord.resolves = false
        await queue.processItem(id: queue.enqueueURL(link).id)
        XCTAssertEqual(posts, 2)

        for round in 0..<2 {
            for url in [media, link] {
                let again = queue.enqueueURL(url)
                XCTAssertEqual(again.statusDetail, "Already shared", "round \(round)")
                await queue.processItem(id: again.id)                  // what the share extension does next
            }
            XCTAssertEqual(queue.items.first { $0.sourceURL == media.absoluteString }?.status, .uploaded)
            XCTAssertEqual(queue.items.first { $0.sourceURL == link.absoluteString }?.status, .linkOnly)
            queue.clearCompleted()                                    // the record outlives the items
            XCTAssertTrue(queue.items.isEmpty)
        }
        _ = queue.enqueueURL(link)
        await queue.processPending(retryLinkOnly: true)                // media still won't resolve: the link stays the one message
        await queue.processPending(retryLinkOnly: true)
        XCTAssertEqual(posts, 2)
    }

    @MainActor
    func testSheetClosedMidUploadSendsNoSecondCopy() async throws {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        discord.delay = 1
        let item = try queue.enqueueData(Data("png".utf8), fileName: "a.png")
        let foreground = Task { await queue.processItem(id: item.id) }
        while queue.postRecord(for: item)?.state != .posting { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))                  // the request has reached the mock
        foreground.cancel()                                            // ShareViewController.finish()
        queue.scheduleBackgroundWebhookUploadIfPossible(for: item.id)
        await foreground.value
        try await Task.sleep(for: .seconds(1.5))
        await queue.processPending(retryLinkOnly: true)                // the app opens later
        XCTAssertEqual(posts, 1, "Discord may have the first copy: never send another on its own")
        XCTAssertEqual(queue.items.first?.status, .unconfirmed)
        XCTAssertEqual(queue.postRecord(for: item)?.state, .unknown)
    }

    @MainActor
    func testBackgroundCompletionIsRecorded() async throws {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        let item = try queue.enqueueData(Data("png".utf8), fileName: "a.png")
        queue.scheduleBackgroundWebhookUploadIfPossible(for: item.id)
        XCTAssertEqual(queue.postRecord(for: item)?.state, .posting)
        for _ in 0..<100 where queue.items.first?.status != .uploaded { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(queue.items.first?.status, .uploaded, "The delegate records the background result")
        XCTAssertEqual(queue.postRecord(for: item)?.state, .posted)
        XCTAssertEqual(queue.postRecord(for: item)?.messageID, "1", "Read from the ?wait=true response")
        await queue.processPending(retryLinkOnly: true)
        let reloaded = ShareQueue(containerURL: dir)                  // even a later launch
        reloaded.urlSession = queue.urlSession
        await reloaded.processPending(retryLinkOnly: true)
        XCTAssertEqual(posts, 1)
    }

    @MainActor
    func testTimeoutAfterDiscordAcceptedIsUnknownAndOnlyResentByHand() async throws {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        discord.timeOutAfterAccepting = true
        let item = queue.enqueueURL(URL(string: "https://x.com/u/status/9")!)
        await queue.processItem(id: item.id)
        XCTAssertEqual(queue.items.first?.status, .unconfirmed)
        XCTAssertEqual(posts, 1, "No plain link on top of media Discord may have")
        discord.timeOutAfterAccepting = false
        await queue.processPending(retryLinkOnly: true)
        await queue.processPending(retryLinkOnly: true)
        await queue.processItem(id: item.id, retryLinkOnly: true)
        XCTAssertEqual(queue.enqueueURL(URL(string: "https://x.com/u/status/9?s=20")!).status, .unconfirmed)
        XCTAssertEqual(posts, 1, "An unknown result is never resent automatically")

        await queue.sendAgain(id: item.id)                             // the person picks Send again
        XCTAssertEqual(posts, 2)
        XCTAssertEqual(queue.items.first?.status, .uploaded)
    }

    @MainActor
    func testDefiniteMediaFailureFallsBackToTheLinkButUnknownDoesNot() async throws {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        discord.refuseUploads = true                                   // media refused with HTTP 413, links accepted
        let item = queue.enqueueURL(URL(string: "https://x.com/u/status/10")!)
        await queue.processItem(id: item.id)
        XCTAssertEqual(queue.items.first?.status, .linkOnly)
        XCTAssertEqual(posts, 2)
        XCTAssertEqual(messages, 1)
    }

    @MainActor
    func testUnreachableWebhookIsRetriedAutomatically() async throws {
        let (queue, dir) = makeQueue(resolver: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        discord.unreachable = true                                     // cannotConnectToHost: nothing sent
        let item = try queue.enqueueData(Data("png".utf8), fileName: "a.png")
        await queue.processItem(id: item.id)
        XCTAssertEqual(queue.items.first?.status, .failed)
        XCTAssertNil(queue.postRecord(for: item))
        discord.unreachable = false
        await queue.processPending()
        XCTAssertEqual(queue.items.first?.status, .uploaded)
        XCTAssertEqual(messages, 1)
    }

    @MainActor
    func testMediaAfterLinkDeletesOnlyThatSharesLink() async {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        let other = queue.enqueueURL(URL(string: "https://x.com/u/status/100")!)
        await queue.processItem(id: other.id)                          // message 1: someone else's media, stays
        discord.resolves = false
        let item = queue.enqueueURL(URL(string: "https://x.com/u/status/200")!)
        await queue.processItem(id: item.id)                           // message 2: this share's link
        XCTAssertEqual(queue.postRecord(for: item)?.messageID, "2")
        discord.resolves = true
        await queue.processPending(retryLinkOnly: true)                // message 3: its media
        await queue.processPending(retryLinkOnly: true)
        XCTAssertEqual(posts, 3)
        XCTAssertEqual(discord.deleted, ["2"], "Exactly the share's own link goes, by its saved id")
        XCTAssertEqual(queue.items.first { $0.id == item.id }?.status, .uploaded)
        XCTAssertEqual(messages, 2)
    }

    @MainActor
    func testLinkOnlyWithoutSavedIDIsLeftAlone() async throws {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacy = #"[{"id":"7E57AAAA-0000-0000-0000-000000000009","createdAt":0,"kind":"socialLink","title":"t","sourceURL":"https://x.com/u/status/7","status":"linkOnly","linkPosted":true}]"#
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("queue.json"))
        queue.reload()
        serve()
        await queue.processPending(retryLinkOnly: true)
        XCTAssertEqual(MockURLProtocol.store.requests.count, 0, "No id to delete the link by: no media on top of it")
    }

    @MainActor
    func testSameURLAsLinkAndTextIsOneMessage() async {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        discord.resolves = false
        let url = URL(string: "https://www.tiktok.com/@creator/video/7312345678901234567")!
        let asLink = queue.enqueueURL(url)
        let asText = queue.enqueueURL(URL(string: url.absoluteString)!)   // the plain-text provider's copy
        XCTAssertEqual(asLink.id, asText.id)
        await queue.processItem(id: asLink.id)
        await queue.processItem(id: asText.id)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(queue.items.count, 1)
    }

    @MainActor
    func testCrashDuringPostingBecomesUnknownOnReload() async throws {
        let (queue, dir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: dir) }
        serve()
        discord.hang = true
        let item = queue.enqueueURL(URL(string: "https://x.com/u/status/11")!)
        let inFlight = Task { await queue.processItem(id: item.id) }
        while queue.postRecord(for: item)?.state != .posting { try await Task.sleep(for: .milliseconds(20)) }
        // The process dies here; the next launch reads what it left on disk.
        let relaunched = ShareQueue(containerURL: dir)
        relaunched.urlSession = queue.urlSession
        XCTAssertEqual(relaunched.postRecord(for: item)?.state, .unknown)
        XCTAssertEqual(relaunched.items.first?.status, .unconfirmed)
        discord.hang = false
        await relaunched.processPending(retryLinkOnly: true)
        inFlight.cancel()
        await inFlight.value
        XCTAssertEqual(posts, 1, "Never sent again on its own")
    }
}

private final class MockDiscord: @unchecked Sendable {
    var resolves = true
    var refuse = false
    var refuseUploads = false
    var unreachable = false
    var timeOutAfterAccepting = false
    var hang = false
    var delay: TimeInterval = 0
    var deleted: [String] = []
    private(set) var accepted = 0

    func post(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = URL(string: "http://127.0.0.1:1/mock-webhook?wait=true")!
        if unreachable { throw URLError(.cannotConnectToHost) }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        while hang { Thread.sleep(forTimeInterval: 0.05) }
        let isUpload = request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/") == true
        if refuse || (refuseUploads && isUpload) { return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data()) }
        accepted += 1
        if timeOutAfterAccepting { throw URLError(.timedOut) }
        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"id":"\#(accepted)"}"#.utf8))
    }
}
