import Foundation
import ImageIO
import UIKit

struct CachedMeme: Codable, Hashable, Sendable {
    enum MediaType: String, Codable, Sendable {
        case video
        case image
    }

    let id: String
    let title: String
    let mediaType: MediaType
    let thumbnailUrl: String
    let url: String
    let aspectRatio: Double

    static let sample = CachedMeme(
        id: "000000",
        title: "A meme from the library, loading now",
        mediaType: .image,
        thumbnailUrl: "",
        url: "https://memes.marcomiralles.com/",
        aspectRatio: 1.0
    )
}

final class MemeWidgetStore: @unchecked Sendable {
    static let shared = MemeWidgetStore()

    private static let apiBaseURL = "https://memes.marcomiralles.com/api/widget"
    private static let userAgent = "tyDB-iOS/1"
    private static let maxThumbnailPixelSize = 720
    private static let jpegQuality: CGFloat = 0.82
    private static let defaultsKey = "tydb.widget.cachedMemes"

    private let cacheDirectory: URL
    private let userDefaults: UserDefaults
    private let session: URLSession

    init(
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

    func loadCachedMemes() -> [CachedMeme] {
        guard let data = userDefaults.data(forKey: Self.defaultsKey),
              let memes = try? JSONDecoder().decode([CachedMeme].self, from: data) else {
            return []
        }
        return memes
    }

    func saveCachedMemes(_ memes: [CachedMeme]) {
        guard let data = try? JSONEncoder().encode(memes) else { return }
        userDefaults.set(data, forKey: Self.defaultsKey)
    }

    func imageURL(for id: String) -> URL {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        return cacheDirectory.appendingPathComponent("\(safeID).jpg")
    }

    func loadImage(for id: String) -> UIImage? {
        let path = imageURL(for: id).path
        return UIImage(contentsOfFile: path)
    }

    // MARK: - Network + Cache

    func fetchBatch(count: Int = 8) async throws -> [CachedMeme] {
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
