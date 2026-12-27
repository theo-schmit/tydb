import SwiftUI

// OWNED BY THE UI WORKER. Stub until the faithful and native adaptations land.

@MainActor
public enum ChromeFactory {
    public static func make(_ style: ChromeStyle) -> any FeedChrome { PlaceholderChrome(style: style) }
}

@MainActor
struct PlaceholderChrome: FeedChrome {
    let style: ChromeStyle
    func itemOverlay(item: FeedItem, playback: ItemPlayback, actions: FeedActions) -> AnyView {
        AnyView(VStack { Spacer(); Text(item.title ?? item.id).font(.footnote).foregroundStyle(.white).padding() })
    }
    func header(state: FeedHeaderState, actions: FeedActions) -> AnyView {
        AnyView(Text(state.anchor?.label ?? "random").font(.headline).foregroundStyle(.white).padding(.top, 8))
    }
}
