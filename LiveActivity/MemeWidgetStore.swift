import Foundation
import ImageIO
import UIKit

/// The meme everybody's widget shows, as `/api/widget/current` last gave it (one per version, for an
/// hour or until anyone rerolls), and the one that follows it.
public struct SharedWidgetState: Codable, Equatable, Sendable {
    public let meme: CachedMeme
    public let next: CachedMeme?
    public let version: Int
    /// The server's clock when it answered. Only compared with other server times.
    public let serverNow: Date
    /// This phone's clock at that moment, and how long the meme had left by the server's: together they
    /// give the switch in phone time, however wrong the phone's clock is.
    public let receivedAt: Date
    public let remaining: TimeInterval

    public var switchesAt: Date { receivedAt.addingTimeInterval(remaining) }

    /// What the widget is showing: on the hour it switches to `next` by itself, which is the next version.
    public func shown(at now: Date) -> (meme: CachedMeme, version: Int) {
        if now >= switchesAt, let next { return (next, version + 1) }
        return (meme, version)
    }

    /// Just received (by a reroll, or by another size of the widget): no reason to ask again.
    public func isFresh(at now: Date) -> Bool { abs(now.timeIntervalSince(receivedAt)) < 5 }
}

/// One top-of-hour (`:00`) slot in the pre-scheduled shared widget timeline.
public struct SharedWidgetSlot: Codable, Equatable, Sendable {
    public let meme: CachedMeme
    public let version: Int
    public let slotStart: Date
    public let expiresAt: Date

    public init(meme: CachedMeme, version: Int, slotStart: Date, expiresAt: Date) {
        self.meme = meme
        self.version = version
        self.slotStart = slotStart
        self.expiresAt = expiresAt
    }
}

/// Multi-hour shared widget timeline from `/api/widget/timeline?hours=12`, stored in the App Group
/// so WidgetKit can flip locally on every `:00` boundary for up to 12 hours without network wakes.
public struct SharedWidgetTimelineState: Codable, Equatable, Sendable {
    public let slots: [SharedWidgetSlot]
    /// The server's clock when it answered.
    public let serverNow: Date
    /// This phone's clock at that moment. Paired with `serverNow`, maps server timestamps onto
    /// phone time regardless of clock skew.
    public let receivedAt: Date

    public init(slots: [SharedWidgetSlot], serverNow: Date, receivedAt: Date) {
        self.slots = slots
        self.serverNow = serverNow
        self.receivedAt = receivedAt
    }

    /// Maps a server timestamp onto this phone's clock.
    public func localDate(for serverDate: Date) -> Date {
        receivedAt.addingTimeInterval(serverDate.timeIntervalSince(serverNow))
    }

    /// Active slot at `now` (in phone time), or the last slot if all slots have elapsed.
    public func currentSlot(at now: Date) -> SharedWidgetSlot? {
        guard !slots.isEmpty else { return nil }
        let serverTime = serverNow.addingTimeInterval(now.timeIntervalSince(receivedAt))
        return slots.last(where: { $0.slotStart <= serverTime }) ?? slots.first
    }

    /// The currently active slot plus all strictly future slots at `now`.
    public func upcomingSlots(at now: Date) -> [SharedWidgetSlot] {
        guard !slots.isEmpty else { return [] }
        let serverTime = serverNow.addingTimeInterval(now.timeIntervalSince(receivedAt))
        let activeIndex = slots.lastIndex(where: { $0.slotStart <= serverTime }) ?? 0
        return Array(slots[activeIndex...])
    }

    /// Count of strictly future `:00` slots remaining after `now`.
    public func futureSlotCount(at now: Date) -> Int {
        let serverTime = serverNow.addingTimeInterval(now.timeIntervalSince(receivedAt))
        return slots.filter { $0.slotStart > serverTime }.count
    }

    /// Very recently fetched (< 30s) and still stocked with plenty of future hourly slots.
    public func isFresh(at now: Date, minFutureSlots: Int = 6) -> Bool {
        abs(now.timeIntervalSince(receivedAt)) < 30 && futureSlotCount(at: now) >= minFutureSlots
    }

