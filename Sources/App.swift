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

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The system relaunches us to deliver Save downloads that finished while suspended.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        SaveManager.backgroundCompletion = completionHandler
    }
}

@main
struct tyDBApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "-tydbDemoSave"), i + 1 < CommandLine.arguments.count {
            SaveManager.shared.loadDemo(CommandLine.arguments[i + 1])
        }
        if CommandLine.arguments.contains("-tydbSeedShareQueue") {
            let q = ShareQueue.shared
            q.saveConfig(IngestConfig())
            for item in q.items { q.remove(id: item.id) }
            _ = try? q.enqueueData(Data("demo-video".utf8), fileName: "meme-clip.mp4", mimeType: "video/mp4")
            _ = q.enqueueURL(URL(string: "https://www.tiktok.com/@creator/video/123456789")!)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            WebScreen()
                .ignoresSafeArea()          // the site pads itself with env(safe-area-inset-*)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await ShareQueue.shared.processPending() }
                    }
                }
                .task {
                    await ShareQueue.shared.processPending()
                }
        }
    }
}

struct WebScreen: View {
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
            Button {
                queue.reload()
                showShareQueue = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.up.fill")
                        .font(.system(size: 13, weight: .semibold))
                    if queue.pendingCount > 0 {
                        Text("\(queue.pendingCount)")
                            .font(.caption2.monospacedDigit().bold())
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .accessibilityIdentifier("shareQueueButton")
            .padding(.trailing, 16)
            .padding(.bottom, 28)
        }
                .sheet(isPresented: $showShareQueue) {
            ShareQueueSheet()
        }
    }
}

struct ShareQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var webhookURL: String = ShareQueue.shared.config.discordWebhookURL
    @State private var resolverURL: String = ShareQueue.shared.config.resolverEndpointURL
    private var queue = ShareQueue.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if queue.items.isEmpty {
                        Text("No shared items yet. Share any image, video, or link to tyDB from the iOS share sheet.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(queue.items) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(item.status.label)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(statusColor(item.status).opacity(0.2), in: Capsule())
                                        .foregroundStyle(statusColor(item.status))
                                        .accessibilityIdentifier("status-\(item.title)")
                                }
                                if let detail = item.statusDetail {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { queue.items[$0].id }
                            for id in ids { queue.remove(id: id) }
                        }
                    }
                } header: {
                    HStack {
                        Text("Share Queue (\(queue.items.count))")
                        Spacer()
                        if !queue.items.isEmpty {
                            Button("Retry All") {
                                Task { await queue.processPending() }
                            }
                            .font(.caption)
                            .accessibilityIdentifier("retryQueueButton")
                        }
                    }
                }

                Section {
                    TextField("Discord Webhook URL (watched channel)", text: $webhookURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("webhookURLField")
                    TextField("Social Link Resolver URL (optional aipc)", text: $resolverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("resolverURLField")
                    Button("Save & Process Queue") {
                        queue.saveConfig(IngestConfig(discordWebhookURL: webhookURL, resolverEndpointURL: resolverURL))
                        Task { await queue.processPending() }
                    }
                    .accessibilityIdentifier("saveDestinationButton")
                } header: {
                    Text("Ingest Destination")
                } footer: {
                    Text("Media files and direct media URLs upload to the watched Discord channel webhook. Social page links (TikTok, X, Instagram, Reddit) stay queued until an aipc link resolver is set.")
                }

                if queue.items.contains(where: { $0.status == .uploaded }) {
                    Section {
                        Button("Clear Uploaded Items", role: .destructive) {
                            queue.clearCompleted()
                        }
                    }
                }
            }
            .navigationTitle("Share Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("closeQueueButton")
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func statusColor(_ status: ShareItem.Status) -> Color {
        switch status {
        case .uploaded: return .green
        case .uploading, .downloading, .queued: return .blue
        case .waitingForDestination, .needsResolver: return .orange
        case .failed: return .red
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
        if SaveBridge.isSaveURL(url) {   // a Save link that navigated instead of clicking: download natively
            SaveManager.shared.enqueue(url: url, fileName: nil, hint: nil)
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

    /// `target=_blank` and `window.open`: in-app hosts open in place, the rest go out.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if SaveBridge.isSaveURL(url) { SaveManager.shared.enqueue(url: url, fileName: nil, hint: nil) }
            else if let host = url.host(), inAppHosts.contains(host) { webView.load(action.request) }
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

        config.userContentController.addUserScript(SaveBridge.makeScript())
        config.userContentController.add(SaveMessageHandler(), name: SaveBridge.handlerName)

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
