import SwiftUI

// OWNED BY THE ENGINE WORKER. The native feed's root: the UIKit pager hosted in SwiftUI, fed by the live site or, with
// `-tydbFixtures 1`, the bundled fixtures. Keeps the web wrapper's app-level duties: universal links, the sharer-name
// prompt and shake-to-report.

struct NativeRoot: View {
    @State private var link = PagerLink()

    init() { PlaybackCoordinator.configureAudioSessionOnce() }

    var body: some View {
        ZStack {
            if Self.isUnitTestHost {
                Color.black   // the unit tests build their own pagers; the host app stays idle
            } else {
                FeedPager(link: link, style: NativeSettings.shared.chromeStyle)
                SaveOverlay().frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .ignoresSafeArea()
        .onAppear { SharerNamePrompt.start() }
        .onOpenURL { link.open($0) }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { if let url = $0.webpageURL { link.open(url) } }
        .onReceive(NotificationCenter.default.publisher(for: .tydbShake)) { _ in Feedback.offer(webView: nil) }
    }

    static var isUnitTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }
}

/// Reaches the pager from SwiftUI callbacks; a link that arrives before it exists (cold launch) waits for it.
@MainActor
final class PagerLink {
    weak var pager: PagerViewController? { didSet { if let url = pending, let pager { pending = nil; pager.open(url) } } }
    private var pending: URL?
    func open(_ url: URL) { if let pager { pager.open(url) } else { pending = url } }
}

struct FeedPager: UIViewControllerRepresentable {
    let link: PagerLink
    let style: ChromeStyle

    func makeUIViewController(context: Context) -> PagerViewController {
        let source: any FeedSource = NativeSettings.shared.useFixtures ? FixtureFeedSource() : LiveFeedSource()
        let vc = PagerViewController(source: source, chrome: ChromeFactory.make(style))
        context.coordinator.style = style
        link.pager = vc
        return vc
    }

    final class Shown { var style: ChromeStyle? }
    func makeCoordinator() -> Shown { Shown() }

    func updateUIViewController(_ vc: PagerViewController, context: Context) {
        guard context.coordinator.style != style else { return }
        context.coordinator.style = style
        vc.setChrome(ChromeFactory.make(style))
    }
}
