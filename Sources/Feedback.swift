import SwiftUI
import WebKit
import os

/// Shake the phone: offer to send a diagnostic report (a text log plus a screenshot) through the share sheet.
/// Nothing is uploaded by the app; the tester picks where it goes (Messages, Mail, AirDrop...).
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

    static func nativeSection() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let d = UIDevice.current
        return """
        tyDB feedback report
        time:        \(ISO8601DateFormatter().string(from: Date()))
        device:      \(deviceModel())
        ios:         \(d.systemVersion)
        app build:   \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))
        user agent suffix: tyDB-iOS/1
        low power:   \(ProcessInfo.processInfo.isLowPowerModeEnabled)
        screen:      \(Int(UIScreen.main.bounds.width))x\(Int(UIScreen.main.bounds.height)) @\(UIScreen.main.scale)x
        interface:   \(UITraitCollection.current.userInterfaceStyle == .dark ? "dark" : "light")
        """
    }

    static func buildReport(webView: WKWebView?) async -> String {
        var text = nativeSection() + "\n\n--- page ---\n"
        guard let webView else { return text + "(no web view)\n" }
        do {
            let json = try await webView.evaluateJavaScript(collectScript) as? String
            text += json ?? "(page returned no data)"
        } catch {
            text += "(could not read the page: \(error.localizedDescription))"
        }
        return text + "\n"
    }

    static func screenshot() -> UIImage? {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { return nil }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }

    static func topController() -> UIViewController? {
        var vc = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
        while let next = vc?.presentedViewController { vc = next }
        return vc
    }

    private static var busy = false

    /// Shake handler: confirm, then collect and open the share sheet.
    static func offer(webView: WKWebView?, skipConfirm: Bool = false) {
        guard !busy, let top = topController() else { return }
        busy = true
        let shot = screenshot()      // before the alert covers the page
        let go = {
            Task { @MainActor in
                defer { busy = false }
                let text = await buildReport(webView: webView)
                share(text: text, shot: shot, from: topController() ?? top)
            }
        }
        #if DEBUG
        if skipConfirm || UserDefaults.standard.bool(forKey: "tydbShakeSkipConfirm") { go(); return }   // simulator checks
        #else
        if skipConfirm { go(); return }
        #endif
        let alert = UIAlertController(title: "Send feedback?",
            message: "Shares a diagnostic log and a screenshot of this screen through the share sheet. Nothing is sent until you pick where.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in busy = false })
        alert.addAction(UIAlertAction(title: "Share report", style: .default) { _ in go() })
        top.present(alert, animated: true)
    }

    static func share(text: String, shot: UIImage?, from top: UIViewController) {
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
            .timeSeparator(.omitted)).replacingOccurrences(of: ":", with: "")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tydb-report-\(stamp)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var items: [URL] = []
        let logURL = dir.appendingPathComponent("tydb-report-\(stamp).txt")
        if (try? text.write(to: logURL, atomically: true, encoding: .utf8)) != nil { items.append(logURL) }
        if let png = shot?.pngData() {
            let pngURL = dir.appendingPathComponent("tydb-screen-\(stamp).png")
            if (try? png.write(to: pngURL)) != nil { items.append(pngURL) }
        }
        log.info("report ready \(logURL.path, privacy: .public)")
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        top.present(sheet, animated: true)
    }
}
