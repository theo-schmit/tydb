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
    static let batchCount = 8
    static let entryInterval: TimeInterval = 15 * 60

    private let store: MemeWidgetStore

    init(store: MemeWidgetStore = .shared) {
        self.store = store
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
        let finish = SendableClosure(completion)
        Task {
            let timeline = await Self.buildTimeline(store: store, now: .now)
            finish.call(timeline)
        }
    }

    static func buildTimeline(store: MemeWidgetStore, now: Date) async -> Timeline<MemeWidgetEntry> {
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

        let entries = memes.enumerated().map { index, meme in
            let entryDate = now.addingTimeInterval(Double(index) * entryInterval)
            let image = store.loadImage(for: meme.id)
            return MemeWidgetEntry(date: entryDate, meme: meme, image: image, isPlaceholder: false)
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
        .description("A new meme from tyDB every 15 minutes.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct SendableClosure<Value>: @unchecked Sendable {
    let call: (Value) -> Void
    init(_ call: @escaping (Value) -> Void) { self.call = call }
}
