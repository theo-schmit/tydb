import Foundation
import Observation
import Security
import UniformTypeIdentifiers

public enum ShareConstant {
    public static let appGroupID = "group.com.theoschmit.estudio.tydb"
    public static let keychainService = "com.theoschmit.estudio.tydb.sharequeue"
}

public struct ResolverTarget: Sendable, Equatable {
    public let endpointURL: URL
    public let bearerToken: String?
    public let isYouTube: Bool

    public init(endpointURL: URL, bearerToken: String?, isYouTube: Bool) {
        self.endpointURL = endpointURL
        self.bearerToken = bearerToken
        self.isYouTube = isYouTube
    }
}

public struct IngestConfig: Codable, Sendable, Equatable {
    public var discordWebhookURL: String = ""
    public var resolverEndpointURL: String = ""
    public var resolverKey: String = ""
    public var youtubeResolverEndpointURL: String = ""
    public var youtubeResolverKey: String = ""

    public init(
        discordWebhookURL: String = "",
        resolverEndpointURL: String = "",
        resolverKey: String = "",
        youtubeResolverEndpointURL: String = "",
        youtubeResolverKey: String = ""
    ) {
        self.discordWebhookURL = discordWebhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.resolverEndpointURL = resolverEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.resolverKey = resolverKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.youtubeResolverEndpointURL = youtubeResolverEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.youtubeResolverKey = youtubeResolverKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum CodingKeys: String, CodingKey {
        case discordWebhookURL
        case resolverEndpointURL
        case resolverKey
        case youtubeResolverEndpointURL
        case youtubeResolverKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.discordWebhookURL = try c.decodeIfPresent(String.self, forKey: .discordWebhookURL) ?? ""
        self.resolverEndpointURL = try c.decodeIfPresent(String.self, forKey: .resolverEndpointURL) ?? ""
        self.resolverKey = try c.decodeIfPresent(String.self, forKey: .resolverKey) ?? ""
        self.youtubeResolverEndpointURL = try c.decodeIfPresent(String.self, forKey: .youtubeResolverEndpointURL) ?? ""
        self.youtubeResolverKey = try c.decodeIfPresent(String.self, forKey: .youtubeResolverKey) ?? ""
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

    public var validYouTubeResolverURL: URL? {
        #if DEBUG
        if youtubeResolverEndpointURL.lowercased() == "none" { return nil }
        #endif
        let raw = youtubeResolverEndpointURL.isEmpty ? BakedSecrets.youtubeResolverURL : youtubeResolverEndpointURL
        guard !raw.isEmpty, let url = URL(string: raw),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    public var validYouTubeResolverKey: String? {
        if !youtubeResolverKey.isEmpty { return youtubeResolverKey }
        guard !BakedSecrets.youtubeResolverKey.isEmpty else { return nil }
        if youtubeResolverEndpointURL.isEmpty { return BakedSecrets.youtubeResolverKey }
        if let bakedHost = URL(string: BakedSecrets.youtubeResolverURL)?.host,
           let customHost = URL(string: youtubeResolverEndpointURL)?.host,
           bakedHost == customHost {
            return BakedSecrets.youtubeResolverKey
        }
        return nil
    }

    /// Selects the resolver endpoint and Bearer key for a given shared URL.
    /// YouTube URLs route ONLY to the dedicated YouTube resolver (returning `nil` when unconfigured so the caller falls back to `postLink`).
    /// All other URLs (X, TikTok, Instagram, etc.) route to the default resolver unchanged and never receive the YouTube key.
    public func resolverTarget(for url: URL) -> ResolverTarget? {
        if ShareQueue.isYouTubeURL(url) {
            guard let endpointURL = validYouTubeResolverURL else { return nil }
            return ResolverTarget(endpointURL: endpointURL, bearerToken: validYouTubeResolverKey, isYouTube: true)
        }
        guard let endpointURL = validResolverURL else { return nil }
        return ResolverTarget(endpointURL: endpointURL, bearerToken: validResolverKey, isYouTube: false)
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

    public var errorDescription: String? {
        switch self {
        case .missingDestination(let msg): return msg
        case .missingNeedsResolver(let msg): return msg
        case .missingLocalFile: return "Local media file missing from shared container"
        case .fileTooLarge(let bytes): return "File is \(bytes / (1024 * 1024)) MB (exceeds upload limit)"
        case .httpError(let code, let body): return "HTTP \(code): \(body.prefix(120))"
        }
    }
}

/// Uploads media files as attachments to a watched Discord channel webhook (`server/bot.ts` ingests attachments).
public struct DiscordWebhookDestination: IngestDestination {
    public let webhookURL: URL
    public var maxBytes: Int = 25 * 1024 * 1024
    public var session: URLSession = .shared

    public init(webhookURL: URL, maxBytes: Int = 25 * 1024 * 1024, session: URLSession = .shared) {
        self.webhookURL = webhookURL
        self.maxBytes = maxBytes
        self.session = session
    }

    public static func messageContent(for item: ShareItem) -> String {
        item.sourceURL.map { "Shared via tyDB iOS (\($0))" } ?? "Shared via tyDB iOS"
    }

    public func ingest(item: ShareItem, localFileURL: URL?) async throws {
        guard let localFileURL, FileManager.default.fileExists(atPath: localFileURL.path) else {
            throw IngestError.missingLocalFile
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: localFileURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        if fileSize > maxBytes {
            throw IngestError.fileTooLarge(fileSize)
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: webhookURL, timeoutInterval: 45)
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
            fileName: localFileURL.lastPathComponent,
            mimeType: item.mimeType ?? ShareQueue.mimeType(for: localFileURL.pathExtension),
            fileURL: localFileURL
        )
        let (respData, resp) = try await session.upload(for: request, fromFile: multipartURL)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let text = String(data: respData, encoding: .utf8) ?? ""
            throw IngestError.httpError(http.statusCode, text)
        }
    }

    /// Fallback: posts the plain link as a regular webhook message without an attachment.
    public func postLink(item: ShareItem) async throws {
        var request = URLRequest(url: webhookURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "content": Self.messageContent(for: item)
        ])
        let (respData, resp) = try await session.data(for: request)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let text = String(data: respData, encoding: .utf8) ?? ""
            throw IngestError.httpError(http.statusCode, text)
        }
    }

    public static func writeMultipartBody(
        to destinationURL: URL,
        boundary: String,
        content: String,
        fileName: String,
        mimeType: String,
        fileURL: URL
    ) throws {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? outHandle.close() }
        let inHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? inHandle.close() }

