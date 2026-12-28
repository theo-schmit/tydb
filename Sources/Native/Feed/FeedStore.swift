import Foundation

// OWNED BY THE ENGINE WORKER. The spine-and-branch lane stack, as the site's lib/feed-lanes.ts: the spine runs down;
// a horizontal swipe off an item opens a branch beside it with the items related to it (FeedAnchor.related(to:)),
// swiping back lands on the exact item branched from. One branch per level, at most three beside the spine.

enum PageDirection: CaseIterable { case up, down, left, right }

@MainActor
final class FeedStore {
    @MainActor struct Lane {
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
        /// Unique per lane, so a page that arrives late finds the lane it was asked for (or finds it gone), wherever
        /// the stack has moved it meanwhile.
        var generation = Lane.nextGeneration()

        @MainActor private static var generations = 0
        @MainActor private static func nextGeneration() -> Int { generations += 1; return generations }
    }

    static let maxBranches = 3
    /// Ask for the next page this many items before the end of a lane: half a server page, so that a burst of fast
    /// swipes does not run into the end while the answer is on its way.
    static let prefetchDistance = 6

    let source: any FeedSource
    private(set) var seed = UUID().uuidString
    private(set) var lanes = [Lane()]
    private(set) var depth = 0
    /// The start screen is on. The lanes stay as they are under it, so scrolling down again returns to the same meme.
    private(set) var atStart = false
    /// The start screen is wanted from further down than the first meme: until the next settle it is the page above.
    var startAbove = false
    /// Branches loaded ahead of the swipe, by seed id, so the side page is already there when the finger moves.
    private var related: [String: Lane] = [:]
    private var relatedLoading: Set<String> = []
    /// A shuffle kept ready to the left of a feed that did not start from one (an opened link, a topic or search from
    /// the start screen), so that swiping left always leads back to Random.
    private var home: (lane: Lane, seed: String)?
    private var homeTask: Task<(lane: Lane, seed: String), any Error>?
    private(set) var topics: [Topic] = []
    private var topicsLoading = false
    var onChange: () -> Void = {}
    /// Why the current lane has nothing to show, if loading it failed. Retried in the background while set.
    private(set) var failure: String?
    static let retryDelay: Duration = .seconds(2)

    /// What to show in place of an item; nil when there is one.
    var status: FeedStatus? {
        guard current == nil else { return nil }
        if let failure { return .error(failure) }
        return lane.end ? .empty : .loading
    }

    init(source: any FeedSource) { self.source = source }

    var lane: Lane { lanes[depth] }
    /// The meme the lanes are at, whether or not the start screen is over it.
    var item: FeedItem? { lane.items[safe: lane.activeIndex] }
    /// The page on screen.
    var current: FeedItem? { atStart ? .start : item }

    func neighbor(_ dir: PageDirection) -> FeedItem? {
        let l = lane
        if atStart { return dir == .down ? item : nil }
        switch dir {
        case .down: return l.items[safe: l.activeIndex + 1]
        case .up:
            if startAbove || (depth == 0 && l.activeIndex == 0 && !l.items.isEmpty) { return .start }
            return l.items[safe: l.activeIndex - 1]
        case .left:
            guard depth > 0 else { return homeIndex.flatMap { home?.lane.items[$0] } }
            let parent = lanes[depth - 1]
            return parent.items[safe: parent.activeIndex]
        case .right:
            if let open = reopenableBranch { return open.items[safe: open.activeIndex] }
            guard let id = current?.id else { return nil }
            return related[id]?.items.first
        }
    }

    /// The lane a swipe in `dir` lands in: what it follows, and whether it is a side lane.
    func place(toward dir: PageDirection?) -> (anchor: FeedAnchor?, side: Bool) {
        switch dir {
        case .left where depth > 0 && !atStart: return (lanes[depth - 1].anchor, depth > 1)
        case .left where homeIndex != nil && !atStart: return (nil, false)
        case .right where !atStart: return (reopenableBranch?.anchor ?? item.map { related[$0.id]?.anchor ?? .related(to: $0) }, true)
        default: return (lane.anchor, depth > 0)
        }
    }

    /// Where the shuffle to the left is entered: its first meme that is not in this feed as well.
    private var homeIndex: Int? {
        guard depth == 0, lane.anchor != nil, let home else { return nil }
        let here = Set(lane.items.map(\.id))
        return home.lane.items.firstIndex { !here.contains($0.id) }
    }

