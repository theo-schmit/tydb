import ActivityKit
import Foundation
import UIKit

/// Shared by `tyDB` (starts/updates/ends) and `tyDBLive` (renders + rerolls).
/// Keep `ContentState` tiny (< 300 bytes, well under ActivityKit's 4 KB cap).
/// Image bytes are NEVER stored here; the single compact thumbnail lives in Keychain (`"live-activity-image"`).
public struct MemeActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var memeId: String
        public var title: String
        public var mediaType: String   // "image" | "video"
        public var url: String
        public var imageVersion: Int

        public init(
            memeId: String,
            title: String,
            mediaType: String,
            url: String,
            imageVersion: Int
        ) {
            self.memeId = memeId
            self.title = title
            self.mediaType = mediaType
            self.url = url
            self.imageVersion = imageVersion
        }
    }

    public init() {}
}

/// Manages starting, stopping, refreshing, and rerolling the Lock Screen / Dynamic Island Meme Live Activity.
/// Coexists independently with `DownloadAttributes` / `DownloadLiveActivity`.
public final class MemeLiveActivityManager: @unchecked Sendable {
    public static let shared = MemeLiveActivityManager()

    private static let apiBaseURL = "https://memes.marcomiralles.com/api/widget"
    private static let userAgent = "tyDB-iOS/1"
    private static let batchCount = 12
    /// Lock Screen Live Activities are wide (~2.2:1 at 160pt height). Prefer wide or square memes
    /// (`width / height >= 0.85`) so the meme fills the Lock Screen banner dramatically; fall back
    /// to any meme if none in the batch qualify.
    public static let preferredLockScreenMinAspect: Double = 0.85

    private let store: WidgetSharedStore
    private let session: URLSession
    private let prefetchCacheDir: URL

    public init(
        store: WidgetSharedStore = .shared,
        session: URLSession = .shared,
        prefetchCacheDir: URL? = nil
    ) {
        self.store = store
        self.session = session
        if let prefetchCacheDir {
            self.prefetchCacheDir = prefetchCacheDir
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.prefetchCacheDir = base.appendingPathComponent("live-activity-prefetch", isDirectory: true)
        }
    }

    public var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    public var hasActiveActivity: Bool {
        !Activity<MemeActivityAttributes>.activities.isEmpty
    }

    /// Starts the Lock Screen meme Live Activity with a fresh random meme.
    /// Returns `false` if Live Activities are disabled in iOS Settings.
    @discardableResult
    public func startRandomMeme() async throws -> Bool {
        guard areActivitiesEnabled else {
            return false
        }

        let picked = try await pickAndDownloadMeme(excluding: nil)
        let meme = picked.meme
        let version = picked.imageVersion
        store.liveActivityMeme = meme

        // End any existing Meme Live Activities first so we never duplicate.
        for existing in Activity<MemeActivityAttributes>.activities {
            await existing.end(nil, dismissalPolicy: .immediate)
        }

        let state = MemeActivityAttributes.ContentState(
            memeId: meme.id,
            title: meme.title,
            mediaType: meme.mediaType.rawValue,
            url: meme.url,
            imageVersion: version
        )
        _ = try Activity<MemeActivityAttributes>.request(
            attributes: MemeActivityAttributes(),
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        )
        Task.detached(priority: .utility) {
            await self.prefetchNextCandidates(excluding: meme.id)
        }
        return true
    }

    /// Ends all active Meme Live Activities immediately and deletes the thumbnail from Keychain.
    public func stopAll() async {
        for activity in Activity<MemeActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        store.clearLiveActivityData()
    }

    /// Called when the app becomes active: if the user enabled the Live Activity and iOS allows it,
    /// restart automatically if the previous activity expired (e.g. after iOS's 8-hour limit).
    public func ensureRunningIfEnabled() async {
        guard store.memeLiveActivityEnabled, areActivitiesEnabled else { return }
        guard Activity<MemeActivityAttributes>.activities.isEmpty else { return }
        _ = try? await startRandomMeme()
    }

