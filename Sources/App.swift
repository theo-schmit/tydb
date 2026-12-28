import SwiftUI
import WebKit
import WidgetKit
import os

/// The production site. A thin wrapper: the app is the site, nothing is bundled.
let site = TyDBSite.origin
/// Where the app opens: the feed itself, already playing. The bare address is the splash, which waits for a tap;
/// it is still there behind the wordmark.
let feed = TyDBSite.url("/?view=scrolling")
#if DEBUG
/// UI tests point the app elsewhere (`-tydbHome https://offline.invalid/` for the error screen).
let home = UserDefaults.standard.string(forKey: "tydbHome").flatMap(URL.init(string:)) ?? feed
#else
let home = feed
#endif
/// Hosts that stay inside the app (old and new site address). Everything else opens in Safari or its own app.
let inAppHosts: Set<String> = TyDBSite.hosts.union([home.host()!])

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The system relaunches us to deliver Save downloads that finished while suspended.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier.hasPrefix(ShareQueue.backgroundSessionPrefix) {   // a share's upload the extension handed off
            ShareQueue.shared.reconnectBackgroundUpload(identifier: identifier, completion: completionHandler)
            return
        }
        SaveManager.backgroundCompletion = completionHandler
        SaveManager.shared.reconnect()
    }
}

@main
struct tyDBApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var launched = false

    init() {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "-tydbWidgetAPI"), i + 1 < CommandLine.arguments.count {
            // A local server for the widget and Live Activity; "live" goes back to the site.
            let origin = CommandLine.arguments[i + 1]
            UserDefaults(suiteName: WidgetSharedStore.appGroupID)?.set(origin == "live" ? nil : origin, forKey: MemeWidgetStore.debugOriginKey)
        }
        if CommandLine.arguments.contains("-tydbShakeOnLaunch") {   // UI tests / screenshots: shake without a human
            Task { @MainActor in try? await Task.sleep(for: .seconds(8)); NotificationCenter.default.post(name: .tydbShake, object: nil) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "-tydbDemoSave"), i + 1 < CommandLine.arguments.count {
            SaveManager.shared.loadDemo(CommandLine.arguments[i + 1])
        }
        if CommandLine.arguments.contains("-tydbSeedShareQueue") {
            let q = ShareQueue.shared
            q.saveConfig(IngestConfig(discordWebhookURL: "http://127.0.0.1:1/mock-webhook", resolverEndpointURL: "none"))
            for item in q.items { q.remove(id: item.id) }
            _ = q.enqueueURL(URL(string: "https://www.tiktok.com/@creator/video/123456789")!)
        }
        if CommandLine.arguments.contains("-tydbSeedShareQueueMixed") {
            let q = ShareQueue.shared
            q.saveConfig(IngestConfig(discordWebhookURL: "http://127.0.0.1:1/mock-webhook", resolverEndpointURL: "none"))
            for item in q.items { q.remove(id: item.id) }
            let uploaded = q.enqueueURL(URL(string: "https://cdn.example.com/memes/cat-vibing.mp4")!)
            q.updateItem(uploaded.id, status: .uploaded, detail: "Uploaded to tyDB")
            let linkOnly = q.enqueueURL(URL(string: "https://www.instagram.com/reel/XYZ987/")!)
            q.updateItem(linkOnly.id, status: .linkOnly, detail: "Posted link (no media imported)")
            let failed = q.enqueueURL(URL(string: "https://www.tiktok.com/@creator/video/123456789")!)
            q.updateItem(failed.id, status: .failed, detail: "Could not connect to the server.")
        }
        if CommandLine.arguments.contains("-tydbSeedShareQueueCompletedOnly") {
            let q = ShareQueue.shared
            q.saveConfig(IngestConfig(discordWebhookURL: "http://127.0.0.1:1/mock-webhook", resolverEndpointURL: "none"))
            for item in q.items { q.remove(id: item.id) }
            let uploaded = q.enqueueURL(URL(string: "https://cdn.example.com/memes/cat-vibing.mp4")!)
            q.updateItem(uploaded.id, status: .uploaded, detail: "Uploaded to tyDB")
            let linkOnly = q.enqueueURL(URL(string: "https://www.instagram.com/reel/XYZ987/")!)
            q.updateItem(linkOnly.id, status: .linkOnly, detail: "Posted link (no media imported)")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ChromePreview.isOn { ChromePreview() }
                else if NativeSettings.shared.useNativeFeed { NativeRoot() } else { WebScreen() }
                #else
                if NativeSettings.shared.useNativeFeed { NativeRoot() } else { WebScreen() }
                #endif
            }
                .ignoresSafeArea()          // the site pads itself with env(safe-area-inset-*)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // Keep the screen awake while actively using tyDB; restore auto-lock when leaving active state.
                    UIApplication.shared.isIdleTimerDisabled = (phase == .active)
                    guard phase == .active else { return }
                    SaveManager.shared.becameActive()
                    WidgetCenter.shared.reloadTimelines(ofKind: MemeWidgetReroll.kind)   // free while the app is in front
                    Task {
                        await MemeLiveActivityManager.shared.ensureRunningIfEnabled()
                    }
                    Task {
                        await UpdateManager.shared.checkIfNeeded()
                    }
                    Task {
                        // Uploads wait their turn: at launch the connection belongs to the first video.
                        if !launched { launched = true; try? await Task.sleep(for: .seconds(4)) }
                        await ShareQueue.shared.processPending()
                    }
                }
        }
    }
}

