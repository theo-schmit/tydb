import Foundation
import ImageIO
import Security
import UIKit

/// A cached meme item shared between the app, widgets, and Lock Screen Live Activity.
public struct CachedMeme: Codable, Hashable, Sendable {
    public enum MediaType: String, Codable, Sendable {
        case video
        case image
    }

    public let id: String
    public let title: String
    public let mediaType: MediaType
    public let thumbnailUrl: String
    public let url: String
    public let aspectRatio: Double

    public init(
        id: String,
        title: String,
        mediaType: MediaType,
        thumbnailUrl: String,
        url: String,
        aspectRatio: Double
    ) {
        self.id = id
        self.title = title
        self.mediaType = mediaType
        self.thumbnailUrl = thumbnailUrl
        self.url = url
        self.aspectRatio = aspectRatio
    }

    public static let sample = CachedMeme(
        id: "000000",
        title: "A meme from the library, loading now",
        mediaType: .image,
        thumbnailUrl: "",
        url: "https://memes.marcomiralles.com/",
        aspectRatio: 1.0
    )
}

/// Allowed widget refresh intervals (in minutes).
public enum WidgetRefreshRate: Int, CaseIterable, Identifiable, Sendable {
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60
    case threeHours = 180

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .fifteenMinutes: return "15 min"
        case .thirtyMinutes: return "30 min"
        case .oneHour: return "1 hour"
        case .threeHours: return "3 hours"
        }
    }

    public var timeInterval: TimeInterval {
        TimeInterval(rawValue * 60)
    }

    public static func from(minutes: Int) -> WidgetRefreshRate {
        WidgetRefreshRate(rawValue: minutes) ?? .fifteenMinutes
    }
}

/// Shared cross-process store between `tyDB` and `tyDBLive` backed purely by the shared
/// Keychain access group (`$(AppIdentifierPrefix)com.theoschmit.estudio.tydb`) with
/// `kSecAttrAccessibleAfterFirstUnlock` so widgets and Lock Screen Live Activities can
/// read it while the phone is locked without requiring an App Group entitlement.
public final class WidgetSharedStore: @unchecked Sendable {
    public static let shared = WidgetSharedStore()

    public static let defaultService = "com.theoschmit.estudio.tydb.widget"
    public static let liveActivityImageMaxPixels = 360
    public static let liveActivityImageQuality: CGFloat = 0.72

    private enum Account {
        static let widgetRefreshMinutes = "widget-refresh-minutes"
        static let memeLiveActivityEnabled = "meme-live-activity-enabled"
        static let liveActivityMeme = "live-activity-meme"
        static let liveActivityImage = "live-activity-image"
        static let liveActivityImageVersion = "live-activity-image-version"
        static let sharedMemeBatch = "shared-meme-batch"
        static let pinnedWidgetMemeId = "pinned-widget-meme-id"
    }

    private let service: String
    private let lock = NSLock()

    public init(service: String = WidgetSharedStore.defaultService) {
        self.service = service
    }

    // MARK: - Settings

