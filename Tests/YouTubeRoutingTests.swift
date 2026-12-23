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

final class YouTubeRoutingTests: XCTestCase {
    private let mockWebhookURL = "http://127.0.0.1:1/mock-webhook"
    private let defaultResolverURL = "https://tydb-resolver.vercel.app/api/resolve"
    private let defaultResolverKey = "default-vercel-key-123"
    private let ytResolverURL = "https://yt-aipc.example.com/api/resolve"
    private let ytResolverKey = "yt-aipc-secret-key-999"

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    @MainActor
    private func makeQueue(config: IngestConfig) -> (ShareQueue, URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tydb-yt-routing-test-\(UUID().uuidString)")
        let queue = ShareQueue(containerURL: tempDir)
        queue.urlSession = makeMockSession()
        queue.saveConfig(config)
        return (queue, tempDir)
    }

    // MARK: - Host Detection

    func testYouTubeHostDetection() {
        let youtubeURLs = [
            "https://youtube.com/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/shorts/abc123XYZ",
            "https://youtu.be/dQw4w9WgXcQ?t=42",
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://WWW.YOUTUBE.COM/shorts/UPPERCASE",
            "http://youtu.be/abc123",
        ]
        for raw in youtubeURLs {
            let url = URL(string: raw)!
            XCTAssertTrue(ShareQueue.isYouTubeURL(url), "Expected YouTube URL: \(raw)")
        }

        let nonYouTubeURLs = [
            "https://x.com/user/status/1234567890",
            "https://twitter.com/user/status/1234567890",
            "https://www.tiktok.com/@creator/video/123456789",
            "https://vm.tiktok.com/ZM8abc123/",
            "https://www.instagram.com/reel/ABC123/",
            "https://example.com/watch?v=youtube.com",
            "https://notyoutube.com/watch?v=123",
            "https://youtube.com.evil.com/watch?v=123",
            "ftp://youtube.com/watch?v=123",
        ]
        for raw in nonYouTubeURLs {
            let url = URL(string: raw)!
            XCTAssertFalse(ShareQueue.isYouTubeURL(url), "Expected non-YouTube URL: \(raw)")
        }
    }

    // MARK: - Target Selection & Key Isolation

    func testResolverTargetRoutesYouTubeAndNonYouTubeIndependently() {
        let config = IngestConfig(
            discordWebhookURL: mockWebhookURL,
            resolverEndpointURL: defaultResolverURL,
            resolverKey: defaultResolverKey,
            youtubeResolverEndpointURL: ytResolverURL,
            youtubeResolverKey: ytResolverKey
        )

        let ytURLs = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/shorts/abc123XYZ",
            "https://youtu.be/dQw4w9WgXcQ",
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ",
        ]
        for raw in ytURLs {
            let target = config.resolverTarget(for: URL(string: raw)!)
            XCTAssertEqual(target?.endpointURL.absoluteString, ytResolverURL, "Wrong endpoint for \(raw)")
            XCTAssertEqual(target?.bearerToken, ytResolverKey, "Wrong key for \(raw)")
            XCTAssertEqual(target?.isYouTube, true)
        }