    private func fetchHome() async throws {
        guard home == nil else { return }
        let task = homeTask ?? Task { [source, seen = seen(through: depth)] in
            let fresh = UUID().uuidString
            let page = try await source.page(FeedPageRequest(anchor: nil, seed: fresh, seen: seen))
            return (Lane(items: page.items, anchorSpent: page.anchorSpent, from: page.from, end: page.end), fresh)
        }
        homeTask = task
        defer { homeTask = nil }
        let got = try await task.value
        guard home == nil, !got.lane.items.isEmpty else { return }
        home = got
        onChange()
    }

    /// Items that turned out to have nothing related.
    private(set) var barren: Set<String> = []

    /// The branch to the right is re-entered only when it hangs off the very item in view (feed-lanes `laneToRight`).
    private var reopenableBranch: Lane? {
        guard depth + 1 < lanes.count, lanes[depth + 1].forkIndex == lane.activeIndex,
              lanes[depth + 1].seed?.id == current?.id else { return nil }
        return lanes[depth + 1]
    }

    /// The item after the next one, so its player is already buffering when a fast second swipe gets there.
    var afterNext: FeedItem? { lane.items[safe: lane.activeIndex + 2] }

    /// What a burst of swipes will show next.
    var ahead: ArraySlice<FeedItem> { lane.items.dropFirst(lane.activeIndex + 1).prefix(Self.prefetchDistance) }

    /// Show one item now (an opened link); what follows is related to it.
    func show(_ item: FeedItem) {
        atStart = false
        lanes = [Lane(anchor: .related(to: item), items: [item])]
        depth = 0
        onChange()
        ensureLoaded()
    }

    /// Show the shared widget history backlog starting at the tapped meme; swiping up steps backward
    /// through previously shown widgets, and once the backlog is spent the feed continues into Random.
    func showWidgetHistory(_ items: [FeedItem]) {
        guard !items.isEmpty else { return }
        atStart = false
        failure = nil
        lanes = [Lane(anchor: .widgetHistory, items: items, anchorSpent: true, from: nil, end: false)]
        depth = 0
        onChange()
        ensureLoaded()
    }

    /// Resolves the widget history backlog starting at `tappedID`: fetches `/api/widget/history`
    /// and caches it in the App Group, falling back cleanly to cached hydrated items / recorded
    /// `CachedMeme` history when offline or against an older server.
    static func resolveWidgetHistory(
        tappedID: String,
        source: any FeedSource,
        widgetStore: MemeWidgetStore = .shared,
        limit: Int = MemeWidgetStore.maxHistoryCount
    ) async -> [FeedItem] {
        let remote = (try? await source.widgetHistory(limit: limit)) ?? []
        let pool: [FeedItem]
        if !remote.isEmpty {
            if let encoded = try? JSONEncoder().encode(remote) {
                widgetStore.saveHydratedHistoryData(encoded)
            }
            widgetStore.saveSharedHistory(remote.map { item in
                CachedMeme(
                    id: item.id,
                    title: item.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                        ? item.title!
                        : "Meme #\(item.id)",
                    mediaType: .image,
                    thumbnailUrl: (item.thumbnail ?? item.url).absoluteString,
                    url: item.pageURL.absoluteString,
                    aspectRatio: 1.0
                )
            })
            pool = remote
        } else {
            pool = cachedWidgetHistoryFallback(widgetStore: widgetStore, limit: limit)
        }

        if let idx = pool.firstIndex(where: { $0.id == tappedID }) {
            return Array(pool[idx...])
        }

        if let tapped = try? await source.item(id: tappedID) {
            return [tapped] + pool.filter { $0.id != tappedID }
        }

        let localCandidates = [widgetStore.sharedState?.meme, widgetStore.sharedState?.next].compactMap { $0 }
            + (widgetStore.sharedTimelineState?.slots.map(\.meme) ?? [])
            + widgetStore.loadSharedHistory()
            + widgetStore.loadCachedMemes()
        if let local = localCandidates.first(where: { $0.id == tappedID }) {
            let fallback = fallbackFeedItem(for: local, widgetStore: widgetStore)
            return [fallback] + pool.filter { $0.id != tappedID }
        }

        return pool
    }

