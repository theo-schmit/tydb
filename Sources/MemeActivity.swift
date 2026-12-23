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

    private let store: WidgetSharedStore
    private let session: URLSession

    public init(store: WidgetSharedStore = .shared, session: URLSession = .shared) {
        self.store = store
        self.session = session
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

        let meme = try await pickNextMeme(excluding: nil)
        let version = await downloadAndStoreCompactThumbnail(for: meme) ?? store.liveActivityImageVersion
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
    /// Uses the cached batch first and refills from `/api/widget?count=8` when `<= 2` unused remain.
    /// Keeps the current meme unchanged if offline and no replacement can be loaded.
    public func reroll() async {
        let activities = Activity<MemeActivityAttributes>.activities
        let currentId = activities.first?.content.state.memeId ?? store.liveActivityMeme?.id

        guard let next = try? await pickNextMeme(excluding: currentId),
              next.id != currentId else {
            return
        }

        guard let version = await downloadAndStoreCompactThumbnail(for: next) else {
            // Offline or thumbnail unavailable: keep current meme unchanged.
            return
        }

        store.liveActivityMeme = next
        let newState = MemeActivityAttributes.ContentState(
            memeId: next.id,
            title: next.title,
            mediaType: next.mediaType.rawValue,
            url: next.url,
            imageVersion: version
        )
        let content = ActivityContent(state: newState, staleDate: nil)
        for activity in activities {
            await activity.update(content)
        }
    }

    // MARK: - Batch selection & network

    private func pickNextMeme(excluding currentId: String?) async throws -> CachedMeme {
        var batch = store.sharedMemeBatch
        var candidates = batch.filter { $0.id != currentId }

        if candidates.isEmpty {
            let fresh = try await fetchFreshBatch(count: 8)
            batch = fresh
            candidates = fresh.filter { $0.id != currentId }
        }

        guard let chosen = candidates.first else {
            throw URLError(.cannotLoadFromNetwork)
        }

        // Rotate chosen to the back of the batch so subsequent rerolls walk through all items without repeating.
        var remaining = batch.filter { $0.id != chosen.id && $0.id != currentId }
        if remaining.count <= 2 {
            // Refill when running low; if offline, keep the remaining cached items.
            if let refilled = try? await fetchFreshBatch(count: 8), !refilled.isEmpty {
                let refilledOthers = refilled.filter { $0.id != chosen.id }
                store.sharedMemeBatch = refilledOthers + [chosen]
                return chosen
            }
        }
        if let currentId, let cur = batch.first(where: { $0.id == currentId }) {
            remaining.append(cur)
        }
        remaining.append(chosen)
        store.sharedMemeBatch = remaining
        return chosen
    }

    public func fetchFreshBatch(count: Int = 8) async throws -> [CachedMeme] {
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
                aspectRatio: 1.0
            )
        }
        if !memes.isEmpty {
            store.sharedMemeBatch = memes
        }
        return memes
    }

    private func downloadAndStoreCompactThumbnail(for meme: CachedMeme) async -> Int? {
        guard let url = URL(string: meme.thumbnailUrl) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let result = WidgetSharedStore.downsampleToJPEG(
                data: data,
                maxPixelSize: WidgetSharedStore.liveActivityImageMaxPixels,
                quality: WidgetSharedStore.liveActivityImageQuality
              ) else {
            return nil
        }

        // Update aspectRatio on stored meme if we learned the real image aspect.
        let updated = CachedMeme(
            id: meme.id,
            title: meme.title,
            mediaType: meme.mediaType,
            thumbnailUrl: meme.thumbnailUrl,
            url: meme.url,
            aspectRatio: result.aspectRatio
        )
        store.liveActivityMeme = updated
        return store.saveLiveActivityImageData(result.jpeg)
    }
}