        let nonYTURLs = [
            "https://x.com/user/status/1234567890",
            "https://twitter.com/user/status/1234567890",
            "https://www.tiktok.com/@creator/video/123456789",
            "https://vm.tiktok.com/ZM8abc123/",
            "https://www.instagram.com/reel/ABC123/",
            "https://example.com/article/42",
        ]
        for raw in nonYTURLs {
            let target = config.resolverTarget(for: URL(string: raw)!)
            XCTAssertEqual(target?.endpointURL.absoluteString, defaultResolverURL, "Wrong endpoint for \(raw)")
            XCTAssertEqual(target?.bearerToken, defaultResolverKey, "Wrong key for \(raw)")
            XCTAssertNotEqual(target?.bearerToken, ytResolverKey, "YouTube key leaked to \(raw)")
            XCTAssertEqual(target?.isYouTube, false)
        }
    }

    func testUnconfiguredYouTubeResolverDoesNotFallbackToDefaultResolver() {
        let config = IngestConfig(
            discordWebhookURL: mockWebhookURL,
            resolverEndpointURL: defaultResolverURL,
            resolverKey: defaultResolverKey,
            youtubeResolverEndpointURL: "none",
            youtubeResolverKey: ""
        )

        XCTAssertNil(config.resolverTarget(for: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!))
        XCTAssertNil(config.resolverTarget(for: URL(string: "https://youtu.be/dQw4w9WgXcQ")!))

        // Non-YouTube links still route to the default resolver unchanged.
        let xTarget = config.resolverTarget(for: URL(string: "https://x.com/user/status/123")!)
        XCTAssertEqual(xTarget?.endpointURL.absoluteString, defaultResolverURL)
        XCTAssertEqual(xTarget?.bearerToken, defaultResolverKey)
    }

    func testIngestConfigDecodesLegacyJSONWithoutYouTubeFields() throws {
        let legacyJSON = #"{"discordWebhookURL":"http://127.0.0.1:1/mock-webhook","resolverEndpointURL":"https://tydb-resolver.vercel.app/api/resolve","resolverKey":"k1"}"#
        let decoded = try JSONDecoder().decode(IngestConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.resolverEndpointURL, "https://tydb-resolver.vercel.app/api/resolve")
        XCTAssertEqual(decoded.resolverKey, "k1")
        XCTAssertEqual(decoded.youtubeResolverEndpointURL, "")
        XCTAssertEqual(decoded.youtubeResolverKey, "")
    }

    // MARK: - End-to-End ShareQueue Routing (Local Mock Only)

    @MainActor
    func testYouTubeURLsRouteToYouTubeResolverWithBearerHeader() async throws {
        let config = IngestConfig(
            discordWebhookURL: mockWebhookURL,
            resolverEndpointURL: defaultResolverURL,
            resolverKey: defaultResolverKey,
            youtubeResolverEndpointURL: ytResolverURL,
            youtubeResolverKey: ytResolverKey
        )
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ytURLs = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/shorts/abc123XYZ",
            "https://youtu.be/dQw4w9WgXcQ",
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ",
        ]

        let ytURL = ytResolverURL
        let webhookURL = mockWebhookURL

        for raw in ytURLs {
            MockURLProtocol.store.reset { request, _ in
                let url = request.url!
                if url.absoluteString == ytURL {
                    let payload = #"{"media_url":"https://yt-aipc.example.com/api/media?t=tok","ext":"mp4"}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, Data(payload.utf8))
                } else if url.absoluteString == "https://yt-aipc.example.com/api/media?t=tok" {
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "video/mp4"])!, Data("fake-yt-mp4-bytes".utf8))
                } else if url.absoluteString == webhookURL {
                    return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
                }
                XCTFail("Unexpected request to \(url.absoluteString) for \(raw)")
                return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
            }

            let item = queue.enqueueURL(URL(string: raw)!)
            await queue.processItem(id: item.id)

            let processed = queue.items.first(where: { $0.id == item.id })
            XCTAssertEqual(processed?.status, .uploaded, "Expected uploaded for \(raw)")

            let requests = MockURLProtocol.store.requests
            let resolveReq = requests.first { $0.request.url?.absoluteString == ytResolverURL }
            XCTAssertNotNil(resolveReq, "YouTube resolver was not called for \(raw)")
            XCTAssertEqual(resolveReq?.request.value(forHTTPHeaderField: "Authorization"), "Bearer \(ytResolverKey)")
            XCTAssertFalse(
                requests.contains { $0.request.url?.absoluteString == defaultResolverURL },
                "Default resolver must NOT be called for YouTube URL \(raw)"
            )
        }
    }

    @MainActor
    func testYouTubeURLFallsBackToLinkOnlyWhenUnconfigured() async throws {
        let config = IngestConfig(
            discordWebhookURL: mockWebhookURL,
            resolverEndpointURL: defaultResolverURL,
            resolverKey: defaultResolverKey,
            youtubeResolverEndpointURL: "none",
            youtubeResolverKey: ""
        )
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let webhookURL = mockWebhookURL
        MockURLProtocol.store.reset { request, _ in
            let url = request.url!
            if url.absoluteString == webhookURL {
                return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
            }
            XCTFail("Unexpected request to \(url.absoluteString) when YouTube resolver is unconfigured")
            return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }

        let item = queue.enqueueURL(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!)
        await queue.processItem(id: item.id)

        let processed = queue.items.first(where: { $0.id == item.id })
        XCTAssertEqual(processed?.status, .linkOnly)
        XCTAssertEqual(processed?.status.label, "Link only")

        let requests = MockURLProtocol.store.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.request.url?.absoluteString, mockWebhookURL)
        XCTAssertEqual(requests.first?.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    @MainActor
    func testYouTubeURLFallsBackToLinkOnlyWhenResolverUnreachable() async throws {
        let config = IngestConfig(
            discordWebhookURL: mockWebhookURL,
            resolverEndpointURL: defaultResolverURL,
            resolverKey: defaultResolverKey,
            youtubeResolverEndpointURL: ytResolverURL,
            youtubeResolverKey: ytResolverKey
        )
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ytURL = ytResolverURL
        let webhookURL = mockWebhookURL
        MockURLProtocol.store.reset { request, _ in
            let url = request.url!
            if url.absoluteString == ytURL {
                throw URLError(.cannotConnectToHost)
            } else if url.absoluteString == webhookURL {
                return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
            }
            XCTFail("Unexpected request to \(url.absoluteString)")
            return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }

        let item = queue.enqueueURL(URL(string: "https://youtu.be/dQw4w9WgXcQ")!)
        await queue.processItem(id: item.id)

        let processed = queue.items.first(where: { $0.id == item.id })
        XCTAssertEqual(processed?.status, .linkOnly)
        XCTAssertEqual(processed?.status.label, "Link only")

        let requests = MockURLProtocol.store.requests
        XCTAssertTrue(requests.contains { $0.request.url?.absoluteString == ytResolverURL })
        XCTAssertFalse(requests.contains { $0.request.url?.absoluteString == defaultResolverURL })
        XCTAssertTrue(requests.contains { $0.request.url?.absoluteString == mockWebhookURL })
    }

    @MainActor
    func testNonYouTubeURLsRouteToDefaultResolverUnchangedAndNeverReceiveYouTubeKey() async throws {
        let config = IngestConfig(
            discordWebhookURL: mockWebhookURL,
            resolverEndpointURL: defaultResolverURL,
            resolverKey: defaultResolverKey,
            youtubeResolverEndpointURL: ytResolverURL,
            youtubeResolverKey: ytResolverKey
        )
        let (queue, tempDir) = makeQueue(config: config)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let nonYTURLs = [
            "https://x.com/user/status/1234567890",
            "https://twitter.com/user/status/1234567890",
            "https://www.tiktok.com/@creator/video/123456789",
            "https://vm.tiktok.com/ZM8abc123/",
            "https://www.instagram.com/reel/ABC123/",
            "https://example.com/memes/clip",
        ]

        let defaultURL = defaultResolverURL
        let webhookURL = mockWebhookURL

        for raw in nonYTURLs {
            MockURLProtocol.store.reset { request, _ in
                let url = request.url!
                if url.absoluteString == defaultURL {
                    let payload = #"{"media_url":"https://tydb-resolver.vercel.app/api/media?t=tok","ext":"mp4"}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, Data(payload.utf8))
                } else if url.absoluteString == "https://tydb-resolver.vercel.app/api/media?t=tok" {
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "video/mp4"])!, Data("fake-social-mp4-bytes".utf8))
                } else if url.absoluteString == webhookURL {
                    return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
                }
                XCTFail("Unexpected request to \(url.absoluteString) for \(raw)")
                return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
            }

            let item = queue.enqueueURL(URL(string: raw)!)
            await queue.processItem(id: item.id)

            let processed = queue.items.first(where: { $0.id == item.id })
            XCTAssertEqual(processed?.status, .uploaded, "Expected uploaded for \(raw)")

            let requests = MockURLProtocol.store.requests
            let resolveReq = requests.first { $0.request.url?.absoluteString == defaultResolverURL }
            XCTAssertNotNil(resolveReq, "Default resolver was not called for \(raw)")
            XCTAssertEqual(resolveReq?.request.value(forHTTPHeaderField: "Authorization"), "Bearer \(defaultResolverKey)")
            XCTAssertNotEqual(resolveReq?.request.value(forHTTPHeaderField: "Authorization"), "Bearer \(ytResolverKey)")
            XCTAssertFalse(
                requests.contains { $0.request.url?.absoluteString == ytResolverURL },
                "YouTube resolver must NOT be called for non-YouTube URL \(raw)"
            )
        }
    }
}
