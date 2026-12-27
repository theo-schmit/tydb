import Foundation

/// One timestamped subtitle cue returned by `GET /api/subtitles/[id]`.
public struct SubtitleCue: Codable, Hashable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// JSON response payload from `GET /api/subtitles/[id]`.
public struct SubtitlePayload: Codable, Sendable {
    public let mediaId: Int
    public let language: String?
    public let cues: [SubtitleCue]

    public init(mediaId: Int, language: String? = nil, cues: [SubtitleCue]) {
        self.mediaId = mediaId
        self.language = language
        self.cues = cues
    }
}

/// Pure helpers for Smart Captions gating and O(log n) cue lookup.
public enum SubtitleLookup {
    /// Strictly requires Smart Captions ON, a video item, and `hasCaptions == false`
    /// so videos with burned-in captions or unscanned (`nil`) videos never double up.
    public static func shouldDisplay(enabled: Bool, item: FeedItem) -> Bool {
        enabled && item.isEligibleForSmartCaptions
    }

    /// Normalize and sort cues, dropping malformed or empty entries.
    public static func normalize(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        cues
            .compactMap { cue -> SubtitleCue? in
                let trimmed = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard cue.start.isFinite, cue.end.isFinite, cue.start >= 0, cue.end > cue.start, !trimmed.isEmpty else {
                    return nil
                }
                return SubtitleCue(start: cue.start, end: cue.end, text: trimmed)
            }
            .sorted { a, b in
                a.start == b.start ? a.end < b.end : a.start < b.start
            }
    }

    /// Binary search a sorted cue list for the active cue at `time` seconds (`start <= time < end`).
    public static func cue(at time: Double, in cues: [SubtitleCue]) -> SubtitleCue? {
        guard !cues.isEmpty, time.isFinite, time >= 0 else { return nil }

        var lo = 0
        var hi = cues.count - 1
        var candidate = -1

        while lo <= hi {
            let mid = (lo + hi) >> 1
            if cues[mid].start <= time {
                candidate = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }

        guard candidate >= 0 else { return nil }
        let floorIndex = max(0, candidate - 8)
        for i in stride(from: candidate, through: floorIndex, by: -1) {
            let c = cues[i]
            if time >= c.start && time < c.end {
                return c
            }
        }
        return nil
    }
}

/// Lightweight LRU cache & fetcher for `/api/subtitles/[id]` JSON payloads.
@MainActor
public final class SubtitleStore {
    public static let shared = SubtitleStore()

    private enum Entry {
        case cues([SubtitleCue])
        case empty
    }

    private let capacity: Int
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var inFlight: Set<String> = []
    private let loader: @Sendable (String) async -> [SubtitleCue]?

    /// Fired on the main actor when a fetch finishes populating cues for `id`.
    public var onUpdate: ((String) -> Void)?

    public init(
        capacity: Int = 64,
        loader: (@Sendable (String) async -> [SubtitleCue]?)? = nil
    ) {
        self.capacity = max(1, capacity)
        self.loader = loader ?? Self.defaultFetch
    }

    /// Synchronous cache read for the CADisplayLink tick loop.
    public func cues(for id: String) -> [SubtitleCue]? {
        guard let entry = entries[id] else { return nil }
        touch(id)
        switch entry {
        case .cues(let list): return list
        case .empty: return nil
        }
    }

    /// Whether `id` has already been fetched (including a cached 404/empty result).
    public func isCached(_ id: String) -> Bool {
        entries[id] != nil
    }

    /// Prefetch subtitles for eligible items when Smart Captions is enabled.
    public func prefetch(_ items: [FeedItem], enabled: Bool = NativeSettings.shared.smartCaptions) {
        guard enabled else { return }
        for item in items {
            guard item.isEligibleForSmartCaptions, item.hasSubtitles != false else { continue }
            guard entries[item.id] == nil, !inFlight.contains(item.id) else { continue }
            fetch(id: item.id)
        }
    }

    /// Store cues directly (useful for tests or preloaded data).
    public func store(_ cues: [SubtitleCue]?, for id: String) {
        if let cues {
            let normalized = SubtitleLookup.normalize(cues)
            entries[id] = normalized.isEmpty ? .empty : .cues(normalized)
        } else {
            entries[id] = .empty
        }
        touch(id)
        evictIfNeeded()
        onUpdate?(id)
    }

    public func clear() {
        entries.removeAll()
        order.removeAll()
        inFlight.removeAll()
    }

    private func fetch(id: String) {
        inFlight.insert(id)
        let loader = self.loader
        Task { [weak self] in
            let loaded = await loader(id)
            await MainActor.run {
                guard let self else { return }
                self.inFlight.remove(id)
                self.store(loaded, for: id)
            }
        }
    }

    private func touch(_ id: String) {
        if let idx = order.firstIndex(of: id) {
            order.remove(at: idx)
        }
        order.append(id)
    }

    private func evictIfNeeded() {
        while order.count > capacity {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    private static let defaultFetch: @Sendable (String) async -> [SubtitleCue]? = { id in
        guard id.allSatisfy(\.isNumber) else { return nil }
        let url = TyDBSite.url("/api/subtitles/\(id)")
        do {
            let (data, response) = try await TyDBSite.session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let payload = try JSONDecoder().decode(SubtitlePayload.self, from: data)
            let normalized = SubtitleLookup.normalize(payload.cues)
            return normalized.isEmpty ? nil : normalized
        } catch {
            return nil
        }
    }
}