        if let payloadJSON = try? JSONSerialization.data(withJSONObject: ["content": content]) {
            try outHandle.write(contentsOf: Data("--\(boundary)\r\n".utf8))
            try outHandle.write(contentsOf: Data("Content-Disposition: form-data; name=\"payload_json\"\r\n".utf8))
            try outHandle.write(contentsOf: Data("Content-Type: application/json\r\n\r\n".utf8))
            try outHandle.write(contentsOf: payloadJSON)
            try outHandle.write(contentsOf: Data("\r\n".utf8))
        }
        try outHandle.write(contentsOf: Data("--\(boundary)\r\n".utf8))
        try outHandle.write(contentsOf: Data("Content-Disposition: form-data; name=\"files[0]\"; filename=\"\(fileName)\"\r\n".utf8))
        try outHandle.write(contentsOf: Data("Content-Type: \(mimeType)\r\n\r\n".utf8))

        while let chunk = try inHandle.read(upToCount: 65_536), !chunk.isEmpty {
            try outHandle.write(contentsOf: chunk)
        }
        try outHandle.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    public static func buildMultipartBody(
        boundary: String,
        content: String,
        fileName: String,
        mimeType: String,
        fileData: Data
    ) -> Data {
        var body = Data()
        let payloadJSON = try? JSONSerialization.data(withJSONObject: ["content": content])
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
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resolvedURLString = (json["media_url"] as? String) ?? (json["file_url"] as? String),
              let resolvedURL = URL(string: resolvedURLString) else {
            throw IngestError.missingNeedsResolver("Resolver returned no media URL")
        }

        guard let webhookDestination else { return }

        if let reportedSize = (json["filesize"] as? NSNumber)?.intValue, reportedSize > webhookDestination.maxBytes {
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
            (downloadedURL, fileResp) = try await dlSession.download(from: resolvedURL)
        } else {
            (downloadedURL, fileResp) = try await session.download(from: resolvedURL)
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

        let rawExt = (json["ext"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ext: String
        if let rawExt, !rawExt.isEmpty, rawExt.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            ext = rawExt
        } else {
            ext = ShareQueue.fileExtension(for: resolvedURL, mimeType: fileResp.mimeType)
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("resolved-\(item.id.uuidString).\(ext)")
        if FileManager.default.fileExists(atPath: tempURL.path) {
            try? FileManager.default.removeItem(at: tempURL)
        }
        try FileManager.default.moveItem(at: downloadedURL, to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var uploadItem = item
        uploadItem.mimeType = fileResp.mimeType ?? ShareQueue.mimeType(for: ext)
        try await webhookDestination.ingest(item: uploadItem, localFileURL: tempURL)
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
    public var mediaDirectoryURL: URL { containerURL.appendingPathComponent("media", isDirectory: true) }

    @ObservationIgnored private var isProcessing = false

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
        if let existing = items.first(where: { $0.sourceURL == url.absoluteString && $0.status != .failed && $0.status != .linkOnly }) {
            return existing
        }
        let isDirect = Self.looksLikeDirectMediaURL(url)
        let item = ShareItem(
            kind: isDirect ? .directMediaURL : .socialLink,
            title: url.host.map { "\($0)\(url.path)" } ?? url.absoluteString,
            sourceURL: url.absoluteString,
            status: .queued,
            statusDetail: isDirect ? "Queued direct media download" : "Queued link"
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
        for item in items where item.status != .uploaded
            && (retryLinkOnly || item.status != .linkOnly)
            && item.status != .uploading
            && item.status != .downloading {
            await processItem(id: item.id)
        }
    }

    public func processItem(id: UUID) async {
        reload()
        guard var item = items.first(where: { $0.id == id }) else { return }

        // Step 1: If this item has no local file yet, inspect/download if it's a direct media URL.
        if item.localFileName == nil, let source = item.sourceURL, let url = URL(string: source) {
            let shouldAttemptDownload = item.kind == .directMediaURL || Self.looksLikeDirectMediaURL(url)
            if shouldAttemptDownload {
                updateItem(id, status: .downloading, detail: "Downloading media…")
                do {
                    let (fileName, mime) = try await downloadMedia(from: url, itemID: id)
                    updateItem(id, status: .queued, detail: "Downloaded to shared queue", localFileName: fileName, mimeType: mime, kind: .directMediaURL)
                } catch {
                    if customDestination == nil, let webhookURL = config.validWebhookURL {
                        updateItem(id, status: .uploading, detail: "Sharing link to tyDB…")
                        do {
                            try await DiscordWebhookDestination(webhookURL: webhookURL, session: urlSession).postLink(item: item)
                            updateItem(id, status: .linkOnly, detail: "Posted link (no media imported)")
                        } catch {
                            updateItem(id, status: .failed, detail: error.localizedDescription)
                        }
                        return
                    }
                    updateItem(id, status: .failed, detail: "Download failed: \(error.localizedDescription)")
                    return
                }
            } else if customDestination == nil && !Self.isYouTubeURL(url) && config.resolverTarget(for: url) == nil {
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

        guard let webhookURL = config.validWebhookURL else {
            updateItem(
                id,
                status: .waitingForDestination,
                detail: "Saved in queue; no ingest destination."
            )
            return
        }
        let webhookDest = DiscordWebhookDestination(webhookURL: webhookURL, session: urlSession)

        if item.localFileName != nil {
            updateItem(id, status: .uploading, detail: "Uploading to Discord webhook…")
            do {
                try await webhookDest.ingest(item: item, localFileURL: localFileURL)
                updateItem(id, status: .uploaded, detail: "Uploaded to tyDB Discord channel")
            } catch IngestError.fileTooLarge where item.sourceURL != nil {
                do {
                    try await webhookDest.postLink(item: item)
                    updateItem(id, status: .linkOnly, detail: "Posted link — file exceeded upload limit (no media imported)")
                } catch {
                    updateItem(id, status: .failed, detail: error.localizedDescription)
                }
            } catch {
                updateItem(id, status: .failed, detail: error.localizedDescription)
            }
            return
        }

        // Social / page link without local media bytes: try resolver first, fall back to plain link on any failure.
        if let sourceURLString = item.sourceURL,
           let sourceURL = URL(string: sourceURLString),
           let target = config.resolverTarget(for: sourceURL) {
            updateItem(id, status: .downloading, detail: "Resolving media…")
            let resolverDest = ResolverEndpointDestination(
                endpointURL: target.endpointURL,
                bearerToken: target.bearerToken,
                webhookDestination: webhookDest,
                session: urlSession
            )
            do {
                try await resolverDest.ingest(item: item, localFileURL: nil)
                updateItem(id, status: .uploaded, detail: "Resolved & uploaded to tyDB")
                return
            } catch {
                // Fall back to posting the plain link when resolving, downloading, or uploading the media fails.
            }
        }

        updateItem(id, status: .uploading, detail: "Sharing link to tyDB…")
        do {
            try await webhookDest.postLink(item: item)
            updateItem(id, status: .linkOnly, detail: "Posted link (no media imported)")
        } catch {
            updateItem(id, status: .failed, detail: error.localizedDescription)
        }
    }

    /// Hands off a pending webhook upload to a background URLSession shared across the App Group
    /// so iOS continues the upload even if the Share Extension closes before completion.
    public func scheduleBackgroundWebhookUploadIfPossible(for id: UUID) {
        reload()
        guard let item = items.first(where: { $0.id == id }),
              item.status != .uploaded,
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

        var request = URLRequest(url: webhookURL)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let bgConfig = URLSessionConfiguration.background(withIdentifier: "com.theoschmit.estudio.tydb.bg.\(id.uuidString)")
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ShareConstant.appGroupID) != nil {
            bgConfig.sharedContainerIdentifier = ShareConstant.appGroupID
        }
        bgConfig.isDiscretionary = false
        let session = URLSession(configuration: bgConfig)
        let task = session.uploadTask(with: request, fromFile: bodyFileURL)
        task.resume()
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

    public nonisolated static let youtubeHosts: Set<String> = [
        "youtube.com",
        "www.youtube.com",
        "m.youtube.com",
        "youtu.be",
        "music.youtube.com",
    ]

    public nonisolated static func isYouTubeURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return youtubeHosts.contains(host)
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