struct WebScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = WebModel()
    @State private var showShareQueue = false
    private var queue = ShareQueue.shared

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
            SaveOverlay().frame(maxHeight: .infinity, alignment: .top).zIndex(2)
            #if DEBUG
            Text("\(model.reloads)").font(.system(size: 2)).foregroundStyle(.black).accessibilityIdentifier("reloads")
                .frame(maxHeight: .infinity, alignment: .bottom)
            #endif
        }
        .overlay(alignment: .bottomTrailing) {
            if !model.isImmersive {
                MenuTriggerButton(
                    pendingCount: queue.pendingCount,
                    hasFailed: queue.hasFailedItems
                ) {
                    queue.reload()
                    showShareQueue = true
                }
                .padding(.trailing, 16)
                .padding(.bottom, 28)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.isImmersive)
        .sheet(isPresented: $showShareQueue) {
            MenuSheet(webView: model.webView)
        }
        // Universal links (https://memes.marcomiralles.com/... or tyepicdb.com/...) arrive as a browsing-web activity and, in SwiftUI,
        // also through onOpenURL; both load the exact URL, cold launch or already running.
        .onAppear { SharerNamePrompt.start() }
        .onOpenURL { model.open($0) }
        // Shake to send a diagnostic report (log + screenshot + optional comment) to the tyDB server.
        .onReceive(NotificationCenter.default.publisher(for: .tydbShake)) { _ in Feedback.offer(webView: model.webView) }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { if let url = $0.webpageURL { model.open(url) } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.pauseMedia() }
        }
    }
}

struct MenuTriggerButton: View {
    let pendingCount: Int
    let hasFailed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            buttonLabel
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .accessibilityIdentifier("shareQueueButton")
        .accessibilityLabel("tyDB Menu")
    }

    @ViewBuilder
    private var buttonLabel: some View {
        let content = HStack(spacing: 5) {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
            if pendingCount > 0 {
                Text("\(pendingCount)")
                    .font(.caption2.monospacedDigit().bold())
            }
        }
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, pendingCount > 0 ? 11 : 10)
        .frame(minWidth: 36, minHeight: 36)
        .overlay(alignment: .topTrailing) {
            if hasFailed {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1))
                    .offset(x: 1, y: -1)
                    .accessibilityIdentifier("menuFailedDot")
            }
        }

        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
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
final class WebModel: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    var loadedOnce = false
    var error: String?
    var reloads = 0
    var isImmersive = false
    weak var webView: WKWebView?
    /// A link that arrived before the web view existed (cold launch).
    var pendingURL: URL?

    /// Load a universal link in place. Only our own https hosts; anything else is ignored.
    func open(_ url: URL) {
        guard url.scheme == "https", let host = url.host(), inAppHosts.contains(host) else { return }
        guard let webView else { pendingURL = url; return }
        error = nil
        isImmersive = false
        webView.load(URLRequest(url: url))
    }

    func pauseMedia() {
        webView?.pauseAllMediaPlayback()
    }

    func reload() {
        reloads += 1
        error = nil
        isImmersive = false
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
        // A Save link that navigated instead of clicking: download natively.
        if action.targetFrame?.isMainFrame != false, SaveBridge.isSaveURL(url) || (action.shouldPerformDownload && url.scheme == "https") {
            SaveManager.shared.enqueue(url: url, fileName: nil)
            return decisionHandler(.cancel)
        }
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

    /// The last line: a media file whose address didn't say so.
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let mime = response.response.mimeType ?? ""
        guard response.isForMainFrame, mime.hasPrefix("video/") || mime.hasPrefix("image/"), let url = response.response.url
        else { return decisionHandler(.allow) }
        SaveManager.shared.enqueue(url: url, fileName: response.response.suggestedFilename)
        decisionHandler(.cancel)
    }

    /// `target=_blank` and `window.open`: in-app hosts open in place, the rest go out.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if SaveBridge.isSaveURL(url) { SaveManager.shared.enqueue(url: url, fileName: nil) }
            else if let host = url.host(), inAppHosts.contains(host) { webView.load(action.request) }
            else { UIApplication.shared.open(url) }
        }
        return nil
    }

    /// The page is there to look at. Not `didFinish`, which waits for the `load` event and so for whatever images
    /// and videos the feed has started fetching: seconds of spinner over a page that was ready.
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) { reveal() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { reveal() }

    private func reveal() {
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
        isImmersive = false
        webView.reload()
    }

    private func fail(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }   // superseded navigation
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return }                // frame load interrupted (handed off)
        self.error = ns.localizedDescription
    }
}

