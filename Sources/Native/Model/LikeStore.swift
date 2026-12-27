import Foundation
import Observation

/// The memes this phone likes (the site's lib/likes.ts). There are no accounts: the phone remembers which, the server
/// only counts. The heart changes at once; one request at a time per meme follows until the server has the last tap.
@MainActor @Observable
final class LikeStore {
    static let shared = LikeStore()
    static let key = "tydbLikedIDs"

    private(set) var liked: Set<String>
    /// What the server last said about a meme liked or unliked since launch.
    private var confirmed: [String: (liked: Bool, likes: Int)] = [:]
    @ObservationIgnored private var sending: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        liked = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    func isLiked(_ id: String) -> Bool { liked.contains(id) }

    /// `loaded` is the count the meme came with; a tap not yet answered already counts.
    func count(_ id: String, loaded: Int) -> Int {
        guard let c = confirmed[id] else { return loaded }
        return max(0, c.likes + (isLiked(id) ? 1 : 0) - (c.liked ? 1 : 0))
    }

    private func set(_ id: String, _ on: Bool) {
        if on { liked.insert(id) } else { liked.remove(id) }
        defaults.set(Array(liked), forKey: Self.key)
    }

    func toggle(_ item: FeedItem, source: any FeedSource) {
        let id = item.id
        if confirmed[id] == nil { confirmed[id] = (isLiked(id), item.likes ?? 0) }
        set(id, !isLiked(id))
        guard sending.insert(id).inserted else { return }
        Task {
            defer { sending.remove(id) }
            while let was = confirmed[id]?.liked, was != isLiked(id) {
                do { confirmed[id] = (!was, try await source.like(id, !was)) }
                catch { return set(id, was) }       // it did not count, so it must not look as if it had
            }
        }
    }
}
