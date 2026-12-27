import Foundation
import Observation
import Security
import UniformTypeIdentifiers

public enum ShareConstant {
    public static let appGroupID = "group.com.theoschmit.estudio.tydb"
    public static let keychainService = "com.theoschmit.estudio.tydb.sharequeue"
}

public struct IngestConfig: Codable, Sendable, Equatable {
    public var discordWebhookURL: String = ""
    public var resolverEndpointURL: String = ""
    public var resolverKey: String = ""

    public init(discordWebhookURL: String = "", resolverEndpointURL: String = "", resolverKey: String = "") {
        self.discordWebhookURL = discordWebhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.resolverEndpointURL = resolverEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.resolverKey = resolverKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum CodingKeys: String, CodingKey {
        case discordWebhookURL
        case resolverEndpointURL
        case resolverKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.discordWebhookURL = try c.decodeIfPresent(String.self, forKey: .discordWebhookURL) ?? ""
        self.resolverEndpointURL = try c.decodeIfPresent(String.self, forKey: .resolverEndpointURL) ?? ""
        self.resolverKey = try c.decodeIfPresent(String.self, forKey: .resolverKey) ?? ""
    }

    public var validWebhookURL: URL? {
        // The webhook is baked in at build time (Secrets.generated.swift); stored values are ignored outside DEBUG.
        var raw = BakedSecrets.discordWebhookURL
        #if DEBUG
        if !discordWebhookURL.isEmpty { raw = discordWebhookURL }
        #endif
        guard let url = URL(string: raw) else { return nil }
        #if DEBUG
        if url.scheme == "http", url.host == "127.0.0.1" { return url }   // local mock endpoint for simulator tests
        #endif
        return url.scheme == "https" ? url : nil
    }

    public var validResolverURL: URL? {
        #if DEBUG
        if resolverEndpointURL.lowercased() == "none" { return nil }
        #endif
        let raw = resolverEndpointURL.isEmpty ? BakedSecrets.resolverURL : resolverEndpointURL
        guard !raw.isEmpty, let url = URL(string: raw),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    public var validResolverKey: String? {
        if !resolverKey.isEmpty { return resolverKey }
        guard !BakedSecrets.resolverKey.isEmpty else { return nil }
        if resolverEndpointURL.isEmpty { return BakedSecrets.resolverKey }
        if let bakedHost = URL(string: BakedSecrets.resolverURL)?.host,
           let customHost = URL(string: resolverEndpointURL)?.host,
           bakedHost == customHost {
            return BakedSecrets.resolverKey
        }
        return nil
    }
}

public struct ShareItem: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case mediaFile
        case directMediaURL
        case socialLink
    }

    public enum Status: String, Codable, Sendable {
        case queued
        case downloading
        case uploading
        case waitingForDestination
        case needsResolver
        case uploaded
        case linkOnly
        case failed
        /// The post may or may not have reached Discord; never resent automatically.
        case unconfirmed

        public var label: String {
            switch self {
            case .queued: return "Queued"
            case .downloading: return "Downloading…"
            case .uploading: return "Uploading…"
            case .waitingForDestination: return "Waiting for destination"
            case .needsResolver: return "Needs link resolver"
            case .uploaded: return "Uploaded"
            case .linkOnly: return "Link only"
            case .failed: return "Failed"
            case .unconfirmed: return "Not confirmed"
            }
        }

        public var isCompleted: Bool {
            self == .uploaded || self == .linkOnly
        }
    }

    public var id: UUID
    public var createdAt: Date
    public var kind: Kind
    public var title: String
    public var sourceURL: String?
    public var localFileName: String?
    public var mimeType: String?
    public var status: Status
    public var statusDetail: String?
    /// The plain link has been posted to the channel once; retries may upload media but never post it again.
    public var linkPosted: Bool?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        kind: Kind,
        title: String,
        sourceURL: String? = nil,
        localFileName: String? = nil,
        mimeType: String? = nil,
        status: Status = .queued,
        statusDetail: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
        self.title = title
        self.sourceURL = sourceURL
        self.localFileName = localFileName
        self.mimeType = mimeType
        self.status = status
        self.statusDetail = statusDetail
    }
}

/// What this phone has posted for one share key. Kept apart from the queue, so it outlives Clear Completed.
public struct PostRecord: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case posting
        case posted
        case unknown
    }

    public var state: State
    public var isLink: Bool
    public var messageID: String?
    /// The share's own earlier plain-link message; deleted once the media replacing it is confirmed.
    public var linkMessageID: String?
    /// Sent by a background URLSession, whose result arrives later through its delegate.
    public var background: Bool?
    public var date: Date

    public init(state: State, isLink: Bool, messageID: String? = nil, linkMessageID: String? = nil, background: Bool? = nil, date: Date = Date()) {
        self.state = state
        self.isLink = isLink
        self.messageID = messageID
        self.linkMessageID = linkMessageID
        self.background = background
        self.date = date
    }
}

/// Pluggable destination for ingesting media or links into tyDB.
public protocol IngestDestination: Sendable {
    func ingest(item: ShareItem, localFileURL: URL?) async throws
}

public enum IngestError: LocalizedError, Sendable {
    case missingDestination(String)
    case missingNeedsResolver(String)
    case missingLocalFile
    case fileTooLarge(Int)
    case httpError(Int, String)
    /// The request may have reached Discord (timeout, cancelled, connection lost after sending).
    case unconfirmed(String)
    /// This share already has a post (or one in flight); nothing was sent.
    case alreadyPosted

    public var errorDescription: String? {
        switch self {
        case .missingDestination(let msg): return msg
        case .missingNeedsResolver(let msg): return msg
        case .missingLocalFile: return "Local media file missing from shared container"
        case .fileTooLarge(let bytes): return "File is \(bytes / (1024 * 1024)) MB (exceeds upload limit)"
        case .httpError(let code, let body): return "HTTP \(code): \(body.prefix(120))"
        case .unconfirmed(let msg): return msg
        case .alreadyPosted: return "Already shared"
        }
    }
}

/// Uploads media files as attachments to a watched Discord channel webhook (`server/bot.ts` ingests attachments).
public struct DiscordWebhookDestination: IngestDestination {
    public let webhookURL: URL
    public var maxBytes: Int = 25 * 1024 * 1024
    public var session: URLSession = .shared
    /// Runs just before a post leaves; throwing stops the post.
    public var willSend: (@Sendable () async throws -> Void)?

    public init(webhookURL: URL, maxBytes: Int = 25 * 1024 * 1024, session: URLSession = .shared) {
        self.webhookURL = webhookURL
        self.maxBytes = maxBytes
        self.session = session
    }

    public static func messageContent(for item: ShareItem, sharerName: String? = SharerName.current) -> String {
        let text = sharerName.map { "Shared by \(SharerName.escaped($0)) via tyDB iOS" } ?? "Shared via tyDB iOS"
        return item.sourceURL.map { "\(text) (\($0))" } ?? text
    }

