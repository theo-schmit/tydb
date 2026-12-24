import Foundation
import ImageIO
import Security
import UIKit
import os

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

/// Allowed widget refresh intervals (stored in seconds).
public enum WidgetRefreshInterval: Int, CaseIterable, Identifiable, Sendable {
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1800
    case oneHour = 3600
    case threeHours = 10800

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .thirtySeconds: return "30 sec"
        case .oneMinute: return "1 min"
        case .fiveMinutes: return "5 min"
        case .fifteenMinutes: return "15 min"
        case .thirtyMinutes: return "30 min"
        case .oneHour: return "1 hour"
        case .threeHours: return "3 hours"
        }
    }

    public var timeInterval: TimeInterval {
        TimeInterval(rawValue)
    }

    /// Number of pre-scheduled timeline entries per batch so fast intervals cycle through
    /// the cached batch without asking iOS to reload the network every 30 seconds.
    /// - 30s: 60 entries = 30 min
    /// - 1m:  60 entries = 1 hour
    /// - 5m:  24 entries = 2 hours
    /// - 15m / 30m / 1h / 3h: 12 entries = 3h / 6h / 12h / 36h
    public var timelineEntryCount: Int {
        switch self {
        case .thirtySeconds: return 60
        case .oneMinute: return 60
        case .fiveMinutes: return 24
        case .fifteenMinutes, .thirtyMinutes, .oneHour, .threeHours: return 12
        }
    }

    public static func from(seconds: Int) -> WidgetRefreshInterval {
        WidgetRefreshInterval(rawValue: seconds) ?? .fifteenMinutes
    }

    public static func from(minutes: Int) -> WidgetRefreshInterval {
        WidgetRefreshInterval(rawValue: minutes * 60) ?? .fifteenMinutes
    }
}

public typealias WidgetRefreshRate = WidgetRefreshInterval

/// Presentation surface for a Live Activity image, with conservative point and pixel bounds
/// that stay strictly inside iOS's ActivityKit / Chrono rendering limits on every iPhone.
public enum LiveActivitySurface: String, CaseIterable, Sendable {
    case lockScreen
    case expandedIsland

    /// Maximum rendered media box in points (strictly <= Lock Screen 160pt / Island 120pt).
    public var maxPointSize: CGSize {
        switch self {
        case .lockScreen:     return CGSize(width: 230, height: 156)
        case .expandedIsland: return CGSize(width: 180, height: 108)
        }
    }

    /// Fixed `@3x` scale used when decoding Live Activity JPEGs into `UIImage` so `.size` in
    /// points never inflates to 1x pixel dimensions.
    public var scale: CGFloat { 3.0 }

    /// Maximum allowed pixel dimensions (`maxPointSize * scale`).
    public var maxPixelSize: CGSize {
        CGSize(
            width: maxPointSize.width * scale,
            height: maxPointSize.height * scale
        )
    }

    /// Strict iOS presentation bounds in points (used by tests and safety guards).
    public var presentationLimitPoints: CGSize {
        switch self {
        case .lockScreen:     return CGSize(width: 345, height: 160)
        case .expandedIsland: return CGSize(width: 330, height: 120)
        }
    }

    /// Strict iOS presentation bounds in pixels at `@3x`.
    public var presentationLimitPixels: CGSize {
        CGSize(
            width: presentationLimitPoints.width * scale,
            height: presentationLimitPoints.height * scale
        )
    }
}

/// Shared cross-process store between `tyDB` and `tyDBLive` backed purely by the shared
/// Keychain access group (`$(AppIdentifierPrefix)com.theoschmit.estudio.tydb`) with
/// `kSecAttrAccessibleAfterFirstUnlock` so widgets and Lock Screen Live Activities can
/// read it while the phone is locked without requiring an App Group entitlement.
public final class WidgetSharedStore: @unchecked Sendable {
    public static let shared = WidgetSharedStore()

    private static let logger = Logger(subsystem: "com.theoschmit.estudio.tydb", category: "live-activity")

