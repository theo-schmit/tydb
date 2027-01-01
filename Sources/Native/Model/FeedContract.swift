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
    /// Immersive mode: the page shows only the media, the player controls and the chrome's footer.
    public var isImmersive = false
    /// Where the media itself is drawn (aspect-fitted), in page coordinates. Captions that sit under the media follow it.
    public var mediaRect: CGRect = .zero
    public init(item: FeedItem) { self.item = item }
}

/// Feed-level state for the header.
@MainActor @Observable
public final class FeedHeaderState {
    public var topics: [Topic] = []
    /// nil = the random feed (site's "random"); otherwise a topic/search/related anchor.
    public var anchor: FeedAnchor?
    /// The lanes' title lines, each `x` points off its place: a title slides sideways with its own lane's page.
    /// nil = just `anchor`'s, in place.
    var titles: [LaneTitle]?
    struct LaneTitle: Equatable { var text: String, x: CGFloat }
    /// True while the side lane (horizontal swipe) is showing related/topic items.
    public var inSideLane = false
    public var isImmersive = false
    /// Review mode: the feed is the queue of flagged memes, and each one can be kept or deleted.
    public var isReview = false
    /// The current lane as a grid of stills instead of one at a time.
    public var isGrid = false
    /// The header's search field has the keyboard; a touch on the feed then only puts it away.
    public var isSearching = false
    public init() {}
}

/// What chrome can ask the engine to do.
@MainActor
public struct FeedActions {
    /// Back to the shuffle ("random").
    public var goHome: () -> Void = {}
    /// Results slide in as a lane to the right.
    public var search: (String) -> Void = { _ in }
    /// Start a new feed: a topic, or nil for a fresh shuffle (the start screen's tags).
    public var openFeed: (FeedAnchor?) -> Void = { _ in }
    /// Scroll up to the start screen, wherever in the feed this is, and back down to where the reader was.
    public var openStart: () -> Void = {}
    public var leaveStart: () -> Void = {}
    public var toggleGrid: () -> Void = {}
    public var openSideLane: () -> Void = {}
    public var flag: (FeedItem) -> Void = { _ in }
    public var unflag: (FeedItem, String?) -> Void = { _, _ in }
    /// The heart, on or off.
    public var like: (FeedItem) -> Void = { _ in }
    public var share: (FeedItem) -> Void = { _ in }
    public var save: (FeedItem) -> Void = { _ in }
    public var openMenu: () -> Void = {}
    public var openWrapped: () -> Void = {}
    public var enterReview: () -> Void = {}
    public var exitReview: () -> Void = {}
    /// Keep or delete in review mode; nil takes the decision back. Not set outside review mode.
    var vote: ((FeedItem, ReviewStore.Decision?) -> Void)?
    public init() {}
}

/// Where a chrome style wants the media in normal mode (immersive is always the full page).
public struct MediaPlacement: Equatable, Sendable {
    /// The media is aspect-fitted into this box, in page coordinates.
    public var box: CGRect
    /// Fit against the top of the box (the site's layout) instead of centered.
    public var alignTop = false
    public var cornerRadius: CGFloat = 0
    /// Player controls sit inside the media's bottom edge (the site) instead of along the bottom of the page.
    public var controlsInMedia = false
    public init(box: CGRect, alignTop: Bool = false, cornerRadius: CGFloat = 0, controlsInMedia: Bool = false) {
        self.box = box; self.alignTop = alignTop; self.cornerRadius = cornerRadius; self.controlsInMedia = controlsInMedia
    }
}

/// What the feed shows when it has no item to show.
public enum FeedStatus: Equatable, Sendable { case loading, empty, error(String) }

/// Where the engine asks for chrome. Implemented by the UI worker (UI/ChromeFactory.swift).
@MainActor
public protocol FeedChrome {
    /// Drawn over each page, above the media and below the engine's player controls' hit areas.
    func itemOverlay(item: FeedItem, playback: ItemPlayback, actions: FeedActions) -> AnyView
    /// Drawn once at the top of the feed (hidden in immersive mode by the engine).
    func header(state: FeedHeaderState, actions: FeedActions) -> AnyView
    /// The page above the first meme. `playback.isActive` while it is the one on screen.
    func start(state: FeedHeaderState, playback: ItemPlayback, actions: FeedActions) -> AnyView
    func placement(in size: CGSize, safeArea: UIEdgeInsets, state: FeedHeaderState) -> MediaPlacement
    /// Full-page view while there is nothing to show; `retry` reloads.
    func status(_ status: FeedStatus, retry: @escaping () -> Void) -> AnyView
}

public extension FeedChrome {
    func placement(in size: CGSize, safeArea: UIEdgeInsets, state: FeedHeaderState) -> MediaPlacement {
        MediaPlacement(box: CGRect(origin: .zero, size: size))
    }
    func status(_ status: FeedStatus, retry: @escaping () -> Void) -> AnyView {
        switch status {
        case .loading: AnyView(ProgressView().tint(.white))
        case .empty: AnyView(Text("Nothing here").foregroundStyle(.secondary))
        case .error(let message): AnyView(VStack(spacing: 12) { Text(message); Button("Try again", action: retry) }.foregroundStyle(.white))
        }
    }
}
