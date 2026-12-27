import SwiftUI
import WebKit
import os

/// Shake the phone: offer to send a diagnostic report (a text log, a screenshot, and an optional comment)
/// directly to the tyDB server (`POST /api/feedback`).
/// The page is only read, never changed: the script below snapshots state on demand and keeps a small ring of
/// console errors by wrapping `console.error` and listening for `error` / `unhandledrejection`.
extension Notification.Name { static let tydbShake = Notification.Name("tydbShake") }

extension UIWindow {
    /// Motion events travel the responder chain up to the window, whichever view holds focus.
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake { NotificationCenter.default.post(name: .tydbShake, object: nil) }
    }
}

@MainActor enum Feedback {
    static let log = Logger(subsystem: "com.theoschmit.estudio.tydb", category: "feedback")

    /// Runs at document start in every frame-less page load: a ring of the last 30 console errors.
    static let captureScript = WKUserScript(source: """
    (function () {
      if (window.__tydbErrors) return;
      var buf = window.__tydbErrors = [];
      function add(kind, msg) {
        buf.push(new Date().toISOString().slice(11, 23) + ' ' + kind + ': ' + String(msg).slice(0, 300));
        if (buf.length > 30) buf.shift();
      }
      var ce = console.error;
      console.error = function () {
        try { add('console.error', Array.prototype.map.call(arguments, function (a) {
          return a && a.message ? a.message : (typeof a === 'object' ? JSON.stringify(a) : a); }).join(' ')); } catch (e) {}
        return ce.apply(console, arguments);
      };
      addEventListener('error', function (e) { add('error', e.message + ' @' + (e.filename || '').split('/').pop() + ':' + e.lineno); });
      addEventListener('unhandledrejection', function (e) { add('unhandledrejection', e.reason && e.reason.message || e.reason); });
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true)

    /// Read-only page snapshot, returned as a JSON string.
    static let collectScript = """
    (function () {
      var r = function (el) { var b = el.getBoundingClientRect();
        return [Math.round(b.left), Math.round(b.top), Math.round(b.width), Math.round(b.height)].join(','); };
      var out = {};
      out.url = location.href; out.userAgent = navigator.userAgent;
      // The app router has no build id in its URLs; the hashed chunk names change with every build and identify it.
      out.nextVersion = window.next && window.next.version || null;
      out.webBuild = Array.prototype.slice.call(document.scripts).map(function (x) { return x.src; })
        .filter(function (u) { return u.indexOf('/_next/static/chunks/') > 0; }).slice(0, 4)
        .map(function (u) { return u.split('/').pop(); });
      out.deploymentId = (document.querySelector('script[src*="dpl="]') || {}).src ? document.querySelector('script[src*="dpl="]').src.split('dpl=')[1] : null;
      var vv = window.visualViewport;
      out.viewport = { innerWidth: innerWidth, innerHeight: innerHeight, dpr: devicePixelRatio,
        visualViewport: vv ? Math.round(vv.width) + 'x' + Math.round(vv.height) + ' scale ' + vv.scale : null,
        screen: screen.width + 'x' + screen.height, scrollY: Math.round(scrollY),
        safeAreaTop: getComputedStyle(document.documentElement).getPropertyValue('--sat') || null };
      out.prefersDark = matchMedia('(prefers-color-scheme: dark)').matches;
      out.reducedMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
      out.supports = {
        animationTimelineView: CSS.supports('animation-timeline', 'view()'),
        animationTimelineScroll: CSS.supports('animation-timeline', 'scroll()'),
        viewTimelineClass: typeof window.ViewTimeline === 'function' };
      out.localStorage = { audiodebug: localStorage.getItem('tydb-audiodebug') };
      out.immersive = !!document.querySelector('[data-immersive]');
      var vids = Array.prototype.slice.call(document.querySelectorAll('video'));
      out.videoCount = vids.length;
      out.videos = vids.slice(0, 12).map(function (v, i) {
        var b = v.getBoundingClientRect();
        return { i: i, src: (v.currentSrc || v.src || '').split('/').slice(-2).join('/').slice(0, 80),
          paused: v.paused, muted: v.muted, volume: v.volume, readyState: v.readyState, networkState: v.networkState,
          currentTime: +v.currentTime.toFixed(2), duration: isFinite(v.duration) ? +v.duration.toFixed(2) : null,
          errorCode: v.error ? v.error.code : null, rect: r(v), onScreen: b.bottom > 0 && b.top < innerHeight,
          opacity: getComputedStyle(v).opacity };
      });
      var secs = Array.prototype.slice.call(document.querySelectorAll('section'));
      out.sectionCount = secs.length;
      out.sectionsAtOpacity0 = secs.filter(function (s) { return getComputedStyle(s).opacity === '0'; }).length;
      out.sections = secs.slice(0, 12).map(function (s, i) {
        var cs = getComputedStyle(s), b = s.getBoundingClientRect();
        var anims = s.getAnimations ? s.getAnimations().map(function (a) {
          return (a.animationName || '?') + ':' + a.playState + ':' + (a.timeline && a.timeline.constructor.name); }) : null;
        return { i: i, opacity: cs.opacity, rect: r(s), onScreen: b.bottom > 0 && b.top < innerHeight,
          display: cs.display, visibility: cs.visibility, animationName: cs.animationName,
          animationTimeline: cs.animationTimeline || null, animationFillMode: cs.animationFillMode,
          animations: anims, hasVideo: !!s.querySelector('video'), hasImg: !!s.querySelector('img'),
          classes: s.className.toString().slice(0, 120) };
      });
      var cx = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
      out.centerElement = cx ? cx.tagName.toLowerCase() + (cx.className && cx.className.toString ? '.' + cx.className.toString().slice(0, 60) : '') : null;
      out.recentErrors = window.__tydbErrors || '(capture script not installed)';
      return JSON.stringify(out, null, 2);
    })()
    """

    nonisolated static func deviceModel() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return "\(sim) (Simulator)" }
        var u = utsname(); uname(&u)
        return withUnsafePointer(to: &u.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
    }

    static func appVersion() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// The native feed's current meme and playback state, set by the pager.
    static var nativePage: () -> (url: String, state: String)? = { nil }

    static func nativeSection() -> String {
        let d = UIDevice.current
        return """
        tyDB feedback report
        time:        \(ISO8601DateFormatter().string(from: Date()))
        device:      \(deviceModel())
        ios:         \(d.systemVersion)
        app build:   \(appVersion())
        user agent suffix: tyDB-iOS/1
        low power:   \(ProcessInfo.processInfo.isLowPowerModeEnabled)
        screen:      \(Int(UIScreen.main.bounds.width))x\(Int(UIScreen.main.bounds.height)) @\(UIScreen.main.scale)x
        interface:   \(UITraitCollection.current.userInterfaceStyle == .dark ? "dark" : "light")
        live act:    \(WidgetSharedStore.shared.liveActivityDiagnosticSummary())
        """
    }

    static func buildReport(webView: WKWebView?) async -> String {
        var text = nativeSection() + "\n\n--- page ---\n"
        guard let webView else { return text + "native feed: \(nativePage()?.state ?? "not running")\n" }
        do {
            let json = try await webView.evaluateJavaScript(collectScript) as? String
            text += json ?? "(page returned no data)"
        } catch {
            text += "(could not read the page: \(error.localizedDescription))"
        }
        return text + "\n"
    }

    /// Capture the key window downscaled to 1x logical screen points so the uploaded JPEG stays compact.
    static func screenshot() -> UIImage? {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }

    static func topController() -> UIViewController? {
        var vc = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    struct Payload: Encodable, Sendable {
        let comment: String
        let log: String
        let screenshotBase64: String?
        let screenshotMime: String
        let device: String
        let iosVersion: String
        let appVersion: String
        let pageUrl: String
    }

    enum UploadError: LocalizedError {
        case badStatus(Int, String?)

        var errorDescription: String? {
            switch self {
            case let .badStatus(code, message):
                if let message, !message.isEmpty { return message }
                return "Couldn't send feedback (HTTP \(code))."
            }
        }
    }

    static func endpointURL() -> URL {
        URL(string: "/api/feedback", relativeTo: home)!.absoluteURL   // POST survives an old→new host redirect (TyDBSite.session)
    }

    static func submit(comment: String, webView: WKWebView?, shot: UIImage?) async throws {
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let report = await buildReport(webView: webView)
        let jpegBase64 = shot?.jpegData(compressionQuality: 0.75)?.base64EncodedString()
        let payload = Payload(
            comment: trimmed,
            log: report,
            screenshotBase64: jpegBase64,
            screenshotMime: "image/jpeg",
            device: deviceModel(),
            iosVersion: UIDevice.current.systemVersion,
            appVersion: appVersion(),
            pageUrl: webView?.url?.absoluteString ?? nativePage()?.url ?? ""
        )
        try await upload(payload: payload)
    }

    static func upload(payload: Payload) async throws {
        let url = endpointURL()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("tyDB-iOS/1", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await TyDBSite.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let serverMessage = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            log.error("feedback upload failed status=\(status) url=\(url.absoluteString, privacy: .public)")
            throw UploadError.badStatus(status, serverMessage)
        }
        log.info("feedback uploaded status=\(status) url=\(url.absoluteString, privacy: .public)")
    }

    private static var busy = false

    /// Shake handler: capture a screenshot before presenting, then confirm and upload to `/api/feedback`.
    static func offer(webView: WKWebView?, skipConfirm: Bool = false) {
        guard !busy, let top = topController() else { return }
        // On top of a sheet that is still closing nothing would appear, and `busy` would block every later try.
        guard !top.isBeingDismissed else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                offer(webView: webView, skipConfirm: skipConfirm)
            }
            return
        }
        busy = true
        let shot = screenshot()      // before the sheet covers the page
        #if DEBUG
        if skipConfirm || UserDefaults.standard.bool(forKey: "tydbShakeSkipConfirm") {
            let comment = UserDefaults.standard.string(forKey: "tydbShakeComment") ?? ""
            Task { @MainActor in
                defer { busy = false }
                do {
                    try await submit(comment: comment, webView: webView, shot: shot)
                } catch {
                    log.error("feedback auto-upload failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return
        }
        #else
        if skipConfirm {
            Task { @MainActor in
                defer { busy = false }
                try? await submit(comment: "", webView: webView, shot: shot)
            }
            return
        }
        #endif

        weak var weakHost: FeedbackSheetController?
        let dismissSheet: @MainActor () -> Void = {
            guard let host = weakHost else {
                busy = false
                return
            }
            host.dismiss(animated: true) {
                host.finish()
            }
        }
        let sheetView = FeedbackSheetView(
            screenshot: shot,
            onSend: { comment in
                try await submit(comment: comment, webView: webView, shot: shot)
            },
            onCancel: dismissSheet,
            onSuccessDismiss: dismissSheet
        )
        let controller = FeedbackSheetController(rootView: sheetView) {
            busy = false
        }
        weakHost = controller
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = .medium
            sheet.prefersGrabberVisible = true
            sheet.delegate = controller
        }
        top.present(controller, animated: true)
    }
}

private final class FeedbackSheetController: UIHostingController<FeedbackSheetView>, UISheetPresentationControllerDelegate {
    private var onFinish: (() -> Void)?

    init(rootView: FeedbackSheetView, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        super.init(rootView: rootView)
        overrideUserInterfaceStyle = .dark
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { finish() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finish()
    }

    func finish() {
        let cb = onFinish
        onFinish = nil
        cb?()
    }
}

private struct FeedbackSheetView: View {
    let screenshot: UIImage?
    let onSend: @MainActor (String) async throws -> Void
    let onCancel: @MainActor () -> Void
    let onSuccessDismiss: @MainActor () -> Void

    @State private var comment = ""
    @State private var isSending = false
    @State private var sent = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send feedback?")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                Text("Sends a diagnostic log and a screenshot of this screen to the tyDB server.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                if let screenshot {
                    Image(uiImage: screenshot)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(.white.opacity(0.18), lineWidth: 1)
                        )
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 54)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(screenshot != nil ? "Screenshot included" : "Diagnostic log ready")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                    Text("Captured before this prompt opened")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            TextField("Add a comment (optional)", text: $comment, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.plain)
                .padding(12)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                )
                .foregroundStyle(.white)
                .disabled(isSending || sent)
                .accessibilityIdentifier("feedbackCommentField")

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("feedbackErrorLabel")
            } else if sent {
                Label("Feedback sent", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("feedbackSentLabel")
            }

            Spacer(minLength: 0)

            HStack(spacing: 12) {
                Button("Cancel") {
                    onCancel()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white)
                .font(.body.weight(.medium))
                .disabled(isSending)
                .accessibilityIdentifier("feedbackCancelButton")

                Button {
                    send()
                } label: {
                    HStack(spacing: 8) {
                        if isSending {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.black)
                            Text("Sending...")
                        } else if sent {
                            Text("Sent")
                        } else {
                            Text("Send")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background((isSending || sent) ? Color.white.opacity(0.6) : Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.black)
                    .font(.body.weight(.semibold))
                }
                .disabled(isSending || sent)
                .accessibilityIdentifier("feedbackSendButton")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .systemBackground))
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)       // or every child would take the sheet's identifier
        .accessibilityIdentifier("feedbackSheet")
    }

    private func send() {
        guard !isSending, !sent else { return }
        isSending = true
        errorMessage = nil
        let text = comment
        Task { @MainActor in
            do {
                try await onSend(text)
                isSending = false
                sent = true
                try? await Task.sleep(for: .milliseconds(750))
                onSuccessDismiss()
            } catch {
                isSending = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
