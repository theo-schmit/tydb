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
    /// swap in place when the "Design" picker changes. `placement` follows too; the engine only has to lay out again.
    public static func live() -> any FeedChrome { LiveChrome() }
}

@MainActor
private struct LiveChrome: FeedChrome {
    func itemOverlay(item: FeedItem, playback: ItemPlayback, actions: FeedActions) -> AnyView {
        AnyView(Live { $0.itemOverlay(item: item, playback: playback, actions: actions) })
    }
    func header(state: FeedHeaderState, actions: FeedActions) -> AnyView {
        AnyView(Live { $0.header(state: state, actions: actions) })
    }

    func placement(in size: CGSize, safeArea: UIEdgeInsets, state: FeedHeaderState) -> MediaPlacement {
        ChromeFactory.make(NativeSettings.shared.chromeStyle).placement(in: size, safeArea: safeArea, state: state)
    }
    func status(_ status: FeedStatus, retry: @escaping () -> Void) -> AnyView {
        AnyView(Live { $0.status(status, retry: retry) })
    }

    private struct Live: View {
        let content: (any FeedChrome) -> AnyView
        var body: some View { content(ChromeFactory.make(NativeSettings.shared.chromeStyle)) }
    }
}
