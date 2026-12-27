import SwiftUI
import UIKit
import WidgetKit

struct MemeWidgetEntry: TimelineEntry {
    let date: Date
    let meme: CachedMeme?
    let image: UIImage?
    let isPlaceholder: Bool
    let showTitle: Bool

    init(date: Date, meme: CachedMeme?, image: UIImage?, isPlaceholder: Bool, showTitle: Bool = true) {
        self.date = date
        self.meme = meme
        self.image = image
        self.isPlaceholder = isPlaceholder
        self.showTitle = showTitle
    }
}

struct MemeTimelineProvider: TimelineProvider {
    static let batchCount = 12
    static let slot: TimeInterval = 3600
    /// Looking for other people's rerolls between hourly switches. With the check just after each switch
    /// that is 3 reloads an hour by day and 1 by night, about 58 a day; iOS allows a widget 40 to 70.
    static let checkInterval: TimeInterval = 20 * 60
    static let quietHours = 0..<7
    static let retryInterval: TimeInterval = 15 * 60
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
        MemeWidgetEntry(date: .now, meme: nil, image: nil, isPlaceholder: true, showTitle: store.showWidgetTitle)
    }

    func getSnapshot(in context: Context, completion: @escaping (MemeWidgetEntry) -> Void) {
        let showTitle = store.showWidgetTitle
        if let cached = store.sharedState?.shown(at: .now).meme ?? store.loadCachedMemes().first {
            let image = store.loadImage(for: cached.id)
            completion(MemeWidgetEntry(date: .now, meme: cached, image: image, isPlaceholder: false, showTitle: showTitle))
            return
        }

        if context.isPreview {
            completion(placeholder(in: context))
            return
        }

        let store = self.store
        let finish = SendableClosure(completion)
        Task {
            var fetched = try? await store.fetchShared().meme
            if fetched == nil { fetched = try? await store.fetchBatch(count: 1).first }
            if let fetched {
                let image = store.loadImage(for: fetched.id)
                finish.call(MemeWidgetEntry(date: .now, meme: fetched, image: image, isPlaceholder: false, showTitle: store.showWidgetTitle))
            } else {
                finish.call(MemeWidgetEntry(date: .now, meme: nil, image: nil, isPlaceholder: true, showTitle: store.showWidgetTitle))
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
        now: Date,
        jitter: TimeInterval = .random(in: 5...60),
        syncLiveActivity: @Sendable (CachedMeme) async -> Void = { await MemeLiveActivityManager.shared.sync(to: $0) }
    ) async -> Timeline<MemeWidgetEntry> {
        // Fast-path after a Reroll tap on a server without the shared widget: return a lightweight 4-entry timeline immediately from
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
                    store: store,
                    now: now,
                    entryCountOverride: rerollFastPathEntryCount
                )
            }
        }

        let saved = store.sharedState
        if let saved, saved.isFresh(at: now) {
            let timeline = sharedTimeline(saved, store: store, now: now, jitter: jitter)
            if let displayed = timeline.entries.first?.meme {
                store.recordSharedHistory(displayed)
                await syncLiveActivity(displayed)
            }
            return timeline
        }
        do {
            let state = try await store.fetchShared()
            let timeline = sharedTimeline(state, store: store, now: now, jitter: jitter)
            if let displayed = timeline.entries.first?.meme {
                store.recordSharedHistory(displayed)
                await syncLiveActivity(displayed)
            }
            return timeline
        } catch is SharedWidgetUnavailable {
            // The batch below, looking again in an hour whether the server has it by then.
        } catch {
            if let saved {
                let timeline = sharedTimeline(saved, store: store, now: now, jitter: jitter, retrying: true)
                if let displayed = timeline.entries.first?.meme {
                    store.recordSharedHistory(displayed)
                    await syncLiveActivity(displayed)
                }
                return timeline
            }
            let cached = store.loadCachedMemes()
            if !cached.isEmpty {
                return makeCyclingTimeline(memes: cached, store: store, now: now, reloadAfter: retryInterval)
            }
            let empty = MemeWidgetEntry(date: now, meme: nil, image: nil, isPlaceholder: false)
            return Timeline(entries: [empty], policy: .after(now.addingTimeInterval(retryInterval)))
        }

        let memes: [CachedMeme]
        if let fresh = try? await store.fetchBatch(count: batchCount), !fresh.isEmpty {
            memes = fresh
        } else {
            memes = store.loadCachedMemes()
        }

        guard !memes.isEmpty else {
            let offlineEntry = MemeWidgetEntry(date: now, meme: nil, image: nil, isPlaceholder: false)
            return Timeline(entries: [offlineEntry], policy: .after(now.addingTimeInterval(retryInterval)))
        }

        return makeCyclingTimeline(
            memes: memes,
            store: store,
            now: now
        )
    }

    /// Next top-of-hour (`:00`) boundary strictly after `date`.
    static func nextTopOfHour(after date: Date) -> Date {
        let sec = floor(date.timeIntervalSince1970)
        let flooredHour = sec - sec.truncatingRemainder(dividingBy: slot)
        return Date(timeIntervalSince1970: flooredHour + slot)
    }

    /// Today's meme now and the announced next one on the top of the hour (`:00`), so every phone switches
    /// together without a request. `retrying`: the server could not be reached.
    static func sharedTimeline(
        _ state: SharedWidgetState,
        store: MemeWidgetStore,
        now: Date,
        jitter: TimeInterval,
        retrying: Bool = false
    ) -> Timeline<MemeWidgetEntry> {
        let showTitle = store.showWidgetTitle
        // Never more than an hour ahead, should the phone's clock have been set back since.
        let switchAt = min(state.switchesAt, now.addingTimeInterval(slot))
        let current = MemeWidgetEntry(date: now, meme: state.meme, image: store.loadImage(for: state.meme.id), isPlaceholder: false, showTitle: showTitle)
        var entries = [current]
        if let next = state.next, let image = store.loadImage(for: next.id) {
            let following = MemeWidgetEntry(date: max(now, switchAt), meme: next, image: image, isPlaceholder: false, showTitle: showTitle)
            entries = switchAt > now ? [current, following] : [following]
        }
        let reload = retrying ? now.addingTimeInterval(retryInterval) : nextCheck(now: now, switchAt: switchAt, jitter: jitter)
        return Timeline(entries: entries, policy: .after(reload))
    }

    /// Just after the switch, with a jitter so not every phone asks in the same second; before that,
    /// every `checkInterval` by day.
    static func nextCheck(now: Date, switchAt: Date, jitter: TimeInterval, calendar: Calendar = .current) -> Date {
        let quiet = quietHours.contains(calendar.component(.hour, from: now))
        if quiet || switchAt.timeIntervalSince(now) < checkInterval + 5 * 60 {
            return max(now, switchAt).addingTimeInterval(jitter)
        }
        return now.addingTimeInterval(checkInterval)
    }

    /// For servers without the shared widget: one entry per cached meme aligned to `:00` hour boundaries,
    /// loading each unique meme's `UIImage` at most once.
    static func makeCyclingTimeline(
        memes: [CachedMeme],
        store: MemeWidgetStore,
        now: Date,
        entryCountOverride: Int? = nil,
        reloadAfter: TimeInterval? = nil
    ) -> Timeline<MemeWidgetEntry> {
        let showTitle = store.showWidgetTitle
        let firstSwitch = nextTopOfHour(after: now)
        let reload = reloadAfter.map { now.addingTimeInterval($0) } ?? firstSwitch
        if memes.count == 1 {
            let meme = memes[0]
            let entry = MemeWidgetEntry(
                date: now,
                meme: meme,
                image: store.loadImage(for: meme.id),
                isPlaceholder: false,
                showTitle: showTitle
            )
            return Timeline(entries: [entry], policy: .after(reload))
        }

        let totalEntries = min(entryCountOverride ?? batchCount, memes.count)   // never the same one twice
        let uniqueLimit = totalEntries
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
            let meme = memes[index]
            let entryDate = index == 0 ? now : firstSwitch.addingTimeInterval(Double(index - 1) * slot)
            entries.append(
                MemeWidgetEntry(
                    date: entryDate,
                    meme: meme,
                    image: imagesById[meme.id],
                    isPlaceholder: false,
                    showTitle: showTitle
                )
            )
        }
        return Timeline(entries: entries, policy: .after(reload))
    }
}

struct MemeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MemeWidgetReroll.kind, provider: MemeTimelineProvider()) { entry in
            MemeWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("tyDB Meme")
        .description("The same meme for everyone, a new one every hour.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct SendableClosure<Value>: @unchecked Sendable {
    let call: (Value) -> Void
    init(_ call: @escaping (Value) -> Void) { self.call = call }
}
