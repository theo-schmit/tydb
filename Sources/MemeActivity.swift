import ActivityKit
import Foundation
import UIKit
import WidgetKit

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
        /// Whether to display the meme title above the image (synced with `MemeWidgetStore.showWidgetTitle`).
        /// Optional for backward compatibility with states decoded from older builds (`nil` = `true`).
        public var showTitle: Bool?
        /// A tiny JPEG of the meme carried inside the activity's own data. The Live Activity draws in a
        /// sandbox that cannot reach the Keychain on device (it reads fail with -25291, errSecNotAvailable),
        /// but this state always arrives, so the image comes with the title. Apple caps attributes + state
        /// at 4 KB combined; `withInlineThumb` keeps the encoded state under `inlineStateBudget`.
        public var thumb: Data?

        public var effectiveShowTitle: Bool { showTitle ?? true }

        public init(
            memeId: String,
            title: String,
            mediaType: String,
            url: String,
            imageVersion: Int,
            showTitle: Bool? = nil,
            thumb: Data? = nil
        ) {
            self.memeId = memeId
            self.title = title
            self.mediaType = mediaType
            self.url = url
            self.imageVersion = imageVersion
            self.showTitle = showTitle
            self.thumb = thumb
        }

        /// Encoded-state ceiling, leaving room under Apple's 4 KB for the (empty) attributes and framing.
        public static let inlineStateBudget = 3_600

        /// This state plus the largest inline thumbnail of `jpeg` (180 px tall down to 72) whose encoded
        /// state, measured with the real encoder (base64 + escaped slashes), stays within budget.
        public func withInlineThumb(from jpeg: Data?) -> Self {
            var out = self
            out.thumb = nil
            guard let jpeg else { return out }
            for height in [240, 200, 180, 150, 128, 108, 90, 72] {
                guard let base = WidgetSharedStore.downsampleToFitBox(
                    data: jpeg, maxWidth: height * 2, maxHeight: height, quality: 0.9
                )?.jpeg else { continue }
                // ponytail: JPEG only. HEIC fits about twice the detail but may need a hardware decoder the
                // Live Activity sandbox lacks; try it once JPEG is proven on device.
                let encodings = [0.6, 0.45, 0.3].compactMap { UIImage(data: base)?.jpegData(compressionQuality: $0) }
                for small in encodings {
                    var candidate = self
                    candidate.thumb = small
                    if let encoded = try? JSONEncoder().encode(candidate), encoded.count <= Self.inlineStateBudget {
                        return candidate
                    }
                }
            }
            return out
        }
    }

    public init() {}
}

/// Manages starting, stopping, refreshing, and rerolling the Lock Screen / Dynamic Island Meme Live Activity.
/// Coexists independently with `DownloadAttributes` / `DownloadLiveActivity`.
public final class MemeLiveActivityManager: @unchecked Sendable {
    public static let shared = MemeLiveActivityManager()

    private static let userAgent = "tyDB-iOS/1"
    private static let batchCount = 12
    /// Lock Screen Live Activities are wide (~2.2:1 at 160pt height). Prefer wide or square memes
    /// (`width / height >= 0.85`) so the meme fills the Lock Screen banner dramatically; fall back
    /// to any meme if none in the batch qualify.
    public static let preferredLockScreenMinAspect: Double = 0.85

    private let store: WidgetSharedStore
    private let widgetStore: MemeWidgetStore
    private let session: URLSession
    private let prefetchCacheDir: URL
    private let legacyPrefetchCacheDir: URL

    public init(
        store: WidgetSharedStore = .shared,
        widgetStore: MemeWidgetStore = .shared,
        session: URLSession = .shared,
        prefetchCacheDir: URL? = nil
    ) {
        self.store = store
        self.widgetStore = widgetStore
        self.session = session
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.legacyPrefetchCacheDir = base.appendingPathComponent("live-activity-prefetch", isDirectory: true)
        if let prefetchCacheDir {
            self.prefetchCacheDir = prefetchCacheDir
        } else {
            self.prefetchCacheDir = base.appendingPathComponent(
                "live-activity-prefetch-v\(WidgetSharedStore.liveActivityImageFormatVersion)",
                isDirectory: true
            )
        }
    }

