import SwiftUI

// OWNED BY THE UI WORKER.

@MainActor
public enum ChromeFactory {
    public static func make(_ style: ChromeStyle) -> any FeedChrome {
        switch style {
        case .faithful: FaithfulChrome()
        case .native: NativeChrome()
        }
    }

    /// Chrome that follows `NativeSettings.chromeStyle` by itself: hosts keep their hosting controllers and the views
    /// swap in place when the "Design" picker changes. (Where the media sits is still the engine's to change.)
    public static func live() -> any FeedChrome { LiveChrome() }

    /// What to show instead of a feed: loading, nothing found, or an error with a retry.
    public static func status(_ status: FeedStatus, style: ChromeStyle, retry: @escaping () -> Void) -> AnyView {
        switch style {
        case .faithful: AnyView(FaithfulStatus(status: status, retry: retry))
        case .native: AnyView(NativeStatus(status: status, retry: retry))
        }
    }
}

@MainActor
private struct LiveChrome: FeedChrome {
    func itemOverlay(item: FeedItem, playback: ItemPlayback, actions: FeedActions) -> AnyView {
        AnyView(Live { $0.itemOverlay(item: item, playback: playback, actions: actions) })
    }
    func header(state: FeedHeaderState, actions: FeedActions) -> AnyView {
        AnyView(Live { $0.header(state: state, actions: actions) })
    }

    private struct Live: View {
        let content: (any FeedChrome) -> AnyView
        var body: some View { content(ChromeFactory.make(NativeSettings.shared.chromeStyle)) }
    }
}