    public func ingest(item: ShareItem, localFileURL: URL?) async throws {
        _ = try await upload(item: item, localFileURL: localFileURL)
    }

    /// `?wait=true` makes Discord answer with the created message, whose id is returned.
    public var postURL: URL {
        var c = URLComponents(url: webhookURL, resolvingAgainstBaseURL: false)!
        c.queryItems = (c.queryItems ?? []).filter { $0.name != "wait" } + [URLQueryItem(name: "wait", value: "true")]
        return c.url!
    }

    /// Maximum attachments Discord accepts in a single webhook message.
    public static let maxAttachmentsPerMessage = 10

    /// Uploads a single file and returns the posted message's id.
    public func upload(item: ShareItem, localFileURL: URL?) async throws -> String? {
        guard let localFileURL, FileManager.default.fileExists(atPath: localFileURL.path) else {
            throw IngestError.missingLocalFile
        }
        return try await upload(item: item, localFiles: [(
            url: localFileURL,
            fileName: localFileURL.lastPathComponent,
            mimeType: item.mimeType ?? ShareQueue.mimeType(for: localFileURL.pathExtension)
        )])
    }

    /// Uploads one or more files, batching into as few webhook messages as fit within Discord's
    /// attachment-count and payload-size limits. Returns the first posted message's id.
    public func upload(item: ShareItem, localFiles: [(url: URL, fileName: String, mimeType: String)]) async throws -> String? {
        guard !localFiles.isEmpty else {
            throw IngestError.missingLocalFile
        }
        var sizedFiles: [(url: URL, fileName: String, mimeType: String, size: Int)] = []
        for file in localFiles {
            guard FileManager.default.fileExists(atPath: file.url.path) else {
                throw IngestError.missingLocalFile
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: file.url.path)
            let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if fileSize > maxBytes {
                throw IngestError.fileTooLarge(fileSize)
            }
            sizedFiles.append((file.url, file.fileName, file.mimeType, fileSize))
        }

        // Partition into batches of <= maxAttachmentsPerMessage and <= maxBytes total.
        var batches: [[(url: URL, fileName: String, mimeType: String)]] = []
        var currentBatch: [(url: URL, fileName: String, mimeType: String)] = []
        var currentBytes = 0
        for file in sizedFiles {
            if !currentBatch.isEmpty && (currentBatch.count >= Self.maxAttachmentsPerMessage || currentBytes + file.size > maxBytes) {
                batches.append(currentBatch)
                currentBatch = []
                currentBytes = 0
            }
            currentBatch.append((file.url, file.fileName, file.mimeType))
            currentBytes += file.size
        }
        if !currentBatch.isEmpty {
            batches.append(currentBatch)
        }

        var firstMessageID: String?
        for (batchIndex, batch) in batches.enumerated() {
            let boundary = "Boundary-\(UUID().uuidString)"
            var request = URLRequest(url: postURL, timeoutInterval: 45)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

            // Stream multipart body to a temp file so large videos don't blow the Share Extension memory limit.
            let multipartURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("tydb-multipart-\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: multipartURL) }

            try Self.writeMultipartBody(
                to: multipartURL,
                boundary: boundary,
                content: Self.messageContent(for: item),
                files: batch
            )
            let messageID = try await send(request, fromFile: multipartURL, invokeWillSend: batchIndex == 0)
            if firstMessageID == nil { firstMessageID = messageID }
        }
        return firstMessageID
    }

    /// Fallback: posts the plain link as a regular webhook message without an attachment.
    @discardableResult
    public func postLink(item: ShareItem) async throws -> String? {
        var request = URLRequest(url: postURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "content": Self.messageContent(for: item),
            "allowed_mentions": ["parse": [String]()]   // a typed name must never ping anyone
        ])
        return try await send(request, fromFile: nil)
    }

    private func send(_ request: URLRequest, fromFile: URL?, invokeWillSend: Bool = true) async throws -> String? {
        if invokeWillSend {
            try await willSend?()
        }
        let respData: Data, resp: URLResponse
        do {
            if let fromFile {
                (respData, resp) = try await session.upload(for: request, fromFile: fromFile)
            } else {
                (respData, resp) = try await session.data(for: request)
            }
        } catch {
            throw Self.definitelyNotSent(error) ? error : IngestError.unconfirmed(error.localizedDescription)
        }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let text = String(data: respData, encoding: .utf8) ?? ""
            throw IngestError.httpError(http.statusCode, text)
        }
        return Self.messageID(in: respData)
    }

    /// Deletes one of this phone's own webhook messages (a share's superseded link post).
    public func deleteMessage(_ id: String) async throws {
        guard !id.isEmpty, id.allSatisfy(\.isASCII), id.allSatisfy(\.isNumber) else { return }
        var c = URLComponents(url: webhookURL, resolvingAgainstBaseURL: false)!
        c.path += "/messages/\(id)"
        c.queryItems = c.queryItems?.filter { $0.name != "wait" }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        var request = URLRequest(url: c.url!, timeoutInterval: 20)
        request.httpMethod = "DELETE"
        let (respData, resp) = try await session.data(for: request)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode), http.statusCode != 404 {
            throw IngestError.httpError(http.statusCode, String(data: respData, encoding: .utf8) ?? "")
        }
    }

    public static func messageID(in data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? String
    }

    /// Errors raised before the request could reach Discord; anything else after sending began is unconfirmed.
    public static func definitelyNotSent(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        guard let e = error as? URLError else { return false }
        let notSent: Set<URLError.Code> = [
            .cannotConnectToHost, .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .badURL,
            .unsupportedURL, .appTransportSecurityRequiresSecureConnection, .internationalRoamingOff,
            .dataNotAllowed, .callIsActive, .fileDoesNotExist, .noPermissionsToReadFile
        ]
        return notSent.contains(e.code)
    }

    public static func writeMultipartBody(
        to destinationURL: URL,
        boundary: String,
        content: String,
        fileName: String,
        mimeType: String,
        fileURL: URL
    ) throws {
        try writeMultipartBody(
            to: destinationURL,
            boundary: boundary,
            content: content,
            files: [(url: fileURL, fileName: fileName, mimeType: mimeType)]
        )
    }

    public static func writeMultipartBody(
        to destinationURL: URL,
        boundary: String,
        content: String,
        files: [(url: URL, fileName: String, mimeType: String)]
    ) throws {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? outHandle.close() }

        if let payloadJSON = try? JSONSerialization.data(withJSONObject: ["content": content, "allowed_mentions": ["parse": [String]()]]) {
            try outHandle.write(contentsOf: Data("--\(boundary)\r\n".utf8))
            try outHandle.write(contentsOf: Data("Content-Disposition: form-data; name=\"payload_json\"\r\n".utf8))
            try outHandle.write(contentsOf: Data("Content-Type: application/json\r\n\r\n".utf8))
            try outHandle.write(contentsOf: payloadJSON)
            try outHandle.write(contentsOf: Data("\r\n".utf8))
        }
        for (index, file) in files.enumerated() {
            let inHandle = try FileHandle(forReadingFrom: file.url)
            defer { try? inHandle.close() }
            try outHandle.write(contentsOf: Data("--\(boundary)\r\n".utf8))
            try outHandle.write(contentsOf: Data("Content-Disposition: form-data; name=\"files[\(index)]\"; filename=\"\(file.fileName)\"\r\n".utf8))
            try outHandle.write(contentsOf: Data("Content-Type: \(file.mimeType)\r\n\r\n".utf8))

            while let chunk = try inHandle.read(upToCount: 65_536), !chunk.isEmpty {
                try outHandle.write(contentsOf: chunk)
            }
            try outHandle.write(contentsOf: Data("\r\n".utf8))
        }
        try outHandle.write(contentsOf: Data("--\(boundary)--\r\n".utf8))
    }

    public static func buildMultipartBody(
        boundary: String,
        content: String,
        fileName: String,
        mimeType: String,
        fileData: Data
    ) -> Data {
        var body = Data()
        let payloadJSON = try? JSONSerialization.data(withJSONObject: ["content": content, "allowed_mentions": ["parse": [String]()]])
        if let payloadJSON {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"payload_json\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: application/json\r\n\r\n".data(using: .utf8)!)
            body.append(payloadJSON)
            body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"files[0]\"; filename=\"\(fileName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        return body
    }
}

