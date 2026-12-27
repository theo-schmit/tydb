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

/// A widget reroll is for everyone: one small request, answered with the meme whose image this phone
/// normally has already. Without a connection nothing changes, so nobody ends up on a meme of their own.
/// On a server without the shared widget it steps through the cached batch instead, on this phone only.
public enum MemeWidgetReroll {
    public static let kind = "tyDBMemeWidget"

    public static func reroll(
        widgetStore: MemeWidgetStore = .shared,
        sharedStore: WidgetSharedStore = .shared,
        syncLiveActivity: @Sendable (CachedMeme) async -> Void = { await MemeLiveActivityManager.shared.sync(to: $0) }
    ) async {
        do {
            let state = try await widgetStore.rerollShared()
            await syncLiveActivity(state.meme)
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
            return
        } catch is SharedWidgetUnavailable {
        } catch {
            return
        }

        if let advanced = widgetStore.advanceRerollFromCache() {
            await syncLiveActivity(advanced.next)
            WidgetCenter.shared.reloadTimelines(ofKind: kind)

            // Refill cache asynchronously without blocking the tap path or timeline swap.
            if advanced.remainingUnused <= 2 {
                let pinned = advanced.next
                Task.detached(priority: .utility) {
                    if let fresh = try? await widgetStore.fetchBatch(count: 12), !fresh.isEmpty {
                        let merged = [pinned] + fresh.filter { $0.id != pinned.id }
                        widgetStore.saveCachedMemes(merged)
                        sharedStore.sharedMemeBatch = merged
                    }
                }
            }
            return
        }

        // Cold/empty cache fallback: fetch a fresh batch if offline isn't blocking us.
        let currentId = widgetStore.pinnedMemeId ?? widgetStore.loadCachedMemes().first?.id
        if let fresh = try? await widgetStore.fetchBatch(count: 12), !fresh.isEmpty {
            let candidates = fresh.filter { $0.id != currentId }
            if let next = candidates.first {
                let reordered = [next] + fresh.filter { $0.id != next.id }
                widgetStore.saveCachedMemes(reordered)
                sharedStore.sharedMemeBatch = reordered
                _ = widgetStore.advanceRerollFromCache()
                WidgetCenter.shared.reloadTimelines(ofKind: kind)
            }
        }
    }
}
