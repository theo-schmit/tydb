import SwiftUI
import Observation

// SHARED CONTRACT (owned by the head) between the feed ENGINE (Feed/, Player/, NativeRoot.swift) and the
// UI ADAPTATIONS (UI/: faithful + native). The engine owns scrolling, playback and the player controls
// (center pause, mute, fullscreen, progress bar, -0:00, double-tap skip, hold → immersive). The UI owns
// everything else drawn over or around the feed: header/topic bar, caption (title, description, transcript,
// song), flag / share / save actions, menu entry, lane labels — in two styles chosen by NativeSettings.chromeStyle.

/// Per-item playback state the engine publishes; chrome may read it (e.g. to dim the caption while scrubbing).
@MainActor @Observable
public final class ItemPlayback {
    public let item: FeedItem
    /// This item is the one on screen (≥ 25% visible and chosen by the coordinator).
    public var isActive = false
    public var isPlaying = false
    public var isScrubbing = false
    public var currentTime: Double = 0
    public var duration: Double = 0
    public init(item: FeedItem) { self.item = item }
}

/// Feed-level state for the header.
@MainActor @Observable
public final class FeedHeaderState {
    public var topics: [Topic] = []
    /// nil = the random feed (site's "random"); otherwise a topic/search/related anchor.
    public var anchor: FeedAnchor?
    /// True while the side lane (horizontal swipe) is showing related/topic items.
    public var inSideLane = false
    public var isImmersive = false
    public init() {}
}

/// What chrome can ask the engine to do.
@MainActor
public struct FeedActions {
    public var selectAnchor: (FeedAnchor?) -> Void = { _ in }
    public var openSideLane: () -> Void = {}
    public var flag: (FeedItem) -> Void = { _ in }
    public var share: (FeedItem) -> Void = { _ in }
    public var save: (FeedItem) -> Void = { _ in }
    public var openMenu: () -> Void = {}
    public init() {}
}

/// Where the engine asks for chrome. Implemented by the UI worker (UI/ChromeFactory.swift).
@MainActor
public protocol FeedChrome {
    /// Drawn over each page, above the media and below the engine's player controls' hit areas.
    func itemOverlay(item: FeedItem, playback: ItemPlayback, actions: FeedActions) -> AnyView
    /// Drawn once at the top of the feed (hidden in immersive mode by the engine).
    func header(state: FeedHeaderState, actions: FeedActions) -> AnyView
}