    public var widgetRefreshMinutes: Int {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.widgetRefreshMinutes),
                      let str = String(data: data, encoding: .utf8),
                      let value = Int(str),
                      WidgetRefreshRate(rawValue: value) != nil else {
                    return WidgetRefreshRate.fifteenMinutes.rawValue
                }
                return value
            }
        }
        set {
            let valid = WidgetRefreshRate.from(minutes: newValue).rawValue
            lock.withLock {
                keychainWrite(Data("\(valid)".utf8), account: Account.widgetRefreshMinutes)
            }
        }
    }

    public var widgetRefreshRate: WidgetRefreshRate {
        get { WidgetRefreshRate.from(minutes: widgetRefreshMinutes) }
        set { widgetRefreshMinutes = newValue.rawValue }
    }

    public var memeLiveActivityEnabled: Bool {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.memeLiveActivityEnabled),
                      let str = String(data: data, encoding: .utf8) else {
                    return false
                }
                return str == "1"
            }
        }
        set {
            lock.withLock {
                keychainWrite(Data((newValue ? "1" : "0").utf8), account: Account.memeLiveActivityEnabled)
            }
        }
    }

    // MARK: - Live Activity state & single compact thumbnail

    public var liveActivityMeme: CachedMeme? {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.liveActivityMeme) else { return nil }
                return try? JSONDecoder().decode(CachedMeme.self, from: data)
            }
        }
        set {
            lock.withLock {
                if let newValue, let data = try? JSONEncoder().encode(newValue) {
                    keychainWrite(data, account: Account.liveActivityMeme)
                } else {
                    keychainDelete(account: Account.liveActivityMeme)
                }
            }
        }
    }

    public var liveActivityImageVersion: Int {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.liveActivityImageVersion),
                      let str = String(data: data, encoding: .utf8),
                      let val = Int(str) else {
                    return 0
                }
                return val
            }
        }
        set {
            lock.withLock {
                keychainWrite(Data("\(newValue)".utf8), account: Account.liveActivityImageVersion)
            }
        }
    }

    @discardableResult
    public func saveLiveActivityImageData(_ jpegData: Data) -> Int {
        lock.withLock {
            // Single fixed key ("live-activity-image") so replacing automatically overwrites old image.
            keychainWrite(jpegData, account: Account.liveActivityImage)
            let nextVersion: Int
            if let data = keychainRead(account: Account.liveActivityImageVersion),
               let str = String(data: data, encoding: .utf8),
               let cur = Int(str) {
                nextVersion = cur + 1
            } else {
                nextVersion = 1
            }
            keychainWrite(Data("\(nextVersion)".utf8), account: Account.liveActivityImageVersion)
            return nextVersion
        }
    }

    public func loadLiveActivityImageData() -> Data? {
        lock.withLock {
            keychainRead(account: Account.liveActivityImage)
        }
    }

    public func loadLiveActivityImage() -> UIImage? {
        guard let data = loadLiveActivityImageData() else { return nil }
        return UIImage(data: data)
    }

    public func deleteLiveActivityImage() {
        lock.withLock {
            keychainDelete(account: Account.liveActivityImage)
        }
    }

    public func clearLiveActivityData() {
        lock.withLock {
            keychainDelete(account: Account.liveActivityImage)
            keychainDelete(account: Account.liveActivityMeme)
        }
    }

    // MARK: - Shared meme batch & pinned widget meme

    public var sharedMemeBatch: [CachedMeme] {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.sharedMemeBatch),
                      let memes = try? JSONDecoder().decode([CachedMeme].self, from: data) else {
                    return []
                }
                return memes
            }
        }
        set {
            lock.withLock {
                if newValue.isEmpty {
                    keychainDelete(account: Account.sharedMemeBatch)
                } else if let data = try? JSONEncoder().encode(newValue) {
                    keychainWrite(data, account: Account.sharedMemeBatch)
                }
            }
        }
    }

    public var pinnedWidgetMemeId: String? {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.pinnedWidgetMemeId),
                      let str = String(data: data, encoding: .utf8),
                      !str.isEmpty else {
                    return nil
                }
                return str
            }
        }
        set {
            lock.withLock {
                if let newValue, !newValue.isEmpty {
                    keychainWrite(Data(newValue.utf8), account: Account.pinnedWidgetMemeId)
                } else {
                    keychainDelete(account: Account.pinnedWidgetMemeId)
                }
            }
        }
    }

    // MARK: - Downsampling helper

    public static func downsampleToJPEG(
        data: Data,
        maxPixelSize: Int = liveActivityImageMaxPixels,
        quality: CGFloat = liveActivityImageQuality
    ) -> (jpeg: Data, aspectRatio: Double)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        let aspect = cgImage.height > 0 ? Double(cgImage.width) / Double(cgImage.height) : 1.0
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpeg = uiImage.jpegData(compressionQuality: quality) else { return nil }
        return (jpeg, aspect)
    }

    // MARK: - Keychain primitives (matches ShareQueue.swift pattern)

    private func keychainWrite(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    private func keychainRead(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &ref)
        return status == errSecSuccess ? (ref as? Data) : nil
    }

    private func keychainDelete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