    /// Swaps all active Meme Live Activities to a different meme (never repeating the current one).
    /// Prefers wide or square memes (`aspectRatio >= 0.85`) for the landscape Lock Screen banner,
    /// falling back to any available meme if none match. Uses the cached batch first and refills
    /// from `/api/widget?count=12` when `<= 2` unused remain.
    /// Keeps the current meme unchanged if offline and no replacement can be loaded.
    public func reroll() async {
        let activities = Activity<MemeActivityAttributes>.activities
        let currentId = activities.first?.content.state.memeId ?? store.liveActivityMeme?.id

        // Fast-path: if we already pre-cached a 900px JPEG on disk for a different meme,
        // swap immediately with ZERO network I/O and prefetch more in the background.
        if let fastPicked = pickFromPrefetchCache(excluding: currentId) {
            let next = fastPicked.meme
            store.liveActivityMeme = next
            let newState = MemeActivityAttributes.ContentState(
                memeId: next.id,
                title: next.title,
                mediaType: next.mediaType.rawValue,
                url: next.url,
                imageVersion: fastPicked.imageVersion
            )
            let content = ActivityContent(state: newState, staleDate: nil)
            for activity in activities {
                await activity.update(content)
            }
            Task.detached(priority: .utility) {
                await self.prefetchNextCandidates(excluding: next.id)
            }
            return
        }

        guard let picked = try? await pickAndDownloadMeme(excluding: currentId),
              picked.meme.id != currentId else {
            return
        }

        let next = picked.meme
        store.liveActivityMeme = next
        let newState = MemeActivityAttributes.ContentState(
            memeId: next.id,
            title: next.title,
            mediaType: next.mediaType.rawValue,
            url: next.url,
            imageVersion: picked.imageVersion
        )
        let content = ActivityContent(state: newState, staleDate: nil)
        for activity in activities {
            await activity.update(content)
        }
        Task.detached(priority: .utility) {
            await self.prefetchNextCandidates(excluding: next.id)
        }
    }

    // MARK: - Batch selection & network

    private struct PickedMeme {
        let meme: CachedMeme
        let imageVersion: Int
    }

    private func pickAndDownloadMeme(excluding currentId: String?) async throws -> PickedMeme {
        var batch = store.sharedMemeBatch
        var candidates = batch.filter { $0.id != currentId }

        if candidates.isEmpty {
            let fresh = try await fetchFreshBatch(count: Self.batchCount)
            batch = fresh
            candidates = fresh.filter { $0.id != currentId }
        }

        guard !candidates.isEmpty else {
            throw URLError(.cannotLoadFromNetwork)
        }

        // Order candidates so items already known to be wide/square (`aspectRatio >= 0.85`) come first.
        // Note: freshly fetched items from `/api/widget` start with `aspectRatio == 0` (unknown) until
        // their thumbnail is downloaded, while items cached by `MemeWidgetStore` carry their real aspect.
        let orderedCandidates = candidates.sorted { lhs, rhs in
            let lhsRank = candidateRank(for: lhs.aspectRatio)
            let rhsRank = candidateRank(for: rhs.aspectRatio)
            return lhsRank < rhsRank
        }

        // Probe up to 6 candidates to find a wide/square meme (`aspectRatio >= 0.85`).
        // Keep the first valid download as fallback in case every candidate in the batch is tall.
        var fallback: (meme: CachedMeme, jpeg: Data)?
        var chosen: (meme: CachedMeme, jpeg: Data)?
        var learnedAspects: [String: Double] = [:]

        for candidate in orderedCandidates.prefix(6) {
            guard let downloaded = await downloadCompactThumbnail(for: candidate) else {
                continue
            }
            learnedAspects[candidate.id] = downloaded.aspectRatio
            let updatedMeme = CachedMeme(
                id: candidate.id,
                title: candidate.title,
                mediaType: candidate.mediaType,
                thumbnailUrl: candidate.thumbnailUrl,
                url: candidate.url,
                aspectRatio: downloaded.aspectRatio
            )
            if fallback == nil {
                fallback = (updatedMeme, downloaded.jpeg)
            }
            if downloaded.aspectRatio >= Self.preferredLockScreenMinAspect {
                chosen = (updatedMeme, downloaded.jpeg)
                break
            }
        }

        guard let winner = chosen ?? fallback else {
            throw URLError(.cannotLoadFromNetwork)
        }

        let version = store.saveLiveActivityImageData(winner.jpeg)

        // Update learned aspect ratios in the batch and rotate the chosen meme to the back.
        let updatedBatch = batch.map { item -> CachedMeme in
            if let aspect = learnedAspects[item.id] {
                return CachedMeme(
                    id: item.id,
                    title: item.title,
                    mediaType: item.mediaType,
                    thumbnailUrl: item.thumbnailUrl,
                    url: item.url,
                    aspectRatio: aspect
                )
            }
            return item
        }

        var remaining = updatedBatch.filter { $0.id != winner.meme.id && $0.id != currentId }
        if remaining.count <= 2 {
            if let refilled = try? await fetchFreshBatch(count: Self.batchCount), !refilled.isEmpty {
                let refilledOthers = refilled.filter { $0.id != winner.meme.id }
                store.sharedMemeBatch = refilledOthers + [winner.meme]
                return PickedMeme(meme: winner.meme, imageVersion: version)
            }
        }
        if let currentId, let cur = updatedBatch.first(where: { $0.id == currentId }) {
            remaining.append(cur)
        }
        remaining.append(winner.meme)
        store.sharedMemeBatch = remaining
        return PickedMeme(meme: winner.meme, imageVersion: version)
    }

