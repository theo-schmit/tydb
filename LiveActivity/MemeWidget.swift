import SwiftUI
import UIKit
import WidgetKit

struct MemeWidgetEntry: TimelineEntry {
    let date: Date
    let meme: CachedMeme?
    let image: UIImage?
    let isPlaceholder: Bool
}

struct MemeTimelineProvider: TimelineProvider {
    static let batchCount = 12
    /// Lightweight entry count returned on the Reroll fast-path so SpringBoard archives
    /// only 4 views instead of 60, cutting tap-to-swap latency dramatically.
    static let rerollFastPathEntryCount = 4

    private let store: MemeWidgetStore
    private let sharedStore: WidgetSharedStore

    init(store: MemeWidgetStore = .shared, sharedStore: WidgetSharedStore = .shared) {
        self.store = store
        self.sharedStore = sharedStore
    }

    func placeholder(in context: Context) -> MemeWidgetEntry {
        MemeWidgetEntry(date: .now, meme: nil, image: nil, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (MemeWidgetEntry) -> Void) {
        if let cached = store.loadCachedMemes().first {
            let image = store.loadImage(for: cached.id)
            completion(MemeWidgetEntry(date: .now, meme: cached, image: image, isPlaceholder: false))
            return
        }

        if context.isPreview {
            completion(placeholder(in: context))
            return
        }

        let store = self.store
        let finish = SendableClosure(completion)
        Task {
            if let fetched = try? await store.fetchBatch(count: 1).first {
                let image = store.loadImage(for: fetched.id)
                finish.call(MemeWidgetEntry(date: .now, meme: fetched, image: image, isPlaceholder: false))
            } else {
                finish.call(MemeWidgetEntry(date: .now, meme: nil, image: nil, isPlaceholder: true))
            }
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MemeWidgetEntry>) -> Void) {
        let store = self.store
        let sharedStore = self.sharedStore
        let finish = SendableClosure(completion)
        Task {
            let timeline = await Self.buildTimeline(store: store, sharedStore: sharedStore, now: .now)
            finish.call(timeline)
        }
    }

    static func buildTimeline(
        store: MemeWidgetStore,
        sharedStore: WidgetSharedStore = .shared,
        now: Date
    ) async -> Timeline<MemeWidgetEntry> {
        let interval = sharedStore.widgetRefreshInterval
        let entryInterval = interval.timeInterval

        // Fast-path after a Reroll tap: return a lightweight 4-entry timeline immediately from
        // already-cached JPEGs (zero network, only <= 4 images loaded) so SpringBoard swaps ASAP.
        if let pinnedId = store.consumeRerollFastPath() ?? sharedStore.pinnedWidgetMemeId {
            sharedStore.pinnedWidgetMemeId = nil
            let cached = store.loadCachedMemes()
            if let pinnedIndex = cached.firstIndex(where: { $0.id == pinnedId }) {
                var ordered = cached
                let pinned = ordered.remove(at: pinnedIndex)
                ordered.insert(pinned, at: 0)

                return makeCyclingTimeline(
                    memes: ordered,
                    interval: interval,
                    store: store,
                    now: now,
                    entryCountOverride: rerollFastPathEntryCount
                )
            }
        }

        let memes: [CachedMeme]
        if let fresh = try? await store.fetchBatch(count: batchCount), !fresh.isEmpty {
            memes = fresh
        } else {
            memes = store.loadCachedMemes()
        }

        guard !memes.isEmpty else {
            let offlineEntry = MemeWidgetEntry(date: now, meme: nil, image: nil, isPlaceholder: false)
            return Timeline(entries: [offlineEntry], policy: .after(now.addingTimeInterval(entryInterval)))
        }

        return makeCyclingTimeline(
            memes: memes,
            interval: interval,
            store: store,
            now: now
        )
    }

    /// Pre-schedules cycling entries across the cached batch while loading each unique meme's
    /// `UIImage` at most once so all 60 entries at 30s share the same <= 12 `UIImage` instances
    /// (and the Reroll fast-path loads at most 4 images for 4 entries).
    static func makeCyclingTimeline(
        memes: [CachedMeme],
        interval: WidgetRefreshInterval,
        store: MemeWidgetStore,
        now: Date,
        entryCountOverride: Int? = nil
    ) -> Timeline<MemeWidgetEntry> {
        let entryInterval = interval.timeInterval
        if memes.count == 1 {
            let meme = memes[0]
            let entry = MemeWidgetEntry(
                date: now,
                meme: meme,
                image: store.loadImage(for: meme.id),
                isPlaceholder: false
            )
            return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(entryInterval)))
        }

        let totalEntries = entryCountOverride ?? interval.timelineEntryCount
        let uniqueLimit = min(memes.count, totalEntries)
        var imagesById: [String: UIImage] = [:]
        imagesById.reserveCapacity(uniqueLimit)
        for index in 0..<uniqueLimit {
            let meme = memes[index]
            if imagesById[meme.id] == nil, let image = store.loadImage(for: meme.id) {
                imagesById[meme.id] = image
            }
        }

        var entries: [MemeWidgetEntry] = []
        entries.reserveCapacity(totalEntries)
        for index in 0..<totalEntries {
            let meme = memes[index % memes.count]
            let entryDate = now.addingTimeInterval(Double(index) * entryInterval)
            entries.append(
                MemeWidgetEntry(
                    date: entryDate,
                    meme: meme,
                    image: imagesById[meme.id],
                    isPlaceholder: false
                )
            )
        }
        return Timeline(entries: entries, policy: .atEnd)
    }
}

struct MemeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "tyDBMemeWidget", provider: MemeTimelineProvider()) { entry in
            MemeWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("tyDB Meme")
        .description("A new meme from tyDB on your schedule.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct SendableClosure<Value>: @unchecked Sendable {
    let call: (Value) -> Void
    init(_ call: @escaping (Value) -> Void) { self.call = call }
}