    private static func cachedWidgetHistoryFallback(
        widgetStore: MemeWidgetStore,
        limit: Int
    ) -> [FeedItem] {
        let hydrated: [FeedItem] = widgetStore.loadHydratedHistoryData()
            .flatMap { try? JSONDecoder().decode([FeedItem].self, from: $0) } ?? []
        let hydratedByID = Dictionary(uniqueKeysWithValues: hydrated.map { ($0.id, $0) })

        var seen = Set<String>()
        var merged: [FeedItem] = []

        for meme in widgetStore.loadSharedHistory() {
            guard seen.insert(meme.id).inserted else { continue }
            if let full = hydratedByID[meme.id] {
                merged.append(full)
            } else {
                merged.append(fallbackFeedItem(for: meme, widgetStore: widgetStore))
            }
            if merged.count >= limit { return merged }
        }

        for item in hydrated {
            guard seen.insert(item.id).inserted else { continue }
            merged.append(item)
            if merged.count >= limit { break }
        }

        return merged
    }

    private static func fallbackFeedItem(
        for meme: CachedMeme,
        widgetStore: MemeWidgetStore
    ) -> FeedItem {
        let thumbURL = URL(string: meme.thumbnailUrl) ?? MediaCDN.thumbnail(id: meme.id)
        let mediaURL = widgetStore.hasCachedImage(for: meme.id)
            ? widgetStore.imageURL(for: meme.id)
            : thumbURL
        return FeedItem(
            id: meme.id,
            mediaType: .image,
            fileName: "\(meme.id).jpg",
            title: meme.title,
            url: mediaURL,
            thumbnail: thumbURL
        )
    }

    func retry() { failure = nil; onChange(); load(depth) }

    func commit(_ dir: PageDirection) {
        if atStart { atStart = dir != .down; return ensureLoaded() }
        if dir == .up, neighbor(.up)?.isStart == true { atStart = true; startAbove = false; return }
        startAbove = false
        switch dir {
        case .down: lanes[depth].activeIndex += 1
        case .up: lanes[depth].activeIndex -= 1
        case .left where depth == 0:
            guard let i = homeIndex, var shuffle = home else { return }
            shuffle.lane.activeIndex = i
            lanes[0].seed = shuffle.lane.items[i]       // swiping right again returns to the feed just left
            lanes[0].forkIndex = i
            lanes = [shuffle.lane] + lanes.prefix(Self.maxBranches)
            seed = shuffle.seed
            home = nil
        case .left: depth -= 1
        case .right:
            if reopenableBranch == nil {
                guard let item = current, let branch = related[item.id] else { return }
                attach(branch, to: item)
            }
            depth += 1
        }
        ensureLoaded()
    }

    /// Hang `branch` off the item in view, replacing whatever was to the right.
    private func attach(_ branch: Lane, to item: FeedItem) {
        var branch = branch
        branch.seed = item
        branch.forkIndex = lane.activeIndex
        branch.activeIndex = 0
        lanes = Array(lanes[...depth]) + [branch]
        // Fold the oldest branch back past the cap: the next one hangs off the dropped lane's own fork.
        if lanes.count - 1 > Self.maxBranches {
            let dropped = lanes.remove(at: 1)
            lanes[1].forkIndex = dropped.forkIndex
            depth -= 1
        }
    }

    /// Start over on a new spine (feed-client `openFeed`): a topic or a search from the start screen, or a fresh shuffle.
    /// The old feed stays until the new one is here. False when there is nothing in it, or it is no longer `wanted`.
    func openFeed(_ anchor: FeedAnchor?, wanted: () -> Bool) async throws -> Bool {
        let fresh = UUID().uuidString
        let page = try await source.page(FeedPageRequest(anchor: anchor, seed: fresh, seen: []))
        guard !page.items.isEmpty, wanted() else { return false }
        seed = fresh
        failure = nil
        lanes = [Lane(anchor: anchor, items: page.items, anchorSpent: page.anchorSpent, from: page.from, end: page.end)]
        depth = 0
        onChange()
        ensureLoaded()
        return true
    }

    /// Go to an item of this lane (picked in the grid).
    func jump(to id: String) {
        guard let i = lane.items.firstIndex(where: { $0.id == id }) else { return }
        atStart = false
        lanes[depth].activeIndex = i
        onChange()
        ensureLoaded()
    }

    func loadMore() { load(depth) }

    /// Search (feed-client `handleSearch`): the results become a branch to the right of the item in view, ready for the
    /// pager to slide to. False when nothing matched.
    func search(_ query: String) async throws -> Bool {
        let anchor = FeedAnchor(kind: .search, key: query, label: query)
        let page = try await source.page(FeedPageRequest(anchor: anchor, seed: seed, seen: []))
        guard let item, !page.items.isEmpty else { return false }
        attach(Lane(anchor: anchor, items: page.items, anchorSpent: page.anchorSpent, from: page.from, end: page.end), to: item)
        onChange()
        return true
    }