/// Sends a page link to the hosted resolver, streams the returned media to a temp file, and uploads it to the Discord webhook.
public struct ResolverEndpointDestination: IngestDestination {
    public let endpointURL: URL
    public let bearerToken: String?
    public let webhookDestination: DiscordWebhookDestination?
    public var resolveTimeout: TimeInterval = 20
    public var downloadTimeout: TimeInterval = 30
    public var session: URLSession = .shared

    public init(
        endpointURL: URL,
        bearerToken: String? = nil,
        webhookDestination: DiscordWebhookDestination? = nil,
        resolveTimeout: TimeInterval = 20,
        downloadTimeout: TimeInterval = 30,
        session: URLSession = .shared
    ) {
        self.endpointURL = endpointURL
        self.bearerToken = bearerToken
        self.webhookDestination = webhookDestination
        self.resolveTimeout = resolveTimeout
        self.downloadTimeout = downloadTimeout
        self.session = session
    }

    public func makeResolveRequest(for sourceURL: String) throws -> URLRequest {
        var request = URLRequest(url: endpointURL, timeoutInterval: resolveTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "url": sourceURL,
            "file_url": sourceURL,
            "source": "ios-share"
        ])
        return request
    }

    public func ingest(item: ShareItem, localFileURL: URL?) async throws {
        _ = try await upload(item: item)
    }

    private struct ResolvedEntry {
        let url: URL
        let ext: String?
        let filesize: Int?
    }

    private static func parseResolvedEntries(from json: [String: Any]) -> [ResolvedEntry] {
        if let mediaList = json["media"] as? [[String: Any]], !mediaList.isEmpty {
            let parsed: [ResolvedEntry] = mediaList.compactMap { entry in
                guard let urlString = (entry["media_url"] as? String) ?? (entry["file_url"] as? String),
                      let url = URL(string: urlString) else { return nil }
                return ResolvedEntry(
                    url: url,
                    ext: entry["ext"] as? String,
                    filesize: (entry["filesize"] as? NSNumber)?.intValue
                )
            }
            if !parsed.isEmpty { return parsed }
        }
        guard let urlString = (json["media_url"] as? String) ?? (json["file_url"] as? String),
              let url = URL(string: urlString) else {
            return []
        }
        return [ResolvedEntry(
            url: url,
            ext: json["ext"] as? String,
            filesize: (json["filesize"] as? NSNumber)?.intValue
        )]
    }

    /// Resolves and uploads the media (single or multi-video); returns the posted message's id.
    public func upload(item: ShareItem) async throws -> String? {
        guard let sourceURL = item.sourceURL else {
            throw IngestError.missingNeedsResolver("Missing URL to resolve")
        }
        let request = try makeResolveRequest(for: sourceURL)
        let (data, resp) = try await session.data(for: request)
        guard let http = resp as? HTTPURLResponse else {
            throw IngestError.missingNeedsResolver("Invalid resolver response")
        }
        if !(200...299).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw IngestError.httpError(http.statusCode, text)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IngestError.missingNeedsResolver("Resolver returned no media URL")
        }
        let entries = Self.parseResolvedEntries(from: json)
        guard !entries.isEmpty else {
            throw IngestError.missingNeedsResolver("Resolver returned no media URL")
        }

        guard let webhookDestination else { return nil }

        var tempFiles: [(url: URL, fileName: String, mimeType: String)] = []
        defer {
            for file in tempFiles {
                try? FileManager.default.removeItem(at: file.url)
            }
        }

        let isMulti = entries.count > 1
        var lastError: Error?
        for (index, entry) in entries.enumerated() {
            do {
                if let reportedSize = entry.filesize, reportedSize > webhookDestination.maxBytes {
                    throw IngestError.fileTooLarge(reportedSize)
                }

                // Stream media directly to a temp file on disk to stay well within Share Extension memory limits.
                let downloadedURL: URL
                let fileResp: URLResponse
                if session === URLSession.shared {
                    let dlConfig = URLSessionConfiguration.ephemeral
                    dlConfig.timeoutIntervalForRequest = resolveTimeout
                    dlConfig.timeoutIntervalForResource = downloadTimeout
                    let dlSession = URLSession(configuration: dlConfig)
                    defer { dlSession.finishTasksAndInvalidate() }
                    (downloadedURL, fileResp) = try await dlSession.download(from: entry.url)
                } else {
                    (downloadedURL, fileResp) = try await session.download(from: entry.url)
                }
                defer { try? FileManager.default.removeItem(at: downloadedURL) }

                if let fileHTTP = fileResp as? HTTPURLResponse, !(200...299).contains(fileHTTP.statusCode) {
                    throw IngestError.httpError(fileHTTP.statusCode, "Media download failed")
                }
                let attrs = try FileManager.default.attributesOfItem(atPath: downloadedURL.path)
                let actualSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
                if actualSize == 0 {
                    throw IngestError.missingNeedsResolver("Downloaded media was empty")
                }
                if actualSize > webhookDestination.maxBytes {
                    throw IngestError.fileTooLarge(actualSize)
                }

                let rawExt = entry.ext?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let ext: String
                if let rawExt, !rawExt.isEmpty, rawExt.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    ext = rawExt
                } else {
                    ext = ShareQueue.fileExtension(for: entry.url, mimeType: fileResp.mimeType)
                }
                let fileName = isMulti
                    ? "resolved-\(item.id.uuidString)-\(index + 1).\(ext)"
                    : "resolved-\(item.id.uuidString).\(ext)"
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try? FileManager.default.removeItem(at: tempURL)
                }
                try FileManager.default.moveItem(at: downloadedURL, to: tempURL)
                let mime = fileResp.mimeType ?? ShareQueue.mimeType(for: ext)
                tempFiles.append((url: tempURL, fileName: fileName, mimeType: mime))
            } catch {
                if !isMulti || error is CancellationError {
                    throw error
                }
                lastError = error
            }
        }

        if tempFiles.isEmpty {
            throw lastError ?? IngestError.missingNeedsResolver("Resolver returned no downloadable media")
        }

        var uploadItem = item
        uploadItem.mimeType = tempFiles[0].mimeType
        return try await webhookDestination.upload(item: uploadItem, localFiles: tempFiles)
    }
}