    private func prefetchFileURL(for id: String) -> URL {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        return prefetchCacheDir.appendingPathComponent("\(safeID).jpg")
    }

    private func pickFromPrefetchCache(excluding currentId: String?) -> PickedMeme? {
        let batch = store.sharedMemeBatch
        let candidates = batch
            .filter { $0.id != currentId }
            .sorted { candidateRank(for: $0.aspectRatio) < candidateRank(for: $1.aspectRatio) }

        for candidate in candidates {
            let fileURL = prefetchFileURL(for: candidate.id)
            guard let jpeg = try? Data(contentsOf: fileURL), !jpeg.isEmpty else { continue }
            let version = store.saveLiveActivityImageData(jpeg)
            // Rotate chosen to back of batch so rapid taps never repeat.
            var remaining = batch.filter { $0.id != candidate.id && $0.id != currentId }
            if let currentId, let cur = batch.first(where: { $0.id == currentId }) {
                remaining.append(cur)
            }
            remaining.append(candidate)
            store.sharedMemeBatch = remaining
            return PickedMeme(meme: candidate, imageVersion: version)
        }
        return nil
    }

    /// Background prefetch of up to 4 ready 900px JPEGs so subsequent Reroll taps swap with zero network wait.
    public func prefetchNextCandidates(excluding currentId: String?) async {
        try? FileManager.default.createDirectory(at: prefetchCacheDir, withIntermediateDirectories: true)
        var batch = store.sharedMemeBatch
        if batch.count <= 3, let fresh = try? await fetchFreshBatch(count: Self.batchCount), !fresh.isEmpty {
            batch = fresh
        }
        let targets = batch
            .filter { $0.id != currentId }
            .sorted { candidateRank(for: $0.aspectRatio) < candidateRank(for: $1.aspectRatio) }
            .prefix(4)

        var learnedAspects: [String: Double] = [:]
        for item in targets {
            let fileURL = prefetchFileURL(for: item.id)
            if FileManager.default.fileExists(atPath: fileURL.path) { continue }
            if let downloaded = await downloadCompactThumbnail(for: item) {
                try? downloaded.jpeg.write(to: fileURL, options: .atomic)
                learnedAspects[item.id] = downloaded.aspectRatio
            }
        }
        if !learnedAspects.isEmpty {
            let updated = store.sharedMemeBatch.map { item -> CachedMeme in
                if let aspect = learnedAspects[item.id] {
                    return CachedMeme(
                        id: item.id,
                        title: item.title,
                        mediaType: item.mediaType,
                        thumbnailUrl: item.thumbnailUrl,
                        url: item.url,
                        aspectRatio: aspect
                    )
                }
                return item
            }
            store.sharedMemeBatch = updated
        }
    }

    private func candidateRank(for aspectRatio: Double) -> Int {
        if aspectRatio >= Self.preferredLockScreenMinAspect { return 0 } // known wide/square
        if aspectRatio <= 0 { return 1 }                                 // unknown (needs probe)
        return 2                                                         // known tall
    }

    public func fetchFreshBatch(count: Int = 12) async throws -> [CachedMeme] {
        guard let url = URL(string: "\(Self.apiBaseURL)?count=\(count)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        struct APIResponse: Decodable {
            struct Item: Decodable {
                let id: String
                let title: String
                let mediaType: String
                let thumbnailUrl: String
                let url: String
            }
            let items: [Item]
        }

        let decoded = try JSONDecoder().decode(APIResponse.self, from: data)
        let memes = decoded.items.map { item in
            CachedMeme(
                id: item.id,
                title: item.title,
                mediaType: item.mediaType == "video" ? .video : .image,
                thumbnailUrl: item.thumbnailUrl,
                url: item.url,
                aspectRatio: 0 // unknown until thumbnail is downloaded
            )
        }
        if !memes.isEmpty {
            store.sharedMemeBatch = memes
        }
        return memes
    }

    private func downloadCompactThumbnail(for meme: CachedMeme) async -> (jpeg: Data, aspectRatio: Double)? {
        guard let url = URL(string: meme.thumbnailUrl) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }

        return WidgetSharedStore.downsampleToJPEG(
            data: data,
            maxPixelSize: WidgetSharedStore.liveActivityImageMaxPixels,
            quality: WidgetSharedStore.liveActivityImageQuality
        )
    }
}
