import SwiftUI
import WebKit

/// The production site. A thin wrapper: the app is the site, nothing is bundled.
let site = URL(string: "https://memes.marcomiralles.com/")!
#if DEBUG
/// UI tests point the app elsewhere (`-tydbHome https://offline.invalid/` for the error screen).
let home = UserDefaults.standard.string(forKey: "tydbHome").flatMap(URL.init(string:)) ?? site
#else
let home = site
#endif
/// Hosts that stay inside the app. Everything else opens in Safari or its own app.
let inAppHosts: Set<String> = [site.host()!, home.host()!]

@main
struct tyDBApp: App {
    var body: some Scene {
        WindowGroup {
            WebScreen()
                .ignoresSafeArea()          // the site pads itself with env(safe-area-inset-*)
                .preferredColorScheme(.dark)
        }
    }
}

struct WebScreen: View {
    @State private var model = WebModel()

    var body: some View {
        ZStack {
            Color.black
            WebView(model: model)
                .opacity(model.loadedOnce ? 1 : 0)
            if let error = model.error {
                ErrorView(message: error) { model.reload() }
            } else if !model.loadedOnce {
                ProgressView().tint(.white)
            }
            #if DEBUG
            Text("\(model.reloads)").font(.system(size: 2)).foregroundStyle(.black).accessibilityIdentifier("reloads")
                .frame(maxHeight: .infinity, alignment: .bottom)
            #endif
        }
    }
}

struct ErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 40))
            Text("Can't reach tyDB").font(.title3.bold())
            Text(message).font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 40)
            Button("Try Again", action: retry).buttonStyle(.borderedProminent).tint(.white)
                .foregroundStyle(.black).padding(.top, 6)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}

@Observable
final class WebModel: NSObject, WKNavigationDelegate, WKUIDelegate {
    var loadedOnce = false
    var error: String?
    var reloads = 0
    weak var webView: WKWebView?

    func reload() {
        reloads += 1
        error = nil
        guard let webView else { return }
        // A failed first load leaves no page to reload, so load home instead.
        if webView.url == nil { webView.load(URLRequest(url: home)) } else { webView.reload() }
    }

    @objc func pulled(_ control: UIRefreshControl) {
        reload()
        control.endRefreshing()
    }

    // MARK: navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        let isWeb = url.scheme == "https" || url.scheme == "http"
        // Subframes (embeds) load wherever they like; only top-level navigations leave the app.
        if isWeb, action.targetFrame?.isMainFrame == false {
            return decisionHandler(.allow)
        }
        if isWeb, let host = url.host(), inAppHosts.contains(host) {
            return decisionHandler(.allow)
        }
        if url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" {
            return decisionHandler(.allow)
        }
        UIApplication.shared.open(url)   // other sites → Safari; mailto:, discord:, etc. → their apps
        decisionHandler(.cancel)
    }

    /// `target=_blank` and `window.open`: in-app hosts open in place, the rest go out.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if let host = url.host(), inAppHosts.contains(host) { webView.load(action.request) }
            else { UIApplication.shared.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadedOnce = true
        error = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    private func fail(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }   // superseded navigation
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return }                // frame load interrupted (handed off)
        self.error = ns.localizedDescription
    }
}

struct WebView: UIViewRepresentable {
    let model: WebModel

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.applicationNameForUserAgent = "tyDB-iOS/1"

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = model
        webView.uiDelegate = model
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        let refresh = UIRefreshControl()
        refresh.tintColor = .white
        refresh.addTarget(model, action: #selector(WebModel.pulled(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceVertical = true

        model.webView = webView
        webView.load(URLRequest(url: home))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