    /// "random" (feed-client `handleRandom`): put the shuffle directly to the left, for the pager to slide back to.
    /// On the shuffle's own spine that is the item branched from; on a topic's spine it is a fresh shuffle.
    /// False when already there.
    func prepareHome() async throws -> Bool {
        if lanes[0].anchor == nil {
            guard depth > 0 else { return false }
            if depth > 1 { lanes = [lanes[0], lanes[depth]]; depth = 1 }
        } else {
            let here = lane.generation
            try await fetchHome()
            guard home != nil, lane.generation == here else { return false }
            lanes = [lane]      // the shuffle is what is left of a feed's own lane
            depth = 0
        }
        onChange()
        return true
    }

    func start() {
        load(0)
        loadTopics()
    }

    private func loadTopics() {
        guard topics.isEmpty, !topicsLoading else { return }
        topicsLoading = true
        Task { [weak self, source] in
            let t = (try? await source.topics()) ?? []
            guard let self else { return }
            self.topicsLoading = false
            self.topics = t
            self.onChange()
        }
    }

    /// Page the current lane early and prefetch the current item's branch.
    func ensureLoaded() {
        loadTopics()   // tried again on every turn of a page until it works
        if lane.activeIndex >= lane.items.count - Self.prefetchDistance { load(depth) }
        if depth == 0, lane.anchor != nil, home == nil, homeTask == nil {
            let here = lane.generation
            Task { [weak self] in
                do { try await self?.fetchHome() } catch {
                    try? await Task.sleep(for: Self.retryDelay)
                    if self?.lane.generation == here { self?.ensureLoaded() }
                }
            }
        }
        // The next one's too: a side swipe right after arriving finds its lane there already.
        if let item, reopenableBranch == nil { loadRelated(item) }
        if let next = lane.items[safe: lane.activeIndex + 1] { loadRelated(next) }
    }

    /// Seen-list paging like the site: everything in this lane and the lanes to its left.
    /// The API takes at most 2000 ids; past that the oldest may come round again.
    private func seen(through d: Int) -> [String] { Array(lanes[...d].flatMap { $0.items.map(\.id) }.suffix(2000)) }

    private func load(_ d: Int) {
        guard d < lanes.count, !lanes[d].loading, !lanes[d].end else { return }
        lanes[d].loading = true
        let l = lanes[d]
        let req = FeedPageRequest(anchor: l.anchor, seed: seed, seen: seen(through: d), anchorSpent: l.anchorSpent, from: l.from)
        let generation = l.generation
        Task { [weak self, source] in
            let result: Result<FeedPage, any Error>
            do { result = .success(try await source.page(req)) } catch { result = .failure(error) }
            guard let self, let d = self.lanes.firstIndex(where: { $0.generation == generation }) else { return }
            self.lanes[d].loading = false
            guard case .success(let page) = result else {
                self.failure = "Couldn't reach tyDB."
                self.onChange()
                try? await Task.sleep(for: Self.retryDelay)
                if self.lane.generation == generation { self.ensureLoaded() }
                return
            }
            self.failure = nil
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
        guard related[item.id] == nil, !barren.contains(item.id), !relatedLoading.contains(item.id) else { return }
        relatedLoading.insert(item.id)
        let anchor = FeedAnchor.related(to: item)
        let req = FeedPageRequest(anchor: anchor, seed: seed, seen: seen(through: depth))
        Task { [weak self, source] in
            let page = try? await source.page(req)
            guard let self else { return }
            self.relatedLoading.remove(item.id)
            guard let page else {
                try? await Task.sleep(for: Self.retryDelay)
                if self.item?.id == item.id { self.ensureLoaded() }
                return
            }
            guard !page.items.isEmpty else { self.barren.insert(item.id); return self.changed(beside: item) }
            self.related[item.id] = Lane(anchor: anchor, items: page.items, anchorSpent: page.anchorSpent, from: page.from, end: page.end)
            self.changed(beside: item)
        }
    }

    /// What is beside an item matters on screen only while it is the one in view.
    private func changed(beside item: FeedItem) { if self.item?.id == item.id { onChange() } }

    /// The first related meme of this item and the next.
    var beside: [FeedItem] { [item, lane.items[safe: lane.activeIndex + 1]].compactMap { $0.flatMap { related[$0.id]?.items.first } } }
}

fileprivate extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