@MainActor
@Observable
public final class ShareQueue {
    public static let shared = ShareQueue()

    public private(set) var items: [ShareItem] = []
    public var config: IngestConfig = IngestConfig()
    public let containerURL: URL
    private let useSharedKeychain: Bool

    /// Optional custom destination override for testing.
    public var customDestination: IngestDestination?
    /// URLSession used for resolver and webhook requests (injectable for unit tests).
    public var urlSession: URLSession = .shared

    private var queueFileURL: URL { containerURL.appendingPathComponent("queue.json") }
    private var configFileURL: URL { containerURL.appendingPathComponent("config.json") }
    private var postedFileURL: URL { containerURL.appendingPathComponent("posted.json") }
    public var mediaDirectoryURL: URL { containerURL.appendingPathComponent("media", isDirectory: true) }

    @ObservationIgnored private var isProcessing = false
    /// Keys this process claimed for a post still in flight.
    @ObservationIgnored private var claimedKeys: Set<String> = []
    /// Background upload sessions (injectable for unit tests).
    @ObservationIgnored public var backgroundConfiguration: (String) -> URLSessionConfiguration = {
        URLSessionConfiguration.background(withIdentifier: $0)
    }
    public nonisolated static let backgroundSessionPrefix = "com.theoschmit.estudio.tydb.bg."
    /// A background upload not heard from within this long is treated as unknown.
    public nonisolated static let backgroundUploadLimit: TimeInterval = 3600

    public init(containerURL: URL? = nil) {
        if let containerURL {
            self.containerURL = containerURL
            self.useSharedKeychain = false
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ShareConstant.appGroupID) {
            self.containerURL = groupURL
            self.useSharedKeychain = true
        } else {
            self.containerURL = URL.documentsDirectory.appendingPathComponent("tydb-share", isDirectory: true)
            self.useSharedKeychain = true
        }
        try? FileManager.default.createDirectory(at: self.mediaDirectoryURL, withIntermediateDirectories: true)
        reload()
        settleInterruptedPosts()
    }

    public func reload() {
        if let data = (try? Data(contentsOf: configFileURL)) ?? (useSharedKeychain ? Self.keychainRead(account: "config") : nil),
           let decoded = try? JSONDecoder().decode(IngestConfig.self, from: data) {
            config = decoded
        }
        var loaded: [ShareItem] = []
        if let data = try? Data(contentsOf: queueFileURL),
           let decoded = try? JSONDecoder().decode([ShareItem].self, from: data) {
            loaded = decoded
        }
        if useSharedKeychain,
           let kcData = Self.keychainRead(account: "queue"),
           let kcItems = try? JSONDecoder().decode([ShareItem].self, from: kcData) {
            var map = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
            for item in kcItems { map[item.id] = item }
            loaded = map.values.sorted { $0.createdAt > $1.createdAt }
        }
        items = loaded
    }

    public func saveConfig(_ newConfig: IngestConfig) {
        config = newConfig
        if let data = try? JSONEncoder().encode(newConfig) {
            try? data.write(to: configFileURL, options: .atomic)
            if useSharedKeychain { Self.keychainWrite(data, account: "config") }
        }
    }