/// Delivery is logged (`log stream --predicate 'category == "haptic"'`) so it can be checked on a simulator,
/// which has no Taptic Engine.
private let hapticLog = Logger(subsystem: "com.theoschmit.estudio.tydb", category: "haptic")

/// `window.webkit.messageHandlers.haptic.postMessage("prepare" | "light" | "medium")`: iOS WebKit has no
/// `navigator.vibrate`, so the feed's immersive mode primes the Taptic Engine at touch start (`"prepare"`)
/// and fires a crisp impact when it opens and closes.
@MainActor
final class HapticMessageHandler: NSObject, WKScriptMessageHandler {
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)

    override init() {
        super.init()
        light.prepare()
        medium.prepare()
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let kind = (message.body as? String) ?? "light"
        hapticLog.info("haptic \(kind, privacy: .public)")
        switch kind {
        case "prepare":
            light.prepare()
            medium.prepare()
        case "medium":
            medium.impactOccurred()
            medium.prepare()
        default:
            light.impactOccurred()
            light.prepare()
        }
    }
}

/// `window.webkit.messageHandlers.immersive.postMessage(true | false)`: hides native chrome
/// (such as the bottom-right Share Queue pill) while the web feed is in immersive mode.
final class ImmersiveMessageHandler: NSObject, WKScriptMessageHandler {
    weak var model: WebModel?
    init(model: WebModel) { self.model = model }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let active = (message.body as? Bool) ?? false
        Task { @MainActor [weak model] in
            model?.isImmersive = active
        }
    }
}

/// Answers `FlagNameBridge` replies; holds nothing, so the content controller retains no model.
final class FlagNameMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ c: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let origin = message.frameInfo.securityOrigin
        return (FlagNameBridge.reply(isMainFrame: message.frameInfo.isMainFrame,
                                     scheme: origin.protocol, host: origin.host), nil)
    }
}

struct WebView: UIViewRepresentable {
    let model: WebModel

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = false
        config.applicationNameForUserAgent = "tyDB-iOS/1"

        config.userContentController.addUserScript(SaveBridge.makeScript())
        config.userContentController.addUserScript(VideoScrubBridge.makeScript())
        config.userContentController.add(SaveMessageHandler(), name: SaveBridge.handlerName)
        config.userContentController.add(HapticMessageHandler(), name: "haptic")
        config.userContentController.add(ImmersiveMessageHandler(model: model), name: "immersive")
        config.userContentController.addUserScript(WKUserScript(
            source: "window.webkit.messageHandlers.tydbReady.postMessage(0)", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController.add(model, name: "tydbReady")
        config.userContentController.addScriptMessageHandler(FlagNameMessageHandler(), contentWorld: .page,
                                                             name: FlagNameBridge.handlerName)
        config.userContentController.addUserScript(Feedback.captureScript)
        #if DEBUG
        // `-tydbSaveForm window.open|location|anchor|mime`: a button that reaches a media file the given way.
        if let form = UserDefaults.standard.string(forKey: "tydbSaveForm") {
            config.userContentController.addUserScript(WKUserScript(source: """
            var u = document.querySelector('a[download]').href.split('?')[0], b = document.createElement('a'), form = '\(form)';
            b.textContent = 'Reach media'; b.setAttribute('role', 'button');
            b.style.cssText = 'position:fixed;left:0;right:0;top:45%;padding:30px;background:#06c;color:#fff;z-index:99999;text-align:center';
            if (form === 'anchor') { b.href = u; b.target = '_blank'; }
            else b.onclick = function () {
              if (form === 'window.open') window.open(u); else location.href = form === 'mime' ? '/apple-icon' : u;
            };
            setTimeout(function () { document.body.appendChild(b); }, 1500);   // hydration drops what it didn't render
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        #endif

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = model
        webView.uiDelegate = model
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false   // holding Save a moment too long opened the file in a browser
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
        webView.load(URLRequest(url: model.pendingURL ?? home))
        model.pendingURL = nil
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
