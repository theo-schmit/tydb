import Foundation
import ImageIO
import UIKit

public final class MemeWidgetStore: @unchecked Sendable {
    public static let shared = MemeWidgetStore()

    private static let apiBaseURL = "https://memes.marcomiralles.com/api/widget"
    private static let userAgent = "tyDB-iOS/1"
    private static let maxThumbnailPixelSize = 720
    private static let jpegQuality: CGFloat = 0.82
    private static let defaultsKey = "tydb.widget.cachedMemes"
    private static let pinnedMemeKey = "tydb.widget.pinnedMemeId"
    private static let rerollFastPathKey = "tydb.widget.rerollFastPath"
    private static let rerollCounterKey = "tydb.widget.rerollCounter"

    private let cacheDirectory: URL
    private let userDefaults: UserDefaults
    private let session: URLSession
    private let stateLock = NSLock()

    public init(
        cacheDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        session: URLSession = .shared
    ) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = base.appendingPathComponent("widget-memes", isDirectory: true)
        }
        self.userDefaults = userDefaults
        self.session = session
    }

    // MARK: - Persistence

    public func loadCachedMemes() -> [CachedMeme] {
        guard let data = userDefaults.data(forKey: Self.defaultsKey),
              let memes = try? JSONDecoder().decode([CachedMeme].self, from: data) else {
            return []
        }
        return memes
    }

    public func saveCachedMemes(_ memes: [CachedMeme]) {
        guard let data = try? JSONEncoder().encode(memes) else { return }
        userDefaults.set(data, forKey: Self.defaultsKey)
    }

    public func imageURL(for id: String) -> URL {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        return cacheDirectory.appendingPathComponent("\(safeID).jpg")
    }

    public func hasCachedImage(for id: String) -> Bool {
        FileManager.default.fileExists(atPath: imageURL(for: id).path)
    }

    public func loadImage(for id: String) -> UIImage? {
        let path = imageURL(for: id).path
        return UIImage(contentsOfFile: path)
    }

    // MARK: - Fast in-process reroll state (avoids cross-process Keychain IPC on widget tap)

    public var pinnedMemeId: String? {
        get { stateLock.withLock { userDefaults.string(forKey: Self.pinnedMemeKey) } }
        set {
            stateLock.withLock {
                if let newValue, !newValue.isEmpty {
                    userDefaults.set(newValue, forKey: Self.pinnedMemeKey)
                } else {
                    userDefaults.removeObject(forKey: Self.pinnedMemeKey)
                }
            }
        }
    }

    public var rerollCounter: Int {
        stateLock.withLock { userDefaults.integer(forKey: Self.rerollCounterKey) }
    }

    /// Atomically advances to the next distinct cached meme using a monotonic counter,
    /// marks the fast-path flag so `getTimeline` returns a lightweight short timeline,
    /// and returns `(nextMeme, remainingUnusedCount)` with zero network or image decoding.
    @discardableResult
    public func advanceRerollFromCache() -> (next: CachedMeme, remainingUnused: Int)? {
        stateLock.withLock {
            let cached = loadCachedMemes()
            guard !cached.isEmpty else { return nil }

            let currentId = userDefaults.string(forKey: Self.pinnedMemeKey) ?? cached.first?.id
            let ready = cached.filter { $0.id != currentId && hasCachedImage(for: $0.id) }
            guard let next = ready.first else { return nil }

            var reordered = [next] + cached.filter { $0.id != next.id && $0.id != currentId }
            if let currentId, let cur = cached.first(where: { $0.id == currentId }) {
                reordered.append(cur)
            }
            saveCachedMemes(reordered)
            userDefaults.set(next.id, forKey: Self.pinnedMemeKey)
            userDefaults.set(true, forKey: Self.rerollFastPathKey)
            let nextCounter = userDefaults.integer(forKey: Self.rerollCounterKey) + 1
            userDefaults.set(nextCounter, forKey: Self.rerollCounterKey)
            return (next, ready.count - 1)
        }
    }

    /// Consumes and clears the reroll fast-path state when `getTimeline` runs after a Reroll tap.
    public func consumeRerollFastPath() -> String? {
        stateLock.withLock {
            guard userDefaults.bool(forKey: Self.rerollFastPathKey),
                  let pinned = userDefaults.string(forKey: Self.pinnedMemeKey),
                  !pinned.isEmpty else {
                return nil
            }
            userDefaults.set(false, forKey: Self.rerollFastPathKey)
            return pinned
        }
    }

    // MARK: - Network + Cache

    public func fetchBatch(count: Int = 12) async throws -> [CachedMeme] {
        guard let url = URL(string: "\(Self.apiBaseURL)?count=\(count)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let decoded = try JSONDecoder().decode(WidgetAPIResponse.self, from: data)
        let rawItems = decoded.items
        guard !rawItems.isEmpty else { return [] }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let cachedMemes = await withTaskGroup(of: (Int, CachedMeme).self) { group in
            for (index, item) in rawItems.enumerated() {
                group.addTask {
                    let aspect = await self.downloadAndCacheThumbnail(for: item)
                    let meme = CachedMeme(
                        id: item.id,
                        title: item.title,
                        mediaType: item.mediaType == "video" ? .video : .image,
                        thumbnailUrl: item.thumbnailUrl,
                        url: item.url,
                        aspectRatio: aspect
                    )
                    return (index, meme)
                }
            }

            var ordered = Array<CachedMeme?>(repeating: nil, count: rawItems.count)
            for await (index, meme) in group {
                ordered[index] = meme
            }
            return ordered.compactMap { $0 }
        }

        saveCachedMemes(cachedMemes)
        WidgetSharedStore.shared.sharedMemeBatch = cachedMemes
        cleanupStaleImages(keeping: Set(cachedMemes.map(\.id)))
        return cachedMemes
    }

    func cleanupStaleImages(keeping validIDs: Set<String>) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        let validFilenames = Set(validIDs.map { "\($0.replacingOccurrences(of: "/", with: "_")).jpg" })
        for file in files where file.pathExtension.lowercased() == "jpg" {
            if !validFilenames.contains(file.lastPathComponent) {
                try? fm.removeItem(at: file)
            }
        }
    }

    private func downloadAndCacheThumbnail(for item: WidgetAPIItem) async -> Double {
        guard let url = URL(string: item.thumbnailUrl) else { return 1.0 }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let cgImage = Self.downsample(data: data, maxPixelSize: Self.maxThumbnailPixelSize) else {
            return 1.0
        }

        let aspect = cgImage.height > 0 ? Double(cgImage.width) / Double(cgImage.height) : 1.0
        let uiImage = UIImage(cgImage: cgImage)
        if let jpegData = uiImage.jpegData(compressionQuality: Self.jpegQuality) {
            try? jpegData.write(to: imageURL(for: item.id), options: .atomic)
        }
        return aspect
    }

    static func downsample(data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }
}

private struct WidgetAPIResponse: Decodable {
    let items: [WidgetAPIItem]
}

private struct WidgetAPIItem: Decodable, Sendable {
    let id: String
    let title: String
    let mediaType: String
    let thumbnailUrl: String
    let url: String
}
