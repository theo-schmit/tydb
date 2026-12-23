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

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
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
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let (resolverURL, mediaURL, webhookURL) = (resolverURL, mediaURL, mockWebhookURL)

        for raw in links {
            MockURLProtocol.store.reset { request, _ in
                let url = request.url!
                switch url.absoluteString {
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

        for (raw, failure) in [("https://www.youtube.com/watch?v=dQw4w9WgXcQ", 422), ("https://youtu.be/dQw4w9WgXcQ", 0), ("https://x.com/u/status/1", 422)] {
            MockURLProtocol.store.reset { request, _ in
                let url = request.url!
                if url.absoluteString == resolverURL {
                    if failure == 0 { throw URLError(.timedOut) }
                    return Self.ok(url, failure, "application/json", #"{"error":"extract_failed"}"#)
                }
                if url.absoluteString == webhookURL { return Self.ok(url, 204) }
                XCTFail("Unexpected request to \(url.absoluteString)")
                return Self.ok(url, 500)
            }

            let item = queue.enqueueURL(URL(string: raw)!)
            await queue.processItem(id: item.id)

            let processed = queue.items.first(where: { $0.id == item.id })
            XCTAssertEqual(processed?.status, .linkOnly, raw)
            XCTAssertEqual(processed?.status.label, "Link only")
            let urls = MockURLProtocol.store.requests.compactMap { $0.request.url?.absoluteString }
            XCTAssertEqual(urls, [resolverURL, webhookURL], raw)
        }
    }
}