    private func saveQueue() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: queueFileURL, options: .atomic)
            if useSharedKeychain { Self.keychainWrite(data, account: "queue") }
        }
    }

    private static func keychainWrite(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ShareConstant.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func keychainRead(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ShareConstant.keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &ref)
        return status == errSecSuccess ? (ref as? Data) : nil
    }

    public var activeItems: [ShareItem] {
        items.filter { !$0.status.isCompleted }
    }

    public var completedItems: [ShareItem] {
        items
            .filter { $0.status.isCompleted }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public var pendingCount: Int {
        activeItems.count
    }

    public var hasFailedItems: Bool {
        items.contains { $0.status == .failed }
    }

    @discardableResult
    public func enqueueFile(at sourceFileURL: URL, title: String? = nil, mimeType: String? = nil, sourceURL: String? = nil) throws -> ShareItem {
        try FileManager.default.createDirectory(at: mediaDirectoryURL, withIntermediateDirectories: true)
        let id = UUID()
        let ext = sourceFileURL.pathExtension.isEmpty ? "bin" : sourceFileURL.pathExtension.lowercased()
        let safeBase = (title ?? sourceFileURL.deletingPathExtension().lastPathComponent)
            .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            .prefix(40)
        let fileName = "\(id.uuidString.prefix(8))-\(safeBase.isEmpty ? "media" : String(safeBase)).\(ext)"
        let destURL = mediaDirectoryURL.appendingPathComponent(fileName)

        let accessed = sourceFileURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceFileURL.stopAccessingSecurityScopedResource() } }

        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceFileURL, to: destURL)
        if useSharedKeychain, let data = try? Data(contentsOf: destURL), data.count <= 2 * 1024 * 1024 {
            Self.keychainWrite(data, account: "file-\(fileName)")
        }

        let item = ShareItem(
            id: id,
            kind: .mediaFile,
            title: title ?? sourceFileURL.lastPathComponent,
            sourceURL: sourceURL,
            localFileName: fileName,
            mimeType: mimeType ?? Self.mimeType(for: ext),
            status: .queued,
            statusDetail: "Saved in shared queue"
        )
        reload()
        items.removeAll { $0.id == id }
        items.insert(item, at: 0)
        saveQueue()
        return item
    }

    @discardableResult
    public func enqueueData(_ data: Data, fileName: String, mimeType: String? = nil, sourceURL: String? = nil) throws -> ShareItem {
        try FileManager.default.createDirectory(at: mediaDirectoryURL, withIntermediateDirectories: true)
        let id = UUID()
        let storedName = "\(id.uuidString.prefix(8))-\(fileName)"
        let destURL = mediaDirectoryURL.appendingPathComponent(storedName)
        try data.write(to: destURL, options: .atomic)
        if useSharedKeychain, data.count <= 2 * 1024 * 1024 {
            Self.keychainWrite(data, account: "file-\(storedName)")
        }

        let ext = (fileName as NSString).pathExtension
        let item = ShareItem(
            id: id,
            kind: .mediaFile,
            title: fileName,
            sourceURL: sourceURL,
            localFileName: storedName,
            mimeType: mimeType ?? Self.mimeType(for: ext),
            status: .queued,
            statusDetail: "Saved in shared queue"
        )
        reload()
        items.removeAll { $0.id == id }
        items.insert(item, at: 0)
        saveQueue()
        return item
    }

    @discardableResult
    public func enqueueURL(_ url: URL) -> ShareItem {
        reload()
        let key = Self.shareKey(url.absoluteString)
        let record = postRecords()[key]
        // One item per share key: the same post shared again (other share parameters, or as both link and text) reuses it.
        if let existing = items.first(where: { Self.shareKey(for: $0) == key }) {
            if let record, record.state == .posted {
                updateItem(existing.id, status: record.isLink ? .linkOnly : .uploaded, detail: Self.alreadySharedDetail)
            } else if existing.status == .failed {
                updateItem(existing.id, status: .queued, detail: "Queued link")
            }
            return items.first { $0.id == existing.id } ?? existing
        }
        let isDirect = Self.looksLikeDirectMediaURL(url)
        let ownSite = Self.isTyDBLink(url.absoluteString)
        var status: ShareItem.Status = ownSite ? .uploaded : .queued
        var detail = ownSite ? Self.ownSiteDetail : isDirect ? "Queued direct media download" : "Queued link"
        if !ownSite, let record {   // posted from this phone before, e.g. ahead of Clear Completed
            status = record.state == .posted ? (record.isLink ? .linkOnly : .uploaded) : .unconfirmed
            detail = record.state == .posted ? Self.alreadySharedDetail : Self.unconfirmedDetail
        }
        let item = ShareItem(
            kind: isDirect ? .directMediaURL : .socialLink,
            title: url.host.map { "\($0)\(url.path)" } ?? url.absoluteString,
            sourceURL: url.absoluteString,
            status: status,
            statusDetail: detail
        )
        items.insert(item, at: 0)
        saveQueue()
        return item
    }

    public func updateItem(_ id: UUID, status: ShareItem.Status, detail: String? = nil, localFileName: String? = nil, mimeType: String? = nil, kind: ShareItem.Kind? = nil) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = status
        items[idx].statusDetail = detail
        if let localFileName { items[idx].localFileName = localFileName }
        if let mimeType { items[idx].mimeType = mimeType }
        if let kind { items[idx].kind = kind }
        saveQueue()
    }

    public func remove(id: UUID) {
        if let item = items.first(where: { $0.id == id }), let fileName = item.localFileName {
            try? FileManager.default.removeItem(at: mediaDirectoryURL.appendingPathComponent(fileName))
        }
        items.removeAll { $0.id == id }
        saveQueue()
    }

    public func clearCompleted() {
        for item in items where item.status == .uploaded || item.status == .linkOnly {
            if let fileName = item.localFileName {
                try? FileManager.default.removeItem(at: mediaDirectoryURL.appendingPathComponent(fileName))
            }
        }
        items.removeAll { $0.status == .uploaded || $0.status == .linkOnly }
        saveQueue()
    }

    public func processPending(retryLinkOnly: Bool = false) async {
        guard !isProcessing else { return }   // two runs at once would post an item twice
        isProcessing = true
        defer { isProcessing = false }
        reload()
        for item in items where Self.isTyDBLink(item.sourceURL) && item.status != .uploaded {
            updateItem(item.id, status: .uploaded, detail: Self.ownSiteDetail)
        }
        for key in postRecords().keys {
            await deleteSupersededLink(key)
        }
        for item in items where item.status != .uploaded
            && (retryLinkOnly || item.status != .linkOnly)
            && item.status != .uploading
            && item.status != .downloading
            && item.status != .unconfirmed {
            await processItem(id: item.id, retryLinkOnly: retryLinkOnly)
        }
    }

    /// The person checked Discord and the post isn't there: send it once more.
    public func sendAgain(id: UUID) async {
        reload()
        guard let item = items.first(where: { $0.id == id }), item.status == .unconfirmed else { return }
        releaseClaim(Self.shareKey(for: item))
        updateItem(id, status: item.linkPosted == true ? .linkOnly : .queued, detail: "Sending again…")
        await processItem(id: id, retryLinkOnly: true)
    }

    public func processItem(id: UUID, retryLinkOnly: Bool = false) async {
        reload()
        guard var item = items.first(where: { $0.id == id }) else { return }
        if Self.isTyDBLink(item.sourceURL) {
            updateItem(id, status: .uploaded, detail: Self.ownSiteDetail)
            return
        }
        // Uploaded, or owned by an upload in flight (possibly the background session): never send it again.
        guard item.status != .uploaded, item.status != .uploading, item.status != .unconfirmed else { return }
        if item.status == .linkOnly, item.linkPosted != true { markLinkPosted(id) }   // queued before the flag existed
        if item.status == .linkOnly {
            // Media can only replace the link by deleting the link's message, which needs its saved id.
            guard retryLinkOnly, let record = postRecord(for: item), record.state == .posted, record.isLink,
                  record.messageID != nil else { return }
        }

        // Step 1: If this item has no local file yet, inspect/download if it's a direct media URL.
        if item.localFileName == nil, let source = item.sourceURL, let url = URL(string: source) {
            let shouldAttemptDownload = item.kind == .directMediaURL || Self.looksLikeDirectMediaURL(url)
            if shouldAttemptDownload {
                updateItem(id, status: .downloading, detail: "Downloading media…")
                do {
                    let (fileName, mime) = try await downloadMedia(from: url, itemID: id)
                    updateItem(id, status: .queued, detail: "Downloaded to shared queue", localFileName: fileName, mimeType: mime, kind: .directMediaURL)
                } catch {
                    if Task.isCancelled { return park(id) }
                    if customDestination == nil, config.validWebhookURL != nil {
                        await postLinkOnce(id: id, detail: "Posted link (no media imported)")
                        return
                    }
                    updateItem(id, status: .failed, detail: "Download failed: \(error.localizedDescription)")
                    return
                }
            } else if customDestination == nil && config.validResolverURL == nil {
                // Probe Content-Type with a lightweight HEAD request in case a bare URL serves direct media.
                if let (fileName, mime) = try? await probeAndDownloadIfDirectMedia(from: url, itemID: id) {
                    updateItem(id, status: .queued, detail: "Downloaded media from URL", localFileName: fileName, mimeType: mime, kind: .directMediaURL)
                }
            }
        }

        reload()
        guard let refreshed = items.first(where: { $0.id == id }) else { return }
        item = refreshed

        var localFileURL = item.localFileName.map { mediaDirectoryURL.appendingPathComponent($0) }
        if let fileName = item.localFileName, let url = localFileURL, !FileManager.default.fileExists(atPath: url.path),
           useSharedKeychain, let kcData = Self.keychainRead(account: "file-\(fileName)") {
            try? kcData.write(to: url, options: .atomic)
            localFileURL = url
        }

        // Step 2: Route to pluggable destination.
        if let customDestination {
            updateItem(id, status: .uploading, detail: "Uploading…")
            do {
                try await customDestination.ingest(item: item, localFileURL: localFileURL)
                updateItem(id, status: .uploaded, detail: "Added to tyDB")
            } catch {
                updateItem(id, status: .failed, detail: error.localizedDescription)
            }
            return
        }

        guard config.validWebhookURL != nil else {
            updateItem(
                id,
                status: .waitingForDestination,
                detail: "Saved in queue; no ingest destination."
            )
            return
        }

        if item.localFileName != nil {
            updateItem(id, status: .uploading, detail: "Uploading to Discord webhook…")
            switch await post(id, link: false, { [item] in try await $0.upload(item: item, localFileURL: localFileURL) }) {
            case .posted: updateItem(id, status: .uploaded, detail: "Uploaded to tyDB Discord channel")
            case .unconfirmed: markUnconfirmed(id)
            case .blocked: showRecorded(id)
            case .failed(let error):
                if case .fileTooLarge? = error as? IngestError, item.sourceURL != nil {
                    await postLinkOnce(id: id, detail: "Posted link — file exceeded upload limit (no media imported)")
                } else if Task.isCancelled {
                    park(id)   // share sheet closed: its background upload may own the item now
                } else {
                    updateItem(id, status: .failed, detail: error.localizedDescription)
                }
            }
            return
        }

        // Social / page link without local media bytes: try resolver first, fall back to plain link on any failure.
        // Every link (YouTube included) goes to the one hosted resolver; it decides how to fetch the media.
        if let resolverURL = config.validResolverURL {
            updateItem(id, status: .downloading, detail: "Resolving media…")
            let (key, session) = (config.validResolverKey, urlSession)
            let outcome = await post(id, link: false, { [item] webhookDest in
                try await ResolverEndpointDestination(
                    endpointURL: resolverURL,
                    bearerToken: key,
                    webhookDestination: webhookDest,
                    session: session
                ).upload(item: item)
            })
            switch outcome {
            case .posted: return updateItem(id, status: .uploaded, detail: "Resolved & uploaded to tyDB")
            case .unconfirmed: return markUnconfirmed(id)   // Discord may have the media: no link on top of it
            case .blocked: return showRecorded(id)
            case .failed:
                // Nothing was posted: fall back to the plain link when resolving, downloading, or uploading fails.
                if Task.isCancelled { return park(id) }
            }
        }

        await postLinkOnce(id: id, detail: "Posted link (no media imported)")
    }

    /// Posts the plain link unless it was posted before; a retry that still can't import media just stays link-only.
    private func postLinkOnce(id: UUID, detail: String) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if item.linkPosted == true {
            updateItem(id, status: .linkOnly, detail: "Link already posted (no media imported)")
            return
        }
        updateItem(id, status: .uploading, detail: "Sharing link to tyDB…")
        switch await post(id, link: true, { [item] in try await $0.postLink(item: item) }) {
        case .posted:
            markLinkPosted(id)
            updateItem(id, status: .linkOnly, detail: detail)
        case .unconfirmed: markUnconfirmed(id)
        case .blocked: showRecorded(id)
        case .failed(let error):
            if Task.isCancelled { park(id) } else { updateItem(id, status: .failed, detail: error.localizedDescription) }
        }
    }

    // MARK: - One message per share

    public nonisolated static let alreadySharedDetail = "Already shared"
    public nonisolated static let unconfirmedDetail = "May have reached Discord. Check the channel, then Send again if it's missing."

    /// Every post this phone made in the last 30 days, by share key. The extension shares it through the Keychain.
    public func postRecords() -> [String: PostRecord] {
        let data = (useSharedKeychain ? Self.keychainRead(account: "posted") : nil) ?? (try? Data(contentsOf: postedFileURL))
        let all = data.flatMap { try? JSONDecoder().decode([String: PostRecord].self, from: $0) } ?? [:]
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        return all.filter { $0.value.date > cutoff }
    }

    public func postRecord(for item: ShareItem) -> PostRecord? {
        postRecords()[Self.shareKey(for: item)]
    }

    private func setRecord(_ key: String, _ record: PostRecord?) {
        var all = postRecords()
        all[key] = record
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: postedFileURL, options: .atomic)
            if useSharedKeychain { Self.keychainWrite(data, account: "posted") }
        }
    }

    /// Claims a key just before its post leaves. Only media may follow a confirmed link post whose id was saved.
    private func claim(_ key: String, link: Bool, background: Bool = false) throws {
        try Task.checkCancellation()
        var linkID: String?
        if let before = postRecords()[key] {
            guard before.state == .posted, before.isLink, !link, let id = before.messageID else { throw IngestError.alreadyPosted }
            linkID = id
        }
        setRecord(key, PostRecord(state: .posting, isLink: link, linkMessageID: linkID, background: background ? true : nil))
    }

    private func claimForSend(_ key: String, link: Bool) throws {
        try claim(key, link: link)
        claimedKeys.insert(key)
    }

    /// Undoes a claim whose post definitely didn't go out, or that the person chose to send again.
    private func releaseClaim(_ key: String) {
        guard let record = postRecords()[key], record.state != .posted else { return }
        setRecord(key, record.linkMessageID.map { PostRecord(state: .posted, isLink: true, messageID: $0, date: record.date) })
    }

    private func confirm(_ key: String, messageID: String?) async {
        guard var record = postRecords()[key] else { return }
        record.state = .posted
        record.messageID = messageID
        record.background = nil
        record.date = Date()
        setRecord(key, record)
        await deleteSupersededLink(key)
    }

    /// Once a share's media is confirmed, its own earlier link message goes. A failed delete is tried again later.
    private func deleteSupersededLink(_ key: String) async {
        guard let record = postRecords()[key], record.state == .posted, !record.isLink,
              let linkID = record.linkMessageID, let webhookURL = config.validWebhookURL else { return }
        do {
            try await DiscordWebhookDestination(webhookURL: webhookURL, session: urlSession).deleteMessage(linkID)
        } catch {
            return
        }
        if var now = postRecords()[key], now.linkMessageID == linkID {
            now.linkMessageID = nil
            setRecord(key, now)
        }
    }

    private enum PostOutcome {
        case posted
        case unconfirmed
        case blocked
        case failed(Error)
    }

    /// Every webhook post goes through here: claimed right before it leaves, then recorded with its message id.
    private func post(_ id: UUID, link: Bool, _ send: (DiscordWebhookDestination) async throws -> String?) async -> PostOutcome {
        guard let item = items.first(where: { $0.id == id }), let webhookURL = config.validWebhookURL else {
            return .failed(IngestError.missingDestination("No ingest destination"))
        }
        let key = Self.shareKey(for: item)
        var dest = DiscordWebhookDestination(webhookURL: webhookURL, session: urlSession)
        dest.willSend = { [weak self] in try await self?.claimForSend(key, link: link) }
        do {
            let messageID = try await send(dest)
            claimedKeys.remove(key)
            await confirm(key, messageID: messageID)
            return .posted
        } catch IngestError.unconfirmed(_) {
            claimedKeys.remove(key)
            if var record = postRecords()[key] {
                record.state = .unknown
                setRecord(key, record)
            }
            return .unconfirmed
        } catch IngestError.alreadyPosted {
            return .blocked
        } catch {
            if claimedKeys.remove(key) != nil { releaseClaim(key) }
            return .failed(error)
        }
    }

    private func markUnconfirmed(_ id: UUID) {
        updateItem(id, status: .unconfirmed, detail: Self.unconfirmedDetail)
    }

    /// A post was refused because this share already has one: show what that one is.
    private func showRecorded(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        switch postRecord(for: item) {
        case let record? where record.state == .posted:
            updateItem(id, status: record.isLink ? .linkOnly : .uploaded, detail: Self.alreadySharedDetail)
        case let record? where record.state == .unknown: markUnconfirmed(id)
        case .some: updateItem(id, status: .uploading, detail: "Already sending…")
        case nil: updateItem(id, status: .queued, detail: "Queued")
        }
    }

    /// The share sheet closed before this item's post left: hand it back unless a background upload took it.
    private func park(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), postRecord(for: item)?.state != .posting else { return }
        updateItem(id, status: item.linkPosted == true ? .linkOnly : .queued, detail: "Queued")
    }

    /// A post left "posting" by a process that died is unknown now; background ones get their session's time limit.
    private func settleInterruptedPosts() {
        let stale = Date().addingTimeInterval(-Self.backgroundUploadLimit)
        for (key, var record) in postRecords() where record.state == .posting && (record.background != true || record.date < stale) {
            record.state = .unknown
            setRecord(key, record)
        }
        let records = postRecords()
        for item in items where item.status == .uploading || item.status == .downloading {
            guard let record = records[Self.shareKey(for: item)] else { continue }
            if record.state == .unknown {
                markUnconfirmed(item.id)
            } else if record.state == .posted {
                updateItem(item.id, status: record.isLink ? .linkOnly : .uploaded, detail: Self.alreadySharedDetail)
            }
        }
    }

    private func markLinkPosted(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].linkPosted = true
        saveQueue()
    }

    /// Hands off a pending webhook upload to a background URLSession shared across the App Group
    /// so iOS continues the upload even if the Share Extension closes before completion.
    public func scheduleBackgroundWebhookUploadIfPossible(for id: UUID) {
        reload()
        guard let item = items.first(where: { $0.id == id }),
              item.status != .uploaded, item.status != .unconfirmed,
              let fileName = item.localFileName,
              let webhookURL = config.validWebhookURL else { return }
        let localURL = mediaDirectoryURL.appendingPathComponent(fileName)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: localURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.intValue,
              fileSize <= 25 * 1024 * 1024 else { return }

        let boundary = "Boundary-\(UUID().uuidString)"
        let bodyFileURL = mediaDirectoryURL.appendingPathComponent("bg-\(id.uuidString).multipart")
        do {
            try DiscordWebhookDestination.writeMultipartBody(
                to: bodyFileURL,
                boundary: boundary,
                content: DiscordWebhookDestination.messageContent(for: item),
                fileName: fileName,
                mimeType: item.mimeType ?? Self.mimeType(for: localURL.pathExtension),
                fileURL: localURL
            )
        } catch {
            return
        }
        // Claimed first: an upload the foreground already started (Discord may have it) is never sent a second time.
        let key = Self.shareKey(for: item)
        guard (try? claim(key, link: false, background: true)) != nil else {
            try? FileManager.default.removeItem(at: bodyFileURL)
            return
        }

        var request = URLRequest(url: DiscordWebhookDestination(webhookURL: webhookURL).postURL)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let session = backgroundSession(identifier: Self.backgroundSessionPrefix + id.uuidString)
        let task = session.uploadTask(with: request, fromFile: bodyFileURL)
        task.taskDescription = "\(id.uuidString) \(key)"
        task.resume()
        // The background session posts the file; mark it so the app's normal processing never uploads it again.
        updateItem(id, status: .uploading, detail: "Uploading in background…")
    }

    private func backgroundSession(identifier: String, completion: (() -> Void)? = nil) -> URLSession {
        let bgConfig = backgroundConfiguration(identifier)
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ShareConstant.appGroupID) != nil {
            bgConfig.sharedContainerIdentifier = ShareConstant.appGroupID
        }
        bgConfig.isDiscretionary = false
        bgConfig.timeoutIntervalForResource = Self.backgroundUploadLimit
        return URLSession(configuration: bgConfig, delegate: ShareUploadDelegate(queue: self, completion: completion), delegateQueue: nil)
    }

    /// The system relaunched the app for a share's background upload: hear its result.
    public func reconnectBackgroundUpload(identifier: String, completion: @escaping () -> Void) {
        _ = backgroundSession(identifier: identifier, completion: completion)
    }

    /// A background upload's result, recorded like a foreground post so the app never sends it again.
    func backgroundUploadFinished(_ description: String?, status: Int?, body: Data, error: Error?) async {
        guard let parts = description?.split(separator: " ", maxSplits: 1), parts.count == 2,
              let id = UUID(uuidString: String(parts[0])) else { return }
        let key = String(parts[1])
        reload()
        try? FileManager.default.removeItem(at: mediaDirectoryURL.appendingPathComponent("bg-\(id.uuidString).multipart"))
        if error == nil, let status, (200...299).contains(status) {
            updateItem(id, status: .uploaded, detail: "Uploaded to tyDB Discord channel")
            await confirm(key, messageID: DiscordWebhookDestination.messageID(in: body))
        } else if let error, !DiscordWebhookDestination.definitelyNotSent(error) {
            if var record = postRecords()[key], record.state == .posting {
                record.state = .unknown
                setRecord(key, record)
            }
            markUnconfirmed(id)
        } else {
            releaseClaim(key)
            updateItem(id, status: .failed, detail: error?.localizedDescription ?? "HTTP \(status ?? 0)")
        }
    }

    private func downloadMedia(from url: URL, itemID: UUID) async throws -> (String, String) {
        let dlConfig = URLSessionConfiguration.ephemeral
        dlConfig.timeoutIntervalForRequest = 20
        dlConfig.timeoutIntervalForResource = 30
        let dlSession = URLSession(configuration: dlConfig)
        defer { dlSession.finishTasksAndInvalidate() }

        let (tempURL, resp) = try await dlSession.download(from: url)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw IngestError.httpError(http.statusCode, "Download failed")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        if fileSize > 25 * 1024 * 1024 {
            throw IngestError.fileTooLarge(fileSize)
        }
        let ext = Self.fileExtension(for: url, mimeType: resp.mimeType)
        let mime = resp.mimeType ?? Self.mimeType(for: ext)
        let fileName = "\(itemID.uuidString.prefix(8))-download.\(ext)"
        let destURL = mediaDirectoryURL.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try? FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destURL)
        if useSharedKeychain, fileSize <= 2 * 1024 * 1024, let data = try? Data(contentsOf: destURL) {
            Self.keychainWrite(data, account: "file-\(fileName)")
        }
        return (fileName, mime)
    }

    private func probeAndDownloadIfDirectMedia(from url: URL, itemID: UUID) async throws -> (String, String)? {
        var headReq = URLRequest(url: url, timeoutInterval: 8)
        headReq.httpMethod = "HEAD"
        let (_, resp) = try await URLSession.shared.data(for: headReq)
        guard let mime = resp.mimeType?.lowercased(),
              mime.hasPrefix("image/") || mime.hasPrefix("video/") || mime.hasPrefix("audio/") else {
            return nil
        }
        return try await downloadMedia(from: url, itemID: itemID)
    }

    // MARK: - Helpers

    public nonisolated static let ownSiteDetail = "Already on tyDB"

    /// Links to tyDB's own site are already in the archive: never resolve or repost them.
    public nonisolated static func isTyDBLink(_ raw: String?) -> Bool {
        TyDBSite.isOwn(raw.flatMap(URL.init(string:))?.host)
    }

    public nonisolated static func shareKey(for item: ShareItem) -> String {
        item.sourceURL.map(shareKey) ?? "item:\(item.id.uuidString)"
    }

    /// One key per post: a tweet, reel, YouTube video or TikTok however it was shared; any other page is its URL
    /// minus parameters that only say who shared it and how.
    public nonisolated static func shareKey(_ raw: String) -> String {
        guard var c = URLComponents(string: raw), let rawHost = c.host?.lowercased() else { return raw }
        var host = rawHost
        for prefix in ["www.", "m.", "mobile."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        let parts = c.path.split(separator: "/").map(String.init)
        func after(_ marker: String) -> String? {
            parts.firstIndex(of: marker).flatMap { $0 + 1 < parts.count ? parts[$0 + 1] : nil }
        }
        let onX = ["x.com", "twitter.com", "fxtwitter.com", "vxtwitter.com", "fixupx.com"].contains(host)
        if onX, let statusIdx = parts.firstIndex(of: "status"), statusIdx + 1 < parts.count {
            let id = parts[statusIdx + 1]
            if !id.isEmpty, id.allSatisfy(\.isNumber) {
                // Keep /video/N or /photo/N distinct so sharing video 1 then video 2 of the same tweet isn't collapsed.
                if statusIdx + 3 < parts.count {
                    let mediaKind = parts[statusIdx + 2].lowercased()
                    let mediaIdx = parts[statusIdx + 3]
                    if (mediaKind == "video" || mediaKind == "photo"), !mediaIdx.isEmpty, mediaIdx.allSatisfy(\.isNumber) {
                        return "x:\(id):\(mediaKind):\(mediaIdx)"
                    }
                }
                return "x:\(id)"
            }
        }
        if host == "instagram.com", let code = after("p") ?? after("reel") ?? after("reels") ?? after("tv") {
            return "instagram:\(code)"
        }
        if host == "youtube.com" {
            if c.path == "/watch", let v = c.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty { return "youtube:\(v)" }
            if let id = after("shorts") ?? after("embed") ?? after("live") { return "youtube:\(id)" }
        }
        if host == "youtu.be", let id = parts.first { return "youtube:\(id)" }
        if host == "tiktok.com", let id = after("video") ?? after("photo"), !id.isEmpty, id.allSatisfy(\.isNumber) {
            return "tiktok:\(id)"
        }
        c.scheme = c.scheme?.lowercased()
        c.host = rawHost
        c.queryItems = c.queryItems?.filter { !isTrackingParameter($0.name, onX: onX) }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.string ?? raw
    }

    private nonisolated static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "mc_cid", "mc_eid", "igsh", "igshid",
        "si", "ref", "ref_src", "ref_url", "share_id", "rdt", "_branch_match_id", "_branch_referrer"
    ]

    nonisolated static func isTrackingParameter(_ name: String, onX: Bool) -> Bool {
        let n = name.lowercased()
        if n.hasPrefix("utm_") || trackingParameters.contains(n) { return true }
        // X share links add `s`, `t` and a short random parameter (seen: ?LW=, ?Ob=).
        return onX && (n == "s" || n == "t" || name.count == 2)
    }

    /// Extracts all http(s) URLs from shared plain text in order of appearance.
    public nonisolated static func extractWebURLs(in text: String) -> [URL] {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        return matches.compactMap(\.url).filter { $0.scheme == "https" || $0.scheme == "http" }
    }

    public nonisolated static let directMediaExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "gif", "jpg", "jpeg", "png", "webp", "heic", "mp3", "m4a", "wav"
    ]

    public nonisolated static func looksLikeDirectMediaURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if directMediaExtensions.contains(ext) { return true }
        if let host = url.host?.lowercased(),
           host.contains("cdn.discordapp.com") || host.contains("media.discordapp.net") || host.contains("i.redd.it") || host.contains("pbs.twimg.com") || host.contains("video.twimg.com") {
            return true
        }
        return false
    }

    public nonisolated static func fileExtension(for url: URL, mimeType: String?) -> String {
        let pathExt = url.pathExtension.lowercased()
        if directMediaExtensions.contains(pathExt) { return pathExt }
        if let mimeType = mimeType?.lowercased() {
            if mimeType.contains("mp4") { return "mp4" }
            if mimeType.contains("quicktime") { return "mov" }
            if mimeType.contains("webm") { return "webm" }
            if mimeType.contains("gif") { return "gif" }
            if mimeType.contains("png") { return "png" }
            if mimeType.contains("webp") { return "webp" }
            if mimeType.contains("jpeg") || mimeType.contains("jpg") { return "jpg" }
            if mimeType.contains("mpeg") || mimeType.contains("mp3") { return "mp3" }
        }
        return "mp4"
    }

    public nonisolated static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "gif": return "image/gif"
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "jpg", "jpeg": return "image/jpeg"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        default: return "application/octet-stream"
        }
    }
}

/// Background upload callbacks arrive off the main actor; the body (`?wait=true`) carries the message id.
final class ShareUploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private weak var queue: ShareQueue?
    private let completion: (() -> Void)?
    private let lock = NSLock()
    private var bodies: [Int: Data] = [:]

    init(queue: ShareQueue, completion: (() -> Void)?) {
        self.queue = queue
        self.completion = completion
    }

    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        bodies[t.taskIdentifier, default: Data()].append(data)
        lock.unlock()
    }

    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let body = bodies.removeValue(forKey: t.taskIdentifier) ?? Data()
        lock.unlock()
        let (d, status) = (t.taskDescription, (t.response as? HTTPURLResponse)?.statusCode)
        Task { @MainActor [queue] in await queue?.backgroundUploadFinished(d, status: status, body: body, error: error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        DispatchQueue.main.async { self.completion?() }
    }
}
