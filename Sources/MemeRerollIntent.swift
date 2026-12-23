import AppIntents
import Foundation
import WidgetKit

/// Interactive widget Reroll button — runs in-process inside the widget extension without launching tyDB.
public struct RerollWidgetMemeIntent: AppIntent {
    public static var title: LocalizedStringResource { "Reroll Widget Meme" }
    public static var openAppWhenRun: Bool { false }
    public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    public static var isDiscoverable: Bool { false }

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MemeWidgetReroll.reroll()
        return .result()
    }
}

/// Interactive Lock Screen / Dynamic Island Live Activity Reroll button — runs without launching tyDB.
/// With `authenticationPolicy = .alwaysAllowed` and `kSecAttrAccessibleAfterFirstUnlock` Keychain storage,
/// iOS allows this intent to execute directly from the Lock Screen without requiring unlock/Face ID.
public struct RerollMemeActivityIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource { "Reroll Lock Screen Meme" }
    public static var openAppWhenRun: Bool { false }
    public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    public static var isDiscoverable: Bool { false }

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MemeLiveActivityManager.shared.reroll()
        return .result()
    }
}

/// Coordinates instant widget rerolls using already-downloaded cached memes first,
/// refilling from `/api/widget?count=12` when `<= 2` unused memes remain.
public enum MemeWidgetReroll {
    public static func reroll(
        widgetStore: MemeWidgetStore = .shared,
        sharedStore: WidgetSharedStore = .shared
    ) async {
        var cached = widgetStore.loadCachedMemes()
        let currentId = sharedStore.pinnedWidgetMemeId ?? cached.first?.id

        // Prefer already-downloaded cached memes (instant swap!) that are not the current meme.
        let readyCandidates = cached.filter { $0.id != currentId && widgetStore.loadImage(for: $0.id) != nil }

        if let next = readyCandidates.first {
            // Rotate `next` to the front and move the previous current meme to the end so we don't repeat.
            var reordered = [next] + cached.filter { $0.id != next.id && $0.id != currentId }
            if let currentId, let cur = cached.first(where: { $0.id == currentId }) {
                reordered.append(cur)
            }
            widgetStore.saveCachedMemes(reordered)
            sharedStore.sharedMemeBatch = reordered
            sharedStore.pinnedWidgetMemeId = next.id
            WidgetCenter.shared.reloadTimelines(ofKind: "tyDBMemeWidget")

            // If remaining unused ready memes <= 2, refill in the background while preserving the pinned meme at index 0.
            let remainingUnused = readyCandidates.count - 1
            if remainingUnused <= 2, let fresh = try? await widgetStore.fetchBatch(count: 12), !fresh.isEmpty {
                let merged = [next] + fresh.filter { $0.id != next.id }
                widgetStore.saveCachedMemes(merged)
                sharedStore.sharedMemeBatch = merged
            }
            return
        }

        // No ready alternative in cache — try fetching a fresh batch. If offline, keep current meme unchanged.
        if let fresh = try? await widgetStore.fetchBatch(count: 12), !fresh.isEmpty {
            let candidates = fresh.filter { $0.id != currentId }
            if let next = candidates.first {
                let reordered = [next] + fresh.filter { $0.id != next.id }
                widgetStore.saveCachedMemes(reordered)
                sharedStore.sharedMemeBatch = reordered
                sharedStore.pinnedWidgetMemeId = next.id
                WidgetCenter.shared.reloadTimelines(ofKind: "tyDBMemeWidget")
            }
        }
    }
}