    /// Derives a 2-slot `SharedWidgetState` at `now` so `MemeLiveActivityManager` and
    /// `WidgetHistory` stay 100% consistent with the multi-hour timeline.
    public func asSharedState(at now: Date) -> SharedWidgetState? {
        let upcoming = upcomingSlots(at: now)
        guard let current = upcoming.first else { return nil }
        let next = upcoming.count > 1 ? upcoming[1] : nil
        let localExpiry = localDate(for: current.expiresAt)
        let remaining = min(max(localExpiry.timeIntervalSince(now), 0), 3600)
        let approxServerNow = serverNow.addingTimeInterval(now.timeIntervalSince(receivedAt))
        return SharedWidgetState(
            meme: current.meme,
            next: next?.meme,
            version: current.version,
            serverNow: approxServerNow,
            receivedAt: now,
            remaining: remaining
        )
    }
}

/// The server has no shared widget (yet): behave as before it existed.
public struct SharedWidgetUnavailable: Error {}

public final class MemeWidgetStore: @unchecked Sendable {
    public static let shared = MemeWidgetStore()

    static var apiBaseURL: String {
        #if DEBUG
        // Simulator checks: a local server, set in the App Group by the app's `-tydbWidgetAPI <origin>`.
        if let origin = UserDefaults(suiteName: WidgetSharedStore.appGroupID)?.string(forKey: debugOriginKey) {
            return origin + "/api/widget"
        }
        #endif
        return TyDBSite.url("/api/widget").absoluteString
    }
    static let debugOriginKey = "tydb.debug.widgetAPI"
    public static let maxHistoryCount = 20
    public static let showTitleKey = "tydb.widget.showTitle"
    private static let sharedStateKey = "tydb.widget.shared"
    private static let sharedTimelineKey = "tydb.widget.sharedTimeline"
    private static let sharedHistoryKey = "tydb.widget.sharedHistory"
    private static let hydratedHistoryKey = "tydb.widget.hydratedHistory"
    private static let userAgent = "tyDB-iOS/1"
    /// Downsample ceiling tuned for 12-entry WidgetKit timelines: worst-case 540x540 RGBA is
    /// ~1.11 MiB per entry (~13.4 MiB for 12 entries), staying safely under iOS's 30 MB Jetsam cap.
    static let maxThumbnailPixelSize = 540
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
        userDefaults: UserDefaults? = nil,
        session: URLSession = TyDBSite.session   // keeps the reroll a POST through the domain swap
    ) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSharedStore.appGroupID)
                ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = base.appendingPathComponent("widget-memes", isDirectory: true)
        }
        self.userDefaults = userDefaults
            ?? UserDefaults(suiteName: WidgetSharedStore.appGroupID)
            ?? .standard
        self.session = session
    }

    // MARK: - Display preferences (shared App Group UserDefaults)

    /// Whether Home Screen widgets and the synced Live Activity show the meme title above the image.
    /// Defaults to `true` when unset.
    public var showWidgetTitle: Bool {
        get {
            stateLock.withLock {
                guard userDefaults.object(forKey: Self.showTitleKey) != nil else { return true }
                return userDefaults.bool(forKey: Self.showTitleKey)
            }
        }
        set {
            stateLock.withLock {
                userDefaults.set(newValue, forKey: Self.showTitleKey)
            }
        }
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

            // The one just shown is used up: putting it back is what made rerolls loop the same dozen.
            saveCachedMemes([next] + cached.filter { $0.id != next.id && $0.id != currentId })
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

    // MARK: - The shared meme

    public var sharedState: SharedWidgetState? {
        stateLock.withLock { readSharedState() }
    }

    public var sharedTimelineState: SharedWidgetTimelineState? {
        stateLock.withLock { readSharedTimelineState() }
    }

    private func readSharedState() -> SharedWidgetState? {
        userDefaults.data(forKey: Self.sharedStateKey)
            .flatMap { try? JSONDecoder().decode(SharedWidgetState.self, from: $0) }
    }

    private func readSharedTimelineState() -> SharedWidgetTimelineState? {
        userDefaults.data(forKey: Self.sharedTimelineKey)
            .flatMap { try? JSONDecoder().decode(SharedWidgetTimelineState.self, from: $0) }
    }

    /// Pre-scheduled multi-hour shared timeline from `/api/widget/timeline?hours=12`,
    /// pre-downloading downsampled thumbnails for all upcoming `:00` slots.
    /// Gracefully falls back to `/api/widget/current` if an older server returns `404`.
    public func fetchSharedTimeline(hours: Int = 12) async throws -> SharedWidgetTimelineState {
        let clamped = max(1, min(24, hours))
        var request = URLRequest(url: try Self.apiURL("/timeline?hours=\(clamped)"))
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        let receivedAt = Date.now
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }

        if http.statusCode == 404 {
            // Older server without /api/widget/timeline: fall back cleanly to /api/widget/current.
            // If /api/widget/current also returns 404, fetchShared() throws SharedWidgetUnavailable.
            let current = try await fetchShared()
            let slot0End = current.serverNow.addingTimeInterval(current.remaining)
            let slot0Start = slot0End.addingTimeInterval(-3600)
            var slots = [
                SharedWidgetSlot(
                    meme: current.meme,
                    version: current.version,
                    slotStart: slot0Start,
                    expiresAt: slot0End
                )
            ]
            if let next = current.next {
                slots.append(
                    SharedWidgetSlot(
                        meme: next,
                        version: current.version + 1,
                        slotStart: slot0End,
                        expiresAt: slot0End.addingTimeInterval(3600)
                    )
                )
            }
            return SharedWidgetTimelineState(
                slots: slots,
                serverNow: current.serverNow,
                receivedAt: current.receivedAt
            )
        }

        guard http.statusCode == 200,
              let body = try? JSONDecoder().decode(TimelineAPIResponse.self, from: data),
              let serverNow = Self.parseServerDate(body.serverNow),
              let firstEntry = body.entries.first,
              firstEntry.meme.mediaType == "image" else {
            throw URLError(.badServerResponse)
        }

        struct ParsedEntry: Sendable {
            let slotStart: Date
            let expiresAt: Date
            let version: Int
            let meme: WidgetAPIItem
        }

        let parsed: [ParsedEntry] = body.entries.compactMap { entry in
            guard entry.meme.mediaType == "image",
                  let start = Self.parseServerDate(entry.slotStart),
                  let end = Self.parseServerDate(entry.expiresAt) else {
                return nil
            }
            return ParsedEntry(slotStart: start, expiresAt: end, version: entry.version, meme: entry.meme)
        }
        guard !parsed.isEmpty else { throw URLError(.badServerResponse) }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let aspects = await withTaskGroup(of: (Int, Double?).self) { group in
            for (index, entry) in parsed.enumerated() {
                group.addTask {
                    let aspect = await self.cachedAspect(for: entry.meme)
                    return (index, aspect)
                }
            }
            var out = Array<Double?>(repeating: nil, count: parsed.count)
            for await (index, aspect) in group {
                out[index] = aspect
            }
            return out
        }

        // Without the current slot's image, keep whatever is already on screen rather than "Not downloaded".
        if aspects[0] == nil,
           sharedTimelineState != nil || sharedState != nil || !loadCachedMemes().isEmpty {
            throw URLError(.cannotLoadFromNetwork)
        }

        var slots: [SharedWidgetSlot] = []
        slots.reserveCapacity(parsed.count)
        for (index, entry) in parsed.enumerated() {
            // Skip future slots whose thumbnail failed to download so we never flip to an empty card.
            if index > 0 && aspects[index] == nil { continue }
            slots.append(
                SharedWidgetSlot(
                    meme: CachedMeme(entry.meme, aspectRatio: aspects[index] ?? 1),
                    version: entry.version,
                    slotStart: entry.slotStart,
                    expiresAt: entry.expiresAt
                )
            )
        }

        let state = SharedWidgetTimelineState(
            slots: slots,
            serverNow: serverNow,
            receivedAt: receivedAt
        )
        return adoptTimeline(state)
    }

    /// What everyone sees now, with its image and the next one's on disk.
    public func fetchShared() async throws -> SharedWidgetState {
        try await loadShared(URLRequest(url: try Self.apiURL("/current")), waitForNext: true)
    }

    /// Asks for a new meme for everyone. `seen` is the version this phone was showing: if the server is
    /// past it, somebody was faster and their meme comes back instead of skipping it.
    public func rerollShared(seen: Int? = nil) async throws -> SharedWidgetState {
        guard let seen = seen ?? sharedState?.shown(at: .now).version else { return try await fetchShared() }
        var request = URLRequest(url: try Self.apiURL("/reroll"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["version": seen])
        return try await loadShared(request, waitForNext: false)
    }

    private static func apiURL(_ path: String) throws -> URL {
        guard let url = URL(string: apiBaseURL + path) else { throw URLError(.badURL) }
        return url
    }

    private func loadShared(_ base: URLRequest, waitForNext: Bool) async throws -> SharedWidgetState {
        var request = base
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let receivedAt = Date.now
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 {
            stateLock.withLock {
                userDefaults.removeObject(forKey: Self.sharedStateKey)
                userDefaults.removeObject(forKey: Self.sharedTimelineKey)
            }
            throw SharedWidgetUnavailable()
        }
        guard http.statusCode == 200,
              let body = try? JSONDecoder().decode(SharedAPIResponse.self, from: data),
              let item = body.meme, item.mediaType == "image",
              let serverNow = Self.parseServerDate(body.serverNow),
              let expiresAt = Self.parseServerDate(body.expiresAt) else {
            throw URLError(.badServerResponse)
        }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let nextItem = body.next.flatMap { $0.mediaType == "image" ? $0 : nil }
        async let nextAspect = waitForNext ? cachedAspect(for: nextItem) : nil
        let aspect = await cachedAspect(for: item)
        // Without its image, the meme already on screen beats a card saying "Not downloaded".
        if aspect == nil, sharedState != nil || !loadCachedMemes().isEmpty { throw URLError(.cannotLoadFromNetwork) }
        let upcomingAspect = await nextAspect ?? 1
        let state = SharedWidgetState(
            meme: CachedMeme(item, aspectRatio: aspect ?? 1),
            next: nextItem.map { CachedMeme($0, aspectRatio: upcomingAspect) },
            version: body.version,
            serverNow: serverNow,
            receivedAt: receivedAt,
            remaining: min(max(expiresAt.timeIntervalSince(serverNow), 0), 3600)
        )
        if !waitForNext, let nextItem {   // a reroll shows its meme first
            Task.detached(priority: .utility) { _ = await self.cachedAspect(for: nextItem) }
        }
        return adopt(state)
    }

    /// Saves the state, unless a later answer got here first.
    private func adopt(_ state: SharedWidgetState) -> SharedWidgetState {
        let (current, historyIDs) = stateLock.withLock { () -> (SharedWidgetState, Set<String>) in
            if let saved = readSharedState(), saved.serverNow > state.serverNow {
                return (saved, Set(readSharedHistory().map(\.id)))
            }
            userDefaults.set(try? JSONEncoder().encode(state), forKey: Self.sharedStateKey)
            // Clear any older multi-hour timeline so a reroll or direct /current fetch takes effect immediately.
            if let savedTimeline = readSharedTimelineState(), savedTimeline.serverNow <= state.serverNow {
                userDefaults.removeObject(forKey: Self.sharedTimelineKey)
            }
            let history = prependSharedHistoryLocked(state.meme)
            return (state, Set(history.map(\.id)))
        }
        // Keep current, next, and recent widget history images on disk for offline backlog browsing.
        cleanupStaleImages(keeping: historyIDs.union([current.meme.id, current.next?.id ?? ""]), olderThan: 3600)
        return current
    }

    /// Saves the multi-hour timeline and keeps `sharedState` + `sharedHistory` synced.
    private func adoptTimeline(_ state: SharedWidgetTimelineState) -> SharedWidgetTimelineState {
        let (adopted, keepIDs) = stateLock.withLock { () -> (SharedWidgetTimelineState, Set<String>) in
            if let saved = readSharedTimelineState(), saved.serverNow > state.serverNow {
                let ids = Set(saved.slots.map(\.meme.id)).union(readSharedHistory().map(\.id))
                return (saved, ids)
            }
            userDefaults.set(try? JSONEncoder().encode(state), forKey: Self.sharedTimelineKey)
            if let derived = state.asSharedState(at: state.receivedAt) {
                if let savedShared = readSharedState(), savedShared.serverNow > derived.serverNow {
                    // Keep strictly newer sharedState intact.
                } else {
                    userDefaults.set(try? JSONEncoder().encode(derived), forKey: Self.sharedStateKey)
                }
            }
            let history: [CachedMeme]
            if let currentMeme = state.slots.first?.meme {
                history = prependSharedHistoryLocked(currentMeme)
            } else {
                history = readSharedHistory()
            }
            let ids = Set(state.slots.map(\.meme.id)).union(history.map(\.id))
            return (state, ids)
        }
        // Preserve ALL scheduled timeline slot thumbnails + recent widget history on disk.
        cleanupStaleImages(keeping: keepIDs, olderThan: 3600)
        return adopted
    }

    // MARK: - Shared widget history cache (App Group fallback for offline / older servers)

    public func loadSharedHistory() -> [CachedMeme] {
        stateLock.withLock { readSharedHistory() }
    }

    public func saveSharedHistory(_ memes: [CachedMeme]) {
        stateLock.withLock {
            writeSharedHistoryLocked(deduplicatedHistory(memes))
        }
    }

    public func recordSharedHistory(_ meme: CachedMeme) {
        stateLock.withLock {
            _ = prependSharedHistoryLocked(meme)
        }
    }

    public func loadHydratedHistoryData() -> Data? {
        stateLock.withLock { userDefaults.data(forKey: Self.hydratedHistoryKey) }
    }

    public func saveHydratedHistoryData(_ data: Data) {
        stateLock.withLock { userDefaults.set(data, forKey: Self.hydratedHistoryKey) }
    }

    private func readSharedHistory() -> [CachedMeme] {
        guard let data = userDefaults.data(forKey: Self.sharedHistoryKey),
              let memes = try? JSONDecoder().decode([CachedMeme].self, from: data) else {
            return []
        }
        return memes
    }

    private func writeSharedHistoryLocked(_ memes: [CachedMeme]) {
        guard let data = try? JSONEncoder().encode(memes) else { return }
        userDefaults.set(data, forKey: Self.sharedHistoryKey)
    }

    @discardableResult
    private func prependSharedHistoryLocked(_ meme: CachedMeme) -> [CachedMeme] {
        let updated = deduplicatedHistory([meme] + readSharedHistory())
        writeSharedHistoryLocked(updated)
        return updated
    }

    private func deduplicatedHistory(_ memes: [CachedMeme]) -> [CachedMeme] {
        var seen = Set<String>()
        var out: [CachedMeme] = []
        out.reserveCapacity(min(memes.count, Self.maxHistoryCount))
        for meme in memes {
            guard seen.insert(meme.id).inserted else { continue }
            out.append(meme)
            if out.count >= Self.maxHistoryCount { break }
        }
        return out
    }

    private static let serverTime = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let serverTimeNoFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    private static func parseServerDate(_ raw: String) -> Date? {
        (try? serverTime.parse(raw)) ?? (try? serverTimeNoFraction.parse(raw))
    }

    /// The aspect of the item's cached image, downloading it if needed; nil when there is none.
    private func cachedAspect(for item: WidgetAPIItem?) async -> Double? {
        guard let item else { return nil }
        if let size = loadImage(for: item.id)?.size, size.height > 0 { return Double(size.width / size.height) }
        return await downloadAndCacheThumbnail(for: item)
    }

    // MARK: - Network + Cache (the batch from servers without the shared widget)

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
        let rawItems = decoded.items.filter { $0.mediaType == "image" }
        guard !rawItems.isEmpty else { return [] }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let cachedMemes = await withTaskGroup(of: (Int, CachedMeme).self) { group in
            for (index, item) in rawItems.enumerated() {
                group.addTask {
                    let aspect = await self.downloadAndCacheThumbnail(for: item) ?? 1
                    return (index, CachedMeme(item, aspectRatio: aspect))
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

    func cleanupStaleImages(keeping validIDs: Set<String>, olderThan age: TimeInterval = 0) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let validFilenames = Set(validIDs.map { "\($0.replacingOccurrences(of: "/", with: "_")).jpg" })
        for file in files where file.pathExtension.lowercased() == "jpg" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if !validFilenames.contains(file.lastPathComponent), Date.now.timeIntervalSince(modified ?? .distantPast) >= age {
                try? fm.removeItem(at: file)
            }
        }
    }

    private func downloadAndCacheThumbnail(for item: WidgetAPIItem) async -> Double? {
        guard let url = URL(string: item.thumbnailUrl) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let cgImage = Self.downsample(data: data, maxPixelSize: Self.maxThumbnailPixelSize) else {
            return nil
        }

        let aspect = cgImage.height > 0 ? Double(cgImage.width) / Double(cgImage.height) : 1.0
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpegData = uiImage.jpegData(compressionQuality: Self.jpegQuality),
              (try? jpegData.write(
                to: imageURL(for: item.id),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
              )) != nil else { return nil }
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

private struct SharedAPIResponse: Decodable {
    let meme: WidgetAPIItem?
    let next: WidgetAPIItem?
    let version: Int
    let expiresAt: String
    let serverNow: String
}

private struct TimelineAPIResponse: Decodable {
    let entries: [TimelineAPIEntry]
    let serverNow: String
}

private struct TimelineAPIEntry: Decodable {
    let slotStart: String
    let expiresAt: String
    let version: Int
    let meme: WidgetAPIItem
}

private extension CachedMeme {
    init(_ item: WidgetAPIItem, aspectRatio: Double) {
        self.init(id: item.id, title: item.title, mediaType: .image, thumbnailUrl: item.thumbnailUrl,
                  url: item.url, aspectRatio: aspectRatio)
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
