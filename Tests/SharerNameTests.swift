import Foundation
import XCTest

/// "Shared by <name>" on Discord posts. Mock webhook (127.0.0.1) and mock resolver only.
final class SharerNameTests: XCTestCase {
    private let mockWebhookURL = "http://127.0.0.1:1/mock-webhook"
    private let resolverURL = "https://tydb-resolver.vercel.app/api/resolve"
    private let mediaURL = "https://tydb-resolver.vercel.app/api/media?t=tok"
    private let sharer = "Zed Tester"

    override func setUp() { SharerName.save(nil) }
    override func tearDown() { SharerName.save(nil) }

    @MainActor
    private func makeQueue() -> (ShareQueue, URL) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tydb-sharer-test-\(UUID().uuidString)")
        let queue = ShareQueue(containerURL: tempDir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        queue.urlSession = URLSession(configuration: config)
        queue.saveConfig(IngestConfig(discordWebhookURL: mockWebhookURL, resolverEndpointURL: resolverURL, resolverKey: "k"))
        return (queue, tempDir)
    }

    private static func ok(_ url: URL, _ status: Int = 200, _ type: String? = nil, _ body: String = "") -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: type.map { ["Content-Type": $0] })!, Data(body.utf8))
    }

    private func webhookBodies() -> [String] {
        MockURLProtocol.store.requests.filter { $0.request.url?.host == "127.0.0.1" && $0.request.url?.path == "/mock-webhook" }
            .map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
    }

    /// The JSON message from a plain-link post or a multipart body's payload_json part.
    private func payload(_ body: String) throws -> [String: Any] {
        var json = body
        if let start = body.range(of: "Content-Type: application/json\r\n\r\n") {
            json = String(body[start.upperBound...]).components(separatedBy: "\r\n")[0]
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func assertNoMentions(_ p: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        let allowed = p["allowed_mentions"] as? [String: Any]
        XCTAssertEqual((allowed?["parse"] as? [Any])?.count, 0, "allowed_mentions.parse must be []", file: file, line: line)
    }

    // MARK: - Text

    func testMessageWithAndWithoutName() {
        let link = ShareItem(kind: .socialLink, title: "t", sourceURL: "https://x.com/u/status/1")
        let file = ShareItem(kind: .mediaFile, title: "t")
        XCTAssertEqual(DiscordWebhookDestination.messageContent(for: link, sharerName: "Theo"), "Shared by Theo via tyDB iOS (https://x.com/u/status/1)")
        XCTAssertEqual(DiscordWebhookDestination.messageContent(for: file, sharerName: "Theo"), "Shared by Theo via tyDB iOS")
        XCTAssertEqual(DiscordWebhookDestination.messageContent(for: link, sharerName: nil), "Shared via tyDB iOS (https://x.com/u/status/1)")
        XCTAssertEqual(DiscordWebhookDestination.messageContent(for: file, sharerName: nil), "Shared via tyDB iOS")
        // Nothing stored: today's text exactly.
        XCTAssertNil(SharerName.current)
        XCTAssertEqual(DiscordWebhookDestination.messageContent(for: link), "Shared via tyDB iOS (https://x.com/u/status/1)")
    }

    func testCleanAndEscape() {
        SharerName.save("  Zed\n\nTester  ")
        XCTAssertEqual(SharerName.current, sharer, "Stored in the shared Keychain, trimmed and on one line")
        XCTAssertEqual(SharerName.clean(String(repeating: "a", count: 40)).count, 30)
        XCTAssertEqual(SharerName.escaped("*b* _i_ ~s~ `c` |x| > # - [l](u) \\"),
                       ##"\*b\* \_i\_ \~s\~ \`c\` \|x\| \> \# \- \[l\]\(u\) \\"##)
        XCTAssertEqual(SharerName.escaped("@everyone <@123>"), #"\@everyone \<\@123\>"#)
        SharerName.save("   ")
        XCTAssertNil(SharerName.current, "A blank name clears it")
    }

    // MARK: - Queue (the same code the share extension runs, reading the name from the shared store)

    @MainActor
    func testPlainLinkPostCarriesStoredNameAndNoMentions() async throws {
        SharerName.save(sharer)
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let resolverURL = resolverURL
        MockURLProtocol.store.reset { request, _ in
            request.url!.absoluteString == resolverURL ? Self.ok(request.url!, 422) : Self.ok(request.url!, 204)
        }
        let item = queue.enqueueURL(URL(string: "https://x.com/u/status/9")!)
        await queue.processItem(id: item.id)

        let bodies = webhookBodies()
        XCTAssertEqual(bodies.count, 1)
        let p = try payload(bodies[0])
        XCTAssertEqual(p["content"] as? String, "Shared by Zed Tester via tyDB iOS (https://x.com/u/status/9)")
        assertNoMentions(p)
        let resolveBody = MockURLProtocol.store.requests.first { $0.request.url?.absoluteString == resolverURL }?.body ?? Data()
        XCTAssertFalse(String(decoding: resolveBody, as: UTF8.self).contains("Zed"), "The resolver never sees the name")
    }

    @MainActor
    func testNoNameKeepsOldTextInQueuePosts() async throws {
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        MockURLProtocol.store.reset { request, _ in Self.ok(request.url!, 204) }
        let item = try queue.enqueueData(Data("fake-png".utf8), fileName: "a.png")
        await queue.processItem(id: item.id)
        let p = try payload(try XCTUnwrap(webhookBodies().first))
        XCTAssertEqual(p["content"] as? String, "Shared via tyDB iOS")
        assertNoMentions(p)
    }

    @MainActor
    func testResolvedMediaUploadCarriesNameButFileNameAndResolverDoNot() async throws {
        SharerName.save(sharer)
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (resolverURL, mediaURL) = (resolverURL, mediaURL)
        MockURLProtocol.store.reset { request, _ in
            let url = request.url!
            switch url.absoluteString {
            case resolverURL: return Self.ok(url, 200, "application/json", #"{"media_url":"\#(mediaURL)","ext":"mp4"}"#)
            case mediaURL: return Self.ok(url, 200, "video/mp4", "fake-mp4-bytes")
            default: return Self.ok(url, 204)
            }
        }
        let item = queue.enqueueURL(URL(string: "https://www.tiktok.com/@creator/video/1")!)
        await queue.processItem(id: item.id)
        XCTAssertEqual(queue.items.first?.status, .uploaded)

        let body = try XCTUnwrap(webhookBodies().first)
        let p = try payload(body)
        XCTAssertEqual(p["content"] as? String, "Shared by Zed Tester via tyDB iOS (https://www.tiktok.com/@creator/video/1)")
        assertNoMentions(p)
        let fileHeader = try XCTUnwrap(body.components(separatedBy: "\r\n").first { $0.contains("filename=") })
        XCTAssertFalse(fileHeader.contains("Zed"), "The uploaded file's name never carries the sharer's name")
        for req in MockURLProtocol.store.requests where req.request.url?.host != "127.0.0.1" {
            let all = (req.request.url?.absoluteString ?? "") + String(decoding: req.body ?? Data(), as: UTF8.self)
                + (req.request.allHTTPHeaderFields ?? [:]).description
            XCTAssertFalse(all.contains("Zed"), "Only the webhook sees the name: \(req.request.url!)")
        }
    }

    @MainActor
    func testMarkdownAndEveryoneAreEscapedAndCannotPing() async throws {
        SharerName.save("@everyone **hi** <@1>")
        let (queue, tempDir) = makeQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        MockURLProtocol.store.reset { request, _ in Self.ok(request.url!, 204) }
        let item = try queue.enqueueData(Data("fake-png".utf8), fileName: "a.png")
        await queue.processItem(id: item.id)
        let p = try payload(try XCTUnwrap(webhookBodies().first))
        XCTAssertEqual(p["content"] as? String, #"Shared by \@everyone \*\*hi\*\* \<\@1\> via tyDB iOS"#)
        assertNoMentions(p)
    }

    /// The share extension's background upload writes its body with writeMultipartBody and messageContent.
    func testBackgroundMultipartBodyCarriesNameAndNoMentions() throws {
        SharerName.save(sharer)
        let dir = FileManager.default.temporaryDirectory
        let src = dir.appendingPathComponent("src-\(UUID().uuidString).png")
        let out = dir.appendingPathComponent("out-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: out) }
        try Data("fake".utf8).write(to: src)
        try DiscordWebhookDestination.writeMultipartBody(
            to: out, boundary: "B", content: DiscordWebhookDestination.messageContent(for: ShareItem(kind: .mediaFile, title: "t")),
            fileName: src.lastPathComponent, mimeType: "image/png", fileURL: src)
        let p = try payload(String(decoding: try Data(contentsOf: out), as: UTF8.self))
        XCTAssertEqual(p["content"] as? String, "Shared by Zed Tester via tyDB iOS")
        assertNoMentions(p)
        let built = DiscordWebhookDestination.buildMultipartBody(boundary: "B", content: "x", fileName: "f.png", mimeType: "image/png", fileData: Data())
        assertNoMentions(try payload(String(decoding: built, as: UTF8.self)))
    }
}