    public static let defaultService = "com.theoschmit.estudio.tydb.widget"
    /// Format version 2: dual surface-bounded `@3x` images (Lock Screen <= 690x468px, Island <= 540x324px).
    /// Bumping this invalidates legacy 900px Keychain images & prefetch files on upgrade.
    public static let liveActivityImageFormatVersion = 2
    public static let liveActivityImageQuality: CGFloat = 0.80

    private enum Account {
        static let widgetRefreshSeconds = "widget-refresh-seconds"
        static let widgetRefreshMinutes = "widget-refresh-minutes" // legacy v1 key, migrated cleanly on read
        static let memeLiveActivityEnabled = "meme-live-activity-enabled"
        static let liveActivityMeme = "live-activity-meme"
        static let liveActivityImage = "live-activity-image"
        static let liveActivityIslandImage = "live-activity-island-image"
        static let liveActivityImageVersion = "live-activity-image-version"
        static let liveActivityFormatVersion = "live-activity-format-version"
        static let liveActivityWriteDiag = "live-activity-write-diag"
        static let liveActivityReadDiag = "live-activity-read-diag"
        static let liveActivityReadDiagIsland = "live-activity-read-diag-island"
        static let sharedMemeBatch = "shared-meme-batch"
        static let pinnedWidgetMemeId = "pinned-widget-meme-id"
    }

    private let service: String
    private let lock = NSLock()

    public init(service: String = WidgetSharedStore.defaultService) {
        self.service = service
    }

    // MARK: - Settings

    public var widgetRefreshSeconds: Int {
        get {
            lock.withLock {
                if let data = keychainRead(account: Account.widgetRefreshSeconds).data,
                   let str = String(data: data, encoding: .utf8),
                   let value = Int(str),
                   WidgetRefreshInterval(rawValue: value) != nil {
                    return value
                }
                // Migrate legacy minute-based setting from v1 so existing users keep their choice.
                if let legacyData = keychainRead(account: Account.widgetRefreshMinutes).data,
                   let legacyStr = String(data: legacyData, encoding: .utf8),
                   let legacyMinutes = Int(legacyStr) {
                    let migrated = WidgetRefreshInterval.from(minutes: legacyMinutes).rawValue
                    _ = keychainWrite(Data("\(migrated)".utf8), account: Account.widgetRefreshSeconds)
                    return migrated
                }
                return WidgetRefreshInterval.fifteenMinutes.rawValue
            }
        }
        set {
            let valid = WidgetRefreshInterval.from(seconds: newValue).rawValue
            lock.withLock {
                _ = keychainWrite(Data("\(valid)".utf8), account: Account.widgetRefreshSeconds)
            }
        }
    }

    public var widgetRefreshInterval: WidgetRefreshInterval {
        get { WidgetRefreshInterval.from(seconds: widgetRefreshSeconds) }
        set { widgetRefreshSeconds = newValue.rawValue }
    }

    public var widgetRefreshRate: WidgetRefreshRate {
        get { widgetRefreshInterval }
        set { widgetRefreshInterval = newValue }
    }

