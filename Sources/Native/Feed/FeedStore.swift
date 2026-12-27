import Foundation

// OWNED BY THE ENGINE WORKER. The spine-and-branch lane stack, as the site's lib/feed-lanes.ts: the spine runs down;
// a horizontal swipe off an item opens a branch beside it with the items related to it (FeedAnchor.related(to:)),
// swiping back lands on the exact item branched from. One branch per level, at most three beside the spine.

enum PageDirection: CaseIterable { case up, down, left, right }

@MainActor
final class FeedStore {
    struct Lane {
        var anchor: FeedAnchor?
        var seed: FeedItem?
        /// Index in the lane to the left that `seed` sits at.
        var forkIndex = 0
        var items: [FeedItem] = []
        var activeIndex = 0
        var anchorSpent = false
        var from: String?
        var end = false
        var loading = false
        /// Bumped when the anchor changes, so a page requested for the old anchor is dropped.
        var generation = 0
    }

    static let maxBranches = 3
    /// Ask for the next page this many items before the end of a lane (reels-physics §6: 3–5).
    static let prefetchDistance = 3

    let source: any FeedSource
    let seed = UUID().uuidString
    private(set) var lanes = [Lane()]
    private(set) var depth = 0
    /// Branches loaded ahead of the swipe, by seed id, so the side page is already there when the finger moves.
    private var related: [String: Lane] = [:]
    private var relatedLoading: Set<String> = []
    private(set) var topics: [Topic] = []
    var onChange: () -> Void = {}

    init(source: any FeedSource) { self.source = source }

    var lane: Lane { lanes[depth] }
    var current: FeedItem? { lane.items[safe: lane.activeIndex] }

    func neighbor(_ dir: PageDirection) -> FeedItem? {
        let l = lane
        switch dir {
        case .down: return l.items[safe: l.activeIndex + 1]
        case .up: return l.items[safe: l.activeIndex - 1]
        case .left:
            guard depth > 0 else { return nil }
            let parent = lanes[depth - 1]
            return parent.items[safe: parent.activeIndex]
        case .right:
            if let open = reopenableBranch { return open.items[safe: open.activeIndex] }
            guard let id = current?.id else { return nil }
            return related[id]?.items.first
        }
    }

    /// The branch to the right is re-entered only when it hangs off the very item in view (feed-lanes `laneToRight`).
    private var reopenableBranch: Lane? {
        guard depth + 1 < lanes.count, lanes[depth + 1].forkIndex == lane.activeIndex,
              lanes[depth + 1].seed?.id == current?.id else { return nil }
        return lanes[depth + 1]
    }

    func commit(_ dir: PageDirection) {
        switch dir {
        case .down: lanes[depth].activeIndex += 1
        case .up: lanes[depth].activeIndex -= 1
        case .left: depth -= 1
        case .right:
            if reopenableBranch != nil { depth += 1; break }
            guard let item = current, var branch = related[item.id] else { return }
            branch.seed = item
            branch.forkIndex = lane.activeIndex
            branch.activeIndex = 0
            lanes = Array(lanes[...depth]) + [branch]
            // Fold the oldest branch back past the cap: the next one hangs off the dropped lane's own fork.
            if lanes.count - 1 > Self.maxBranches {
                let dropped = lanes.remove(at: 1)
                lanes[1].forkIndex = dropped.forkIndex
            }
            depth = lanes.count - 1
        }
        ensureLoaded()
    }

    /// The site's anchor semantics: advisory, never removes what is on screen. The current lane keeps everything up to
    /// the item in view; only what comes after follows the new anchor.
    func select(_ anchor: FeedAnchor?) {
        var l = lanes[depth]
        l.items = Array(l.items.prefix(l.activeIndex + 1))
        l.anchor = anchor
        l.anchorSpent = false
        l.from = nil
        l.end = false
        l.loading = false
        l.generation += 1
        lanes = Array(lanes[...depth])
        lanes[depth] = l
        onChange()
        load(depth)
    }

    func start() {
        load(0)
        Task { [weak self, source] in
            let t = (try? await source.topics()) ?? []
            self?.topics = t
            self?.onChange()
        }
    }

    /// Page the current lane early and prefetch the current item's branch.
    func ensureLoaded() {
        if lane.activeIndex >= lane.items.count - Self.prefetchDistance { load(depth) }
        if let item = current, related[item.id] == nil, reopenableBranch == nil { loadRelated(item) }
    }

    /// Seen-list paging like the site: everything in this lane and the lanes to its left.
    private func seen(through d: Int) -> [String] { lanes[...d].flatMap { $0.items.map(\.id) } }

    private func load(_ d: Int) {
        guard d < lanes.count, !lanes[d].loading, !lanes[d].end else { return }
        lanes[d].loading = true
        let l = lanes[d]
        let req = FeedPageRequest(anchor: l.anchor, seed: seed, seen: seen(through: d), anchorSpent: l.anchorSpent, from: l.from)
        let generation = l.generation
        Task { [weak self, source] in
            let page = try? await source.page(req)
            guard let self, d < self.lanes.count, self.lanes[d].generation == generation else { return }
            self.lanes[d].loading = false
            guard let page else { return }
            let have = Set(self.lanes[d].items.map(\.id))
            self.lanes[d].items += page.items.filter { !have.contains($0.id) }
            self.lanes[d].anchorSpent = page.anchorSpent
            self.lanes[d].from = page.from
            self.lanes[d].end = page.end || page.items.isEmpty
            self.onChange()
            if d == self.depth { self.ensureLoaded() }
        }
    }

    private func loadRelated(_ item: FeedItem) {
        guard !relatedLoading.contains(item.id) else { return }
        relatedLoading.insert(item.id)
        let anchor = FeedAnchor.related(to: item)
        let req = FeedPageRequest(anchor: anchor, seed: seed, seen: seen(through: depth))
        Task { [weak self, source] in
            let page = try? await source.page(req)
            guard let self else { return }
            self.relatedLoading.remove(item.id)
            guard let page, !page.items.isEmpty else { return }
            self.related[item.id] = Lane(anchor: anchor, items: page.items, anchorSpent: page.anchorSpent, from: page.from, end: page.end)
            self.onChange()
        }
    }
}

fileprivate extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
