import Foundation
import UniformTypeIdentifiers
import XCTest

final class MultiVideoTwitterShareTests: XCTestCase {
    private let mockWebhookURL = "http://127.0.0.1:1/mock-webhook"
    private let resolverURL = "https://tydb-resolver.vercel.app/api/resolve"
    private let resolverKey = "test-resolver-key"

    private static func mockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    @MainActor
    private func makeQueue() -> (ShareQueue, URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tydb-multi-twitter-test-\(UUID().uuidString)")
        let queue = ShareQueue(containerURL: tempDir)
        queue.urlSession = Self.mockSession()
        queue.saveConfig(IngestConfig(
            discordWebhookURL: mockWebhookURL,
            resolverEndpointURL: resolverURL,
            resolverKey: resolverKey
        ))
        XCTAssertEqual(queue.config.validWebhookURL?.host, "127.0.0.1")
        return (queue, tempDir)
    }

    private static func plain(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "?wait=true", with: "")
    }

    private static func ok(_ url: URL, _ status: Int = 200, _ type: String? = nil, _ body: String = "") -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: type.map { ["Content-Type": $0] })!, Data(body.utf8))
    }

    // MARK: - Case A: Single tweet containing multiple videos

    @MainActor
    func testMultiVideoSingleTweetUploadsAllVideosInOneWebhookMessage() async throws {
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (resolverURL, webhookURL) = (resolverURL, mockWebhookURL)
        let m1 = "https://tydb-resolver.vercel.app/api/media?t=vid1"
        let m2 = "https://tydb-resolver.vercel.app/api/media?t=vid2"
        let m3 = "https://tydb-resolver.vercel.app/api/media?t=vid3"

        let resolverPayload = """
        {
          "media_url": "\(m1)",
          "file_url": "\(m1)",
          "ext": "mp4",
          "source": "Twitter",
          "media": [
            {"media_url": "\(m1)", "file_url": "\(m1)", "ext": "mp4", "filesize": 12},
            {"media_url": "\(m2)", "file_url": "\(m2)", "ext": "mp4", "filesize": 12},
            {"media_url": "\(m3)", "file_url": "\(m3)", "ext": "mp4", "filesize": 12}
          ]
        }
        """

        MockURLProtocol.store.reset { request, _ in
            let url = request.url!
            switch Self.plain(url) {
            case resolverURL: return Self.ok(url, 200, "application/json", resolverPayload)
            case m1: return Self.ok(url, 200, "video/mp4", "VIDEO-ONE-01")
            case m2: return Self.ok(url, 200, "video/mp4", "VIDEO-TWO-02")
            case m3: return Self.ok(url, 200, "video/mp4", "VIDEO-THR-03")
            case webhookURL: return Self.ok(url, 200, "application/json", #"{"id":"9001"}"#)
            default:
                XCTFail("Unexpected request: \(url.absoluteString)")
                return Self.ok(url, 500)
            }
        }

        let item = queue.enqueueURL(URL(string: "https://x.com/creator/status/2136893876036104373")!)
        await queue.processItem(id: item.id)

        XCTAssertEqual(queue.items.first(where: { $0.id == item.id })?.status, .uploaded)
        let webhookPosts = MockURLProtocol.store.requests.filter {
            $0.request.httpMethod == "POST" && $0.request.url.map(Self.plain) == webhookURL
        }
        XCTAssertEqual(webhookPosts.count, 1, "All 3 videos fit under 25 MB and should post in one Discord message")

        let body = String(decoding: webhookPosts[0].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains(#"name="files[0]""#), "Missing files[0]")
        XCTAssertTrue(body.contains(#"name="files[1]""#), "Missing files[1]")
        XCTAssertTrue(body.contains(#"name="files[2]""#), "Missing files[2]")
        XCTAssertTrue(body.contains("VIDEO-ONE-01"))
        XCTAssertTrue(body.contains("VIDEO-TWO-02"))
        XCTAssertTrue(body.contains("VIDEO-THR-03"))
    }

    func testMultiFileUploadBatchesWhenTotalSizeExceedsMaxBytesAndClaimsOnce() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tydb-batch-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let f1 = tempDir.appendingPathComponent("v1.mp4")
        let f2 = tempDir.appendingPathComponent("v2.mp4")
        let f3 = tempDir.appendingPathComponent("v3.mp4")
        try Data(repeating: 0x41, count: 40).write(to: f1) // "AAAA..."
        try Data(repeating: 0x42, count: 40).write(to: f2) // "BBBB..."
        try Data(repeating: 0x43, count: 60).write(to: f3) // "CCCC..."

        let webhookURL = mockWebhookURL
        let counter = AtomicCounter()
        MockURLProtocol.store.reset { request, _ in
            let n = counter.next()
            return Self.ok(request.url!, 200, "application/json", #"{"id":"\#(n)"}"#)
        }

        let willSendCount = AtomicCounter()
        var dest = DiscordWebhookDestination(
            webhookURL: URL(string: webhookURL)!,
            maxBytes: 100,
            session: Self.mockSession()
        )
        dest.willSend = { _ = willSendCount.next() }

        let item = ShareItem(kind: .socialLink, title: "x.com/u/status/1", sourceURL: "https://x.com/u/status/1")
        let firstID = try await dest.upload(item: item, localFiles: [
            (url: f1, fileName: "v1.mp4", mimeType: "video/mp4"),
            (url: f2, fileName: "v2.mp4", mimeType: "video/mp4"),
            (url: f3, fileName: "v3.mp4", mimeType: "video/mp4"),
        ])

        XCTAssertEqual(firstID, "1")
        XCTAssertEqual(willSendCount.value, 1, "willSend must only run once before the first batch")

        let posts = MockURLProtocol.store.requests.filter { $0.request.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2, "40+40=80 in batch 1, 60 in batch 2")
        let body1 = String(decoding: posts[0].body ?? Data(), as: UTF8.self)
        let body2 = String(decoding: posts[1].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body1.contains(#"name="files[0]""#) && body1.contains(#"name="files[1]""#))
        XCTAssertFalse(body1.contains(#"name="files[2]""#))
        XCTAssertTrue(body2.contains(#"name="files[0]""#) && body2.contains("v3.mp4"))
    }

    @MainActor
    func testMultiVideoTweetPartialDownloadFailureStillUploadsRemainingVideos() async throws {
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (resolverURL, webhookURL) = (resolverURL, mockWebhookURL)
        let m1 = "https://tydb-resolver.vercel.app/api/media?t=ok1"
        let m2 = "https://tydb-resolver.vercel.app/api/media?t=bad2"
        let m3 = "https://tydb-resolver.vercel.app/api/media?t=ok3"

        let resolverPayload = """
        {
          "media_url": "\(m1)",
          "file_url": "\(m1)",
          "ext": "mp4",
          "media": [
            {"media_url": "\(m1)", "file_url": "\(m1)", "ext": "mp4"},
            {"media_url": "\(m2)", "file_url": "\(m2)", "ext": "mp4"},
            {"media_url": "\(m3)", "file_url": "\(m3)", "ext": "mp4"}
          ]
        }
        """

        MockURLProtocol.store.reset { request, _ in
            let url = request.url!
            switch Self.plain(url) {
            case resolverURL: return Self.ok(url, 200, "application/json", resolverPayload)
            case m1: return Self.ok(url, 200, "video/mp4", "GOOD-ONE")
            case m2: return Self.ok(url, 502, "application/json", #"{"error":"upstream"}"#)
            case m3: return Self.ok(url, 200, "video/mp4", "GOOD-THREE")
            case webhookURL: return Self.ok(url, 200, "application/json", #"{"id":"77"}"#)
            default:
                XCTFail("Unexpected request: \(url.absoluteString)")
                return Self.ok(url, 500)
            }
        }

        let item = queue.enqueueURL(URL(string: "https://x.com/creator/status/55555")!)
        await queue.processItem(id: item.id)

        XCTAssertEqual(queue.items.first(where: { $0.id == item.id })?.status, .uploaded)
        let webhookPosts = MockURLProtocol.store.requests.filter {
            $0.request.httpMethod == "POST" && $0.request.url.map(Self.plain) == webhookURL
        }
        XCTAssertEqual(webhookPosts.count, 1)
        let body = String(decoding: webhookPosts[0].body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("GOOD-ONE"))
        XCTAssertTrue(body.contains("GOOD-THREE"))
        XCTAssertTrue(body.contains(#"name="files[0]""#) && body.contains(#"name="files[1]""#))
    }

    // MARK: - Case B: Multiple videos from same tweet via /video/N & multiple shared URLs/files

    func testXVideoIndexShareKeysStayDistinctWhileTrackingParamsStillDedupe() {
        let v1a = ShareQueue.shareKey("https://x.com/user/status/123456789/video/1?s=20&t=aaa")
        let v1b = ShareQueue.shareKey("https://twitter.com/other/status/123456789/video/1?Ob=zzz")
        let v2a = ShareQueue.shareKey("https://x.com/user/status/123456789/video/2?s=20&t=bbb")
        let bare = ShareQueue.shareKey("https://x.com/user/status/123456789?s=20")

        XCTAssertEqual(v1a, "x:123456789:video:1")
        XCTAssertEqual(v1a, v1b, "Tracking variants of the same /video/1 must dedupe")
        XCTAssertEqual(v2a, "x:123456789:video:2")
        XCTAssertNotEqual(v1a, v2a, "/video/1 and /video/2 from the same tweet must NOT collapse")
        XCTAssertEqual(bare, "x:123456789")
    }

    @MainActor
    func testSharingVideo1ThenVideo2OfSameTweetPostsBoth() async {
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (resolverURL, webhookURL) = (resolverURL, mockWebhookURL)
        let m1 = "https://tydb-resolver.vercel.app/api/media?t=v1"
        let m2 = "https://tydb-resolver.vercel.app/api/media?t=v2"
        let counter = AtomicCounter()

        MockURLProtocol.store.reset { request, body in
            let url = request.url!
            switch Self.plain(url) {
            case resolverURL:
                let reqJSON = (try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]) ?? [:]
                let src = reqJSON["url"] as? String ?? ""
                let media = src.contains("/video/2") ? m2 : m1
                return Self.ok(url, 200, "application/json", #"{"media_url":"\#(media)","ext":"mp4"}"#)
            case m1: return Self.ok(url, 200, "video/mp4", "CLIP-1")
            case m2: return Self.ok(url, 200, "video/mp4", "CLIP-2")
            case webhookURL:
                let id = counter.next()
                return Self.ok(url, 200, "application/json", #"{"id":"\#(id)"}"#)
            default:
                XCTFail("Unexpected request: \(url.absoluteString)")
                return Self.ok(url, 500)
            }
        }

        let first = queue.enqueueURL(URL(string: "https://x.com/user/status/888888/video/1?s=12")!)
        await queue.processItem(id: first.id)

        let second = queue.enqueueURL(URL(string: "https://x.com/user/status/888888/video/2?s=12")!)
        await queue.processItem(id: second.id)

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(queue.items.first { $0.id == first.id }?.status, .uploaded)
        XCTAssertEqual(queue.items.first { $0.id == second.id }?.status, .uploaded)

        // Resharing video 2 with different tracking params must still dedupe.
        let dupSecond = queue.enqueueURL(URL(string: "https://twitter.com/user/status/888888/video/2?Ob=xy")!)
        XCTAssertEqual(dupSecond.id, second.id)
        await queue.processItem(id: dupSecond.id)

        let posts = MockURLProtocol.store.requests.filter {
            $0.request.httpMethod == "POST" && $0.request.url.map(Self.plain) == webhookURL
        }
        XCTAssertEqual(posts.count, 2, "Both /video/1 and /video/2 must be posted, and duplicate /video/2 skipped")
    }

    func testExtractWebURLsFindsAllLinksInSharedText() {
        let text = """
        Check these out:
        https://x.com/a/status/111/video/1
        https://x.com/a/status/111/video/2 and https://x.com/b/status/222
        """
        let urls = ShareQueue.extractWebURLs(in: text).map(\.absoluteString)
        XCTAssertEqual(urls, [
            "https://x.com/a/status/111/video/1",
            "https://x.com/a/status/111/video/2",
            "https://x.com/b/status/222",
        ])
    }

    @MainActor
    func testShareExtensionModelEnqueuesAndUploadsMultipleURLsFromSingleTextShare() async {
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (resolverURL, webhookURL) = (resolverURL, mockWebhookURL)
        let m1 = "https://tydb-resolver.vercel.app/api/media?t=t1"
        let m2 = "https://tydb-resolver.vercel.app/api/media?t=t2"
        let counter = AtomicCounter()

        MockURLProtocol.store.reset { request, body in
            let url = request.url!
            switch Self.plain(url) {
            case resolverURL:
                let reqJSON = (try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]) ?? [:]
                let src = reqJSON["url"] as? String ?? ""
                let media = src.contains("222") ? m2 : m1
                return Self.ok(url, 200, "application/json", #"{"media_url":"\#(media)","ext":"mp4"}"#)
            case m1: return Self.ok(url, 200, "video/mp4", "TEXT-CLIP-1")
            case m2: return Self.ok(url, 200, "video/mp4", "TEXT-CLIP-2")
            case webhookURL:
                let id = counter.next()
                return Self.ok(url, 200, "application/json", #"{"id":"\#(id)"}"#)
            default:
                XCTFail("Unexpected request: \(url.absoluteString)")
                return Self.ok(url, 500)
            }
        }

        let extItem = NSExtensionItem()
        let text = "https://x.com/u/status/111\nhttps://x.com/u/status/222" as NSString
        extItem.attachments = [NSItemProvider(item: text, typeIdentifier: UTType.plainText.identifier)]

        let model = ShareExtensionModel()
        await model.handleInputItems([extItem], queue: queue)

        XCTAssertEqual(model.enqueuedIDs.count, 2, "Both URLs in shared plain text must be enqueued")
        XCTAssertFalse(model.isWorking)
        XCTAssertTrue(queue.items.allSatisfy { $0.status == .uploaded })

        let posts = MockURLProtocol.store.requests.filter {
            $0.request.httpMethod == "POST" && $0.request.url.map(Self.plain) == webhookURL
        }
        XCTAssertEqual(posts.count, 2)
    }

    @MainActor
    func testShareExtensionModelEnqueuesMultipleVideoAttachmentsAndMultipleURLProviders() async throws {
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let webhookURL = mockWebhookURL
        let counter = AtomicCounter()
        MockURLProtocol.store.reset { request, _ in
            let id = counter.next()
            return Self.ok(request.url!, 200, "application/json", #"{"id":"\#(id)"}"#)
        }

        let v1 = tempDir.appendingPathComponent("first.mp4")
        let v2 = tempDir.appendingPathComponent("second.mp4")
        try Data("MP4-ONE".utf8).write(to: v1)
        try Data("MP4-TWO".utf8).write(to: v2)

        let p1 = NSItemProvider(contentsOf: v1)!
        let p2 = NSItemProvider(contentsOf: v2)!
        let extItem = NSExtensionItem()
        extItem.attachments = [p1, p2]

        let model = ShareExtensionModel()
        await model.handleInputItems([extItem], queue: queue)

        XCTAssertEqual(model.enqueuedIDs.count, 2, "Both video attachments must be enqueued")
        XCTAssertEqual(queue.items.filter { $0.status == .uploaded }.count, 2)

        let posts = MockURLProtocol.store.requests.filter {
            $0.request.httpMethod == "POST" && $0.request.url.map(Self.plain) == webhookURL
        }
        XCTAssertEqual(posts.count, 2)
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _value += 1
        return _value
    }
}