    public var memeLiveActivityEnabled: Bool {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.memeLiveActivityEnabled).data,
                      let str = String(data: data, encoding: .utf8) else {
                    return false
                }
                return str == "1"
            }
        }
        set {
            lock.withLock {
                _ = keychainWrite(Data((newValue ? "1" : "0").utf8), account: Account.memeLiveActivityEnabled)
            }
        }
    }

    // MARK: - Live Activity state & single compact thumbnail

    public var liveActivityMeme: CachedMeme? {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.liveActivityMeme).data else { return nil }
                return try? JSONDecoder().decode(CachedMeme.self, from: data)
            }
        }
        set {
            lock.withLock {
                if let newValue, let data = try? JSONEncoder().encode(newValue) {
                    _ = keychainWrite(data, account: Account.liveActivityMeme)
                } else {
                    keychainDelete(account: Account.liveActivityMeme)
                }
            }
        }
    }

    public var liveActivityImageVersion: Int {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.liveActivityImageVersion).data,
                      let str = String(data: data, encoding: .utf8),
                      let val = Int(str) else {
                    return 0
                }
                return val
            }
        }
        set {
            lock.withLock {
                _ = keychainWrite(Data("\(newValue)".utf8), account: Account.liveActivityImageVersion)
            }
        }
    }

    public var liveActivityFormatVersion: Int {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.liveActivityFormatVersion).data,
                      let str = String(data: data, encoding: .utf8),
                      let val = Int(str) else {
                    return 0
                }
                return val
            }
        }
        set {
            lock.withLock {
                _ = keychainWrite(Data("\(newValue)".utf8), account: Account.liveActivityFormatVersion)
            }
        }
    }

    /// Saves surface-sized Lock Screen and Expanded Dynamic Island JPEGs to Keychain,
    /// records a compact diagnostic line (dimensions, bytes, Keychain OSStatus — no private data),
    /// and returns the incremented `imageVersion`.
    @discardableResult
    public func saveLiveActivityImages(lockScreenJPEG: Data, islandJPEG: Data, memeID: String? = nil) -> Int {
        let version: Int = lock.withLock {
            let lockStatus = keychainWrite(lockScreenJPEG, account: Account.liveActivityImage)
            let islandStatus = keychainWrite(islandJPEG, account: Account.liveActivityIslandImage)
            _ = keychainWrite(
                Data("\(Self.liveActivityImageFormatVersion)".utf8),
                account: Account.liveActivityFormatVersion
            )

            let lockDims = Self.pixelDimensions(of: lockScreenJPEG)
            let islandDims = Self.pixelDimensions(of: islandJPEG)
            let lockScale = LiveActivitySurface.lockScreen.scale
            let islandScale = LiveActivitySurface.expandedIsland.scale
            let ts = Self.diagTimestamp()
            let line = "\(ts) write lock=\(lockDims.w)x\(lockDims.h)px(\(Int(round(Double(lockDims.w) / lockScale)))x\(Int(round(Double(lockDims.h) / lockScale)))pt@3x,\(lockScreenJPEG.count)B,os=\(lockStatus)) island=\(islandDims.w)x\(islandDims.h)px(\(Int(round(Double(islandDims.w) / islandScale)))x\(Int(round(Double(islandDims.h) / islandScale)))pt@3x,\(islandJPEG.count)B,os=\(islandStatus))"
            // A half-written pair would show a stale image beside a new title, so a failed write
            // clears both and the activity renders the placeholder; the line says why.
            let failed = lockStatus != errSecSuccess || islandStatus != errSecSuccess
            if failed {
                keychainDelete(account: Account.liveActivityImage)
                keychainDelete(account: Account.liveActivityIslandImage)
                let failedLine = line + " FAILED"
                Self.logger.error("\(failedLine, privacy: .public)")
                _ = keychainWrite(Data(failedLine.utf8), account: Account.liveActivityWriteDiag)
            } else {
                Self.logger.info("\(line, privacy: .public)")
                _ = keychainWrite(Data(line.utf8), account: Account.liveActivityWriteDiag)
            }

            let nextVersion: Int
            if let data = keychainRead(account: Account.liveActivityImageVersion).data,
               let str = String(data: data, encoding: .utf8),
               let cur = Int(str) {
                nextVersion = cur + 1
            } else {
                nextVersion = 1
            }
            _ = keychainWrite(Data("\(nextVersion)".utf8), account: Account.liveActivityImageVersion)
            return nextVersion
        }
        if let memeID {
            Self.saveGroupImages(lockScreenJPEG: lockScreenJPEG, islandJPEG: islandJPEG, memeID: memeID, version: version)
        } else {
            Self.deleteGroupImages()
        }
        return version
    }

    @discardableResult
    public func saveLiveActivityImageData(_ jpegData: Data) -> Int {
        // Convenience overload: downsamples the given JPEG for Expanded Dynamic Island too
        // so both surfaces stay strictly within bounds.
        let islandJPEG = Self.downsampleForLiveActivity(data: jpegData, surface: .expandedIsland)?.jpeg ?? jpegData
        return saveLiveActivityImages(lockScreenJPEG: jpegData, islandJPEG: islandJPEG)
    }

    // MARK: - App Group copy (the Live Activity sandbox cannot reach the Keychain on device, -25291,
    // but can read the shared App Group container). One pair of files, named for the meme and image
    // version they belong to, so an activity never draws an old meme's picture under a new title.

    static let appGroupID = "group.com.theoschmit.estudio.tydb"

    private static var groupDir: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("live-activity", isDirectory: true)
    }

    static func groupFileName(surface: LiveActivitySurface, memeID: String, version: Int) -> String {
        let safeID = memeID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "\(surface.rawValue)-\(safeID)-v\(version).jpg"
    }

    /// Writes both surface images (atomic, readable after first unlock) and removes the previous pair.
    static func saveGroupImages(lockScreenJPEG: Data, islandJPEG: Data, memeID: String, version: Int) {
        guard let dir = groupDir else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let keep = [
            (LiveActivitySurface.lockScreen, lockScreenJPEG),
            (.expandedIsland, islandJPEG),
        ].compactMap { surface, data -> String? in
            let name = groupFileName(surface: surface, memeID: memeID, version: version)
            let ok = (try? data.write(to: dir.appendingPathComponent(name),
                                      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
            return ok ? name : nil
        }
        for old in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(old) {
            try? fm.removeItem(at: dir.appendingPathComponent(old))
        }
    }

    static func deleteGroupImages() {
        if let dir = groupDir { try? FileManager.default.removeItem(at: dir) }
    }

    /// The App Group image for this meme + image version, or nil with a short reason. Same size guard
    /// as the Keychain path: iOS drops an over-large Live Activity image.
    public static func loadGroupImage(
        for surface: LiveActivitySurface, memeID: String, version: Int
    ) -> (image: UIImage?, reason: String) {
        guard let dir = groupDir else { return (nil, "group unavailable") }
        let url = dir.appendingPathComponent(groupFileName(surface: surface, memeID: memeID, version: version))
        guard let data = try? Data(contentsOf: url) else {
            let others = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).count) ?? 0
            return (nil, others > 0 ? "group stale" : "group none")
        }
        guard let image = UIImage(data: data, scale: surface.scale), let cg = image.cgImage else {
            return (nil, "group decode-fail \(data.count / 1024)KB")
        }
        let limit = surface.presentationLimitPixels
        guard CGFloat(cg.width) <= limit.width, CGFloat(cg.height) <= limit.height else {
            return (nil, "group too big \(cg.width)x\(cg.height)")
        }
        return (image, "group \(cg.width)x\(cg.height) \(data.count / 1024)KB")
    }

    public func loadLiveActivityImageData(for surface: LiveActivitySurface = .lockScreen) -> Data? {
        let account = surface == .lockScreen ? Account.liveActivityImage : Account.liveActivityIslandImage
        return lock.withLock {
            keychainRead(account: account).data
        }
    }

    /// Loads the Live Activity image for the requested surface at `@3x` scale so `.size` in points
    /// matches the drawn box rather than raw 1x pixel dimensions.
    /// Returns `nil` (triggering the title+Reroll fallback) if missing or if an oversized legacy
    /// image exceeds the surface's presentation limit.
    public func loadLiveActivityImage(for surface: LiveActivitySurface = .lockScreen) -> UIImage? {
        loadLiveActivityImageAndReason(for: surface).image
    }

    /// Same read, plus a short on-screen reason ("ok 690x468 61KB b113039", "miss os=-25300 b113039")
    /// that the Live Activity draws UNDER the image: visible only when there is no image or iOS drops it.
    public func loadLiveActivityImageAndReason(
        for surface: LiveActivitySurface = .lockScreen
    ) -> (image: UIImage?, reason: String) {
        let account = surface == .lockScreen ? Account.liveActivityImage : Account.liveActivityIslandImage
        // One slot per surface so a Lock Screen read and an island read never overwrite each other,
        // and each line names the process that read (the Live extension should be "live").
        let diagAccount = surface == .lockScreen ? Account.liveActivityReadDiag : Account.liveActivityReadDiagIsland
        return lock.withLock {
            let result = keychainRead(account: account)
            let ts = "\(Self.diagTimestamp()) \(Self.processTag)"
            guard let data = result.data else {
                let line = "\(ts) read \(surface.rawValue)=miss(os=\(result.status))"
                Self.logger.notice("\(line, privacy: .public)")
                _ = keychainWrite(Data(line.utf8), account: diagAccount)
                return (nil, "miss os=\(result.status) \(Self.buildTag)")
            }
            guard let image = UIImage(data: data, scale: surface.scale) else {
                let line = "\(ts) read \(surface.rawValue)=decode-fail(\(data.count)B,os=\(result.status))"
                Self.logger.error("\(line, privacy: .public)")
                _ = keychainWrite(Data(line.utf8), account: diagAccount)
                return (nil, "decode-fail \(data.count / 1024)KB \(Self.buildTag)")
            }
            let pxW = image.cgImage?.width ?? Int(round(image.size.width * image.scale))
            let pxH = image.cgImage?.height ?? Int(round(image.size.height * image.scale))
            let ptW = image.size.width
            let ptH = image.size.height
            let maxPx = surface.presentationLimitPixels
            let maxPt = surface.presentationLimitPoints
            if CGFloat(pxW) > maxPx.width || CGFloat(pxH) > maxPx.height
                || ptW > maxPt.width || ptH > maxPt.height {
                let line = "\(ts) read \(surface.rawValue)=rejected-oversized(\(pxW)x\(pxH)px,\(Int(round(ptW)))x\(Int(round(ptH)))pt@\(Int(image.scale))x,\(data.count)B,os=\(result.status))"
                Self.logger.error("\(line, privacy: .public)")
                _ = keychainWrite(Data(line.utf8), account: diagAccount)
                return (nil, "too big \(pxW)x\(pxH) \(Self.buildTag)")
            }
            let line = "\(ts) read \(surface.rawValue)=ok(\(pxW)x\(pxH)px,\(Int(round(ptW)))x\(Int(round(ptH)))pt@\(Int(image.scale))x,\(data.count)B,os=\(result.status))"
            Self.logger.info("\(line, privacy: .public)")
            _ = keychainWrite(Data(line.utf8), account: diagAccount)
            return (image, "ok \(pxW)x\(pxH) \(data.count / 1024)KB \(Self.buildTag)")
        }
    }

    /// The last component of the bundle id: "tydb" for the app, "live" for the Live Activity extension.
    /// "b" + the last 6 digits of the build, so a screenshot shows which build drew the activity.
    static let buildTag: String = {
        let v = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "b" + String(v.filter(\.isNumber).suffix(6))
    }()

    private static let processTag = Bundle.main.bundleIdentifier?.split(separator: ".").last.map(String.init) ?? "?"

    public func liveActivityDiagnosticSummary() -> String {
        lock.withLock {
            let fmt = keychainRead(account: Account.liveActivityFormatVersion).data
                .flatMap { String(data: $0, encoding: .utf8) } ?? "0"
            let writeDiag = keychainRead(account: Account.liveActivityWriteDiag).data
                .flatMap { String(data: $0, encoding: .utf8) }
            let readDiag = keychainRead(account: Account.liveActivityReadDiag).data
                .flatMap { String(data: $0, encoding: .utf8) }
            let islandReadDiag = keychainRead(account: Account.liveActivityReadDiagIsland).data
                .flatMap { String(data: $0, encoding: .utf8) }
            // A missing read line has two causes the report cannot separate: the extension never
            // rendered, or it read but could not write its line to the shared Keychain (which itself
            // points at Keychain access). Say so rather than leave a silent gap.
            let none = "none (not rendered, or the extension cannot write the shared Keychain)"
            return [
                "fmt=v\(fmt)",
                writeDiag ?? "write=none",
                readDiag ?? "read lockScreen=\(none)",
                islandReadDiag ?? "read expandedIsland=\(none)",
            ].joined(separator: " | ")
        }
    }

    public func deleteLiveActivityImage() {
        Self.deleteGroupImages()
        lock.withLock {
            keychainDelete(account: Account.liveActivityImage)
            keychainDelete(account: Account.liveActivityIslandImage)
        }
    }

    public func clearLiveActivityData() {
        Self.deleteGroupImages()
        lock.withLock {
            keychainDelete(account: Account.liveActivityImage)
            keychainDelete(account: Account.liveActivityIslandImage)
            keychainDelete(account: Account.liveActivityMeme)
        }
    }

    // MARK: - Shared meme batch & pinned widget meme

    public var sharedMemeBatch: [CachedMeme] {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.sharedMemeBatch).data,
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
                    _ = keychainWrite(data, account: Account.sharedMemeBatch)
                }
            }
        }
    }

    public var pinnedWidgetMemeId: String? {
        get {
            lock.withLock {
                guard let data = keychainRead(account: Account.pinnedWidgetMemeId).data,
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
                    _ = keychainWrite(Data(newValue.utf8), account: Account.pinnedWidgetMemeId)
                } else {
                    keychainDelete(account: Account.pinnedWidgetMemeId)
                }
            }
        }
    }

    // MARK: - Downsampling helpers



    /// Downsamples image data so that the resulting JPEG fits strictly inside `surface.maxPixelSize`
    /// (both width AND height, preserving aspect ratio with zero cropping and applying EXIF orientation).
    public static func downsampleForLiveActivity(
        data: Data,
        surface: LiveActivitySurface,
        quality: CGFloat = liveActivityImageQuality
    ) -> (jpeg: Data, aspectRatio: Double, pixelWidth: Int, pixelHeight: Int)? {
        let maxW = Int(surface.maxPixelSize.width)
        let maxH = Int(surface.maxPixelSize.height)
        return downsampleToFitBox(data: data, maxWidth: maxW, maxHeight: maxH, quality: quality)
    }

    /// Downsamples image data to fit strictly inside `maxWidth × maxHeight` pixels (uncropped).
    public static func downsampleToFitBox(
        data: Data,
        maxWidth: Int,
        maxHeight: Int,
        quality: CGFloat = liveActivityImageQuality
    ) -> (jpeg: Data, aspectRatio: Double, pixelWidth: Int, pixelHeight: Int)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }

        // Read oriented source dimensions to compute exact fitted longest edge.
        let (srcW, srcH) = orientedPixelDimensions(of: source)
        let targetMaxEdge: Int
        if srcW > 0, srcH > 0 {
            let scale = min(Double(maxWidth) / Double(srcW), Double(maxHeight) / Double(srcH), 1.0)
            let fitW = max(1, Int(floor(Double(srcW) * scale)))
            let fitH = max(1, Int(floor(Double(srcH) * scale)))
            targetMaxEdge = max(fitW, fitH)
        } else {
            targetMaxEdge = min(maxWidth, maxHeight)
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard var cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        // Hard clamp in case ImageIO rounded 1px above either bound.
        if cgImage.width > maxWidth || cgImage.height > maxHeight {
            let clampScale = min(Double(maxWidth) / Double(cgImage.width), Double(maxHeight) / Double(cgImage.height))
            let clampedW = max(1, min(maxWidth, Int(floor(Double(cgImage.width) * clampScale))))
            let clampedH = max(1, min(maxHeight, Int(floor(Double(cgImage.height) * clampScale))))
            if let resized = redrawCGImage(cgImage, width: clampedW, height: clampedH) {
                cgImage = resized
            }
        }

        let aspect = cgImage.height > 0 ? Double(cgImage.width) / Double(cgImage.height) : 1.0
        let uiImage = UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
        guard let jpeg = uiImage.jpegData(compressionQuality: quality) else { return nil }
        return (jpeg, aspect, cgImage.width, cgImage.height)
    }

    private static func orientedPixelDimensions(of source: CGImageSource) -> (Int, Int) {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return (0, 0)
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        // EXIF orientations 5..8 rotate 90°/270° and swap width & height.
        if (5...8).contains(orientation) {
            return (h, w)
        }
        return (w, h)
    }

    private static func redrawCGImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func pixelDimensions(of data: Data) -> (w: Int, h: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return (0, 0) }
        return orientedPixelDimensions(of: source)
    }

    private static func diagTimestamp() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }

    // MARK: - Keychain primitives (matches ShareQueue.swift pattern)

    @discardableResult
    private func keychainWrite(_ data: Data, account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil)
    }

    private func keychainRead(account: String) -> (data: Data?, status: OSStatus) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &ref)
        return (status == errSecSuccess ? (ref as? Data) : nil, status)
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