    /// Removes legacy unversioned `900px` prefetch files and clears pre-v2 Keychain images on upgrade.
    /// Returns `true` when an upgrade migration occurred (so callers know to refresh any running activity).
    @discardableResult
    public func migrateIfNeeded() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: legacyPrefetchCacheDir.path) {
            try? fm.removeItem(at: legacyPrefetchCacheDir)
        }
        guard store.liveActivityFormatVersion < WidgetSharedStore.liveActivityImageFormatVersion else {
            return false
        }
        store.deleteLiveActivityImage()
        if fm.fileExists(atPath: prefetchCacheDir.path) {
            try? fm.removeItem(at: prefetchCacheDir)
        }
        store.liveActivityFormatVersion = WidgetSharedStore.liveActivityImageFormatVersion
        return true
    }

    public var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    public var hasActiveActivity: Bool {
        !Activity<MemeActivityAttributes>.activities.isEmpty
    }

    /// Starts the Lock Screen meme Live Activity with the meme everyone sees now.
    /// Returns `false` if Live Activities are disabled in iOS Settings.
    @discardableResult
    public func start() async throws -> Bool {
        guard areActivitiesEnabled else {
            return false
        }
        _ = migrateIfNeeded()

        let picked: PickedMeme
        var isShared = true
        do {
            let sharedMeme: CachedMeme
            if let saved = widgetStore.sharedState,
               saved.isFresh(at: .now),
               widgetStore.hasCachedImage(for: saved.shown(at: .now).meme.id) {
                sharedMeme = saved.shown(at: .now).meme
            } else {
                let fetched = try await widgetStore.fetchShared()
                sharedMeme = fetched.shown(at: .now).meme
                WidgetCenter.shared.reloadTimelines(ofKind: MemeWidgetReroll.kind)
            }
            picked = try prepare(sharedMeme)
        } catch is SharedWidgetUnavailable {
            picked = try await pickAndDownloadMeme(excluding: nil)
            isShared = false
        }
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
            imageVersion: version,
            showTitle: widgetStore.showWidgetTitle
        ).withInlineThumb(from: picked.lockJPEG)
        _ = try Activity<MemeActivityAttributes>.request(
            attributes: MemeActivityAttributes(),
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        )
        if !isShared {
            Task.detached(priority: .utility) {
                await self.prefetchNextCandidates(excluding: meme.id)
            }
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
    /// restart automatically if the previous activity expired (e.g. after iOS's 8-hour limit) OR
    /// if we just upgraded from an older image format (so stale/blank activities are replaced).
    public func ensureRunningIfEnabled() async {
        let migrated = migrateIfNeeded()
        guard store.memeLiveActivityEnabled, areActivitiesEnabled else { return }
        guard Activity<MemeActivityAttributes>.activities.isEmpty || migrated else {
            // Still running: catch up with the meme everyone sees now.
            if let state = try? await widgetStore.fetchShared() {
                await sync(to: state.shown(at: .now).meme)
            }
            return
        }
        _ = try? await start()
    }

    /// The Live Activity's version of a shared meme, cut from the image the widget store has on disk.
    private func prepare(_ meme: CachedMeme) throws -> PickedMeme {
        guard meme.mediaType == .image,
              let data = try? Data(contentsOf: widgetStore.imageURL(for: meme.id)),
              let lock = WidgetSharedStore.downsampleForLiveActivity(data: data, surface: .lockScreen),
              let island = WidgetSharedStore.downsampleForLiveActivity(data: data, surface: .expandedIsland) else {
            throw URLError(.cannotDecodeContentData)
        }
        let version = store.saveLiveActivityImages(lockScreenJPEG: lock.jpeg, islandJPEG: island.jpeg, memeID: meme.id)
        return PickedMeme(meme: meme, imageVersion: version, lockJPEG: lock.jpeg)
    }

    /// Puts the widget's current shared meme on every running Meme Live Activity that shows another one.
    /// Strictly image-only; no-op when no activity is running or it already displays this meme.
    public func sync(to meme: CachedMeme) async {
        guard meme.mediaType == .image else { return }
        let stale = Activity<MemeActivityAttributes>.activities.filter { $0.content.state.memeId != meme.id }
        guard !stale.isEmpty, let picked = try? prepare(meme) else { return }
        store.liveActivityMeme = meme
        let state = MemeActivityAttributes.ContentState(
            memeId: meme.id,
            title: meme.title,
            mediaType: meme.mediaType.rawValue,
            url: meme.url,
            imageVersion: picked.imageVersion,
            showTitle: widgetStore.showWidgetTitle
        ).withInlineThumb(from: picked.lockJPEG)
        for activity in stale {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    /// Re-pushes the current `showWidgetTitle` preference to any running Meme Live Activities immediately.
    public func refreshDisplayPreference() async {
        let showTitle = widgetStore.showWidgetTitle
        for activity in Activity<MemeActivityAttributes>.activities {
            var updated = activity.content.state
            guard updated.showTitle != showTitle else { continue }
            updated.showTitle = showTitle
            await activity.update(ActivityContent(state: updated, staleDate: nil))
        }
    }

    /// The version currently displayed on the running Live Activity, so a reroll catches up if behind
    /// rather than skipping an unseen meme.
    func displayedSharedVersion(
        activeMemeId: String? = Activity<MemeActivityAttributes>.activities.first?.content.state.memeId,
        now: Date = .now
    ) -> Int? {
        guard let saved = widgetStore.sharedState else { return nil }
        let shownId = activeMemeId ?? store.liveActivityMeme?.id
        if let shownId, shownId == saved.next?.id { return saved.version + 1 }
        if let shownId, shownId == saved.meme.id { return saved.version }
        return saved.shown(at: now).version
    }

    /// Asks for a new meme for everyone and shows it here and on the widgets; offline nothing changes.
    /// On a server without the shared widget, swaps to another meme on this phone only:
    /// uses the versioned prefetch cache first and refills from `/api/widget?count=12` when `<= 2`
    /// unused remain. Keeps the current meme unchanged if offline and no replacement can be loaded.
    public func reroll() async {
        _ = migrateIfNeeded()
        do {
            let state = try await widgetStore.rerollShared(seen: displayedSharedVersion())
            await sync(to: state.meme)
            WidgetCenter.shared.reloadTimelines(ofKind: MemeWidgetReroll.kind)
            return
        } catch is SharedWidgetUnavailable {
        } catch {
            return
        }

        let activities = Activity<MemeActivityAttributes>.activities
        let currentId = activities.first?.content.state.memeId ?? store.liveActivityMeme?.id

        // Fast-path: if we already pre-cached surface-sized JPEGs on disk for a different meme,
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
            ).withInlineThumb(from: fastPicked.lockJPEG)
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
        ).withInlineThumb(from: picked.lockJPEG)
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
        var lockJPEG: Data? = nil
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

        // Pick the first candidate whose thumbnail downloads cleanly (the left-media layout renders
        // tall, square, and wide memes uncropped and cleanly).
        var winner: (meme: CachedMeme, lockJPEG: Data, islandJPEG: Data)?
        var learnedAspects: [String: Double] = [:]

        for candidate in candidates.prefix(6) {
            guard let downloaded = await downloadCompactThumbnails(for: candidate) else {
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
            winner = (updatedMeme, downloaded.lockJPEG, downloaded.islandJPEG)
            break
        }

        guard let winner else {
            throw URLError(.cannotLoadFromNetwork)
        }

        let version = store.saveLiveActivityImages(
            lockScreenJPEG: winner.lockJPEG,
            islandJPEG: winner.islandJPEG,
            memeID: winner.meme.id
        )

        // Update learned aspect ratios in the batch and take the used memes out, so it never loops.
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

        let remaining = updatedBatch.filter { $0.id != winner.meme.id && $0.id != currentId }
        if remaining.count <= 2 {
            if let refilled = try? await fetchFreshBatch(count: Self.batchCount), !refilled.isEmpty {
                let refilledOthers = refilled.filter { $0.id != winner.meme.id }
                store.sharedMemeBatch = refilledOthers
                return PickedMeme(meme: winner.meme, imageVersion: version, lockJPEG: winner.lockJPEG)
            }
        }
        store.sharedMemeBatch = remaining
        return PickedMeme(meme: winner.meme, imageVersion: version, lockJPEG: winner.lockJPEG)
    }

    private func prefetchLockURL(for id: String) -> URL {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        return prefetchCacheDir.appendingPathComponent("\(safeID).lock.jpg")
    }

    private func prefetchIslandURL(for id: String) -> URL {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        return prefetchCacheDir.appendingPathComponent("\(safeID).island.jpg")
    }

    private func pickFromPrefetchCache(excluding currentId: String?) -> PickedMeme? {
        let batch = store.sharedMemeBatch
        let candidates = batch.filter { $0.id != currentId }

        for candidate in candidates {
            let lockURL = prefetchLockURL(for: candidate.id)
            let islandURL = prefetchIslandURL(for: candidate.id)
            guard let lockJPEG = try? Data(contentsOf: lockURL), !lockJPEG.isEmpty,
                  let islandJPEG = try? Data(contentsOf: islandURL), !islandJPEG.isEmpty else {
                continue
            }
            let version = store.saveLiveActivityImages(lockScreenJPEG: lockJPEG, islandJPEG: islandJPEG, memeID: candidate.id)
            // Used up: `prefetchNextCandidates` gets a new batch when few are left.
            store.sharedMemeBatch = batch.filter { $0.id != candidate.id && $0.id != currentId }
            return PickedMeme(meme: candidate, imageVersion: version, lockJPEG: lockJPEG)
        }
        return nil
    }

    /// Background prefetch of up to 4 ready surface-sized JPEGs so subsequent Reroll taps swap with zero network wait.
    public func prefetchNextCandidates(excluding currentId: String?) async {
        _ = migrateIfNeeded()
        try? FileManager.default.createDirectory(at: prefetchCacheDir, withIntermediateDirectories: true)
        var batch = store.sharedMemeBatch
        if batch.count <= 3, let fresh = try? await fetchFreshBatch(count: Self.batchCount), !fresh.isEmpty {
            batch = fresh
        }
        let targets = batch
            .filter { $0.id != currentId }
            .prefix(4)

        var learnedAspects: [String: Double] = [:]
        for item in targets {
            let lockURL = prefetchLockURL(for: item.id)
            let islandURL = prefetchIslandURL(for: item.id)
            if FileManager.default.fileExists(atPath: lockURL.path),
               FileManager.default.fileExists(atPath: islandURL.path) {
                continue
            }
            if let downloaded = await downloadCompactThumbnails(for: item) {
                try? downloaded.lockJPEG.write(to: lockURL, options: .atomic)
                try? downloaded.islandJPEG.write(to: islandURL, options: .atomic)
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

    public func fetchFreshBatch(count: Int = 12) async throws -> [CachedMeme] {
        guard let url = URL(string: "\(MemeWidgetStore.apiBaseURL)?count=\(count)") else {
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
        let memes = decoded.items.filter { $0.mediaType == "image" }.map { item in
            CachedMeme(
                id: item.id,
                title: item.title,
                mediaType: .image,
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

    private func downloadCompactThumbnails(
        for meme: CachedMeme
    ) async -> (lockJPEG: Data, islandJPEG: Data, aspectRatio: Double)? {
        guard let url = URL(string: meme.thumbnailUrl) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let lock = WidgetSharedStore.downsampleForLiveActivity(data: data, surface: .lockScreen),
              let island = WidgetSharedStore.downsampleForLiveActivity(data: data, surface: .expandedIsland) else {
            return nil
        }

        return (lock.jpeg, island.jpeg, lock.aspectRatio)
    }
}
