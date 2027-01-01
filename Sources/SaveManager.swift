import ActivityKit
import Observation
import Photos
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// One Save: queued → downloading → saving → done (or failed / denied).
struct SaveJob: Identifiable, Equatable {
    enum State: Equatable { case queued, downloading, saving, done, failed(String), denied }
    let id = UUID()
    let url: URL
    var fileName: String
    var isVideo: Bool
    var progress: Double?                 // nil while the server hasn't said how big the file is
    var state = State.queued
    var file: URL?                        // downloaded, waiting for Photos access

    var isSettled: Bool {
        switch state {
        case .done, .failed, .denied: return true
        default: return false
        }
    }
    var isFailed: Bool { if case .failed = state { return true }; return false }
}

/// Serial Save-to-Photos queue. Downloads run on a background URLSession (they survive the app being
/// suspended), one at a time; the pill and the Live Activity both read from here. Jobs stay until the whole
/// batch has settled, so the pill can say "2 of 3".
@MainActor @Observable
final class SaveManager {
    static let shared = SaveManager()
    static var backgroundCompletion: (() -> Void)?
    /// Seconds a finished batch stays up before clearing.
    static let linger: Double = {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "-tydbSaveLinger"), i + 1 < CommandLine.arguments.count,
           let n = Double(CommandLine.arguments[i + 1]) { return n }
        #endif
        return 2
    }()

    private(set) var jobs: [SaveJob] = []
    var demo = false                      // screenshot mode: freeze states, no network
    @ObservationIgnored private var activity: Activity<DownloadAttributes>?
    @ObservationIgnored private var lastPushed = -1.0
    @ObservationIgnored private var clearTask: Task<Void, Never>?
    @ObservationIgnored private var authTask: Task<Bool, Never>?
    @ObservationIgnored private let delegate = SaveSessionDelegate()
    @ObservationIgnored private lazy var session: URLSession = {
        #if targetEnvironment(simulator)
        let c = URLSessionConfiguration.default   // the simulator's background-transfer daemon stalls at 0%
        #else
        let c = URLSessionConfiguration.background(withIdentifier: "com.theoschmit.estudio.tydb.save")
        #endif
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        return URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
    }()

    // MARK: entry points

    func enqueue(url: URL, fileName: String?) {
        guard url.scheme == "https" || url.scheme == "http" else { return }
        // Tapping Save twice on the same item shouldn't save it twice, but should retry one that didn't make it.
        if let old = jobs.first(where: { $0.url == url }) {
            if old.isFailed || old.state == .denied { retry() }
            return
        }
        if jobs.allSatisfy({ $0.state == .done }) { jobs.removeAll() }   // a new batch counts from one
        let name = Self.name(fileName, url)
        let type = UTType(filenameExtension: (name as NSString).pathExtension)
        jobs.append(SaveJob(url: url, fileName: name, isVideo: type?.conforms(to: .movie) ?? false))
        Task { _ = await authorize() }   // ask now, while the tap is fresh, but never hold the download for the prompt
        pump()
    }

    /// Everything that failed goes round again. A file that only lacked Photos access is not downloaded twice.
    func retry() {
        for i in jobs.indices where jobs[i].isFailed || jobs[i].state == .denied {
            if jobs[i].file != nil {
                jobs[i].state = .saving
                let id = jobs[i].id
                Task { await store(id) }
            } else {
                jobs[i].state = .queued; jobs[i].progress = nil
            }
        }
        pump()
    }

    /// The pill's "Allow Photos". iOS only lists Photos under Settings → tyDB once its own prompt has been
    /// answered, so as long as it hasn't been, show the prompt instead of sending anyone to a page without the switch.
    func allowPhotos() {
        if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined { return retry() }
        clearTask?.cancel()   // keep the file: access may be on when they come back
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
    }

    /// Back in the foreground, possibly from Settings: finish what was waiting for access.
    func becameActive() {
        guard !demo, jobs.contains(where: { $0.state == .denied }) else { return }
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited, .notDetermined: retry()
        default: scheduleClear()
        }
    }

    /// Relaunched to deliver downloads that finished without us: the session has to exist to hand them over.
    func reconnect() { _ = session }

    // MARK: queue

    private func pump() {
        guard !demo, !jobs.contains(where: { $0.state == .downloading || $0.state == .saving }),
              let i = jobs.firstIndex(where: { $0.state == .queued }) else { return changed() }
        jobs[i].state = .downloading
        let job = jobs[i]
        let task = session.downloadTask(with: job.url)
        task.taskDescription = "\(job.id.uuidString)|\(job.fileName)"
        task.resume()
        changed()
    }

    func progress(_ taskDesc: String?, _ p: Double?) {
        guard let i = index(taskDesc), jobs[i].state == .downloading else { return }
        jobs[i].progress = p
        sync()
    }

    func downloaded(_ taskDesc: String?, file: URL, isVideo: Bool) async {
        guard let i = index(taskDesc) ?? adopt(taskDesc) else { return }
        jobs[i].progress = 1
        jobs[i].isVideo = isVideo
        jobs[i].file = file
        jobs[i].state = .saving
        changed()
        await store(jobs[i].id)
    }

    private func store(_ id: UUID) async {
        guard let job = jobs.first(where: { $0.id == id }), let file = job.file else { return }
        // A download that finished in the background has only moments to reach Photos.
        let bg = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(bg) }
        guard await authorize() else { return finish(id, .denied) }
        do {
            try await Self.saveToPhotos(file, isVideo: job.isVideo)
            finish(id, .done)
        } catch {
            finish(id, .failed("Couldn't save"))
        }
    }

    func failed(_ taskDesc: String?, _ message: String) {
        guard let i = index(taskDesc) ?? adopt(taskDesc) else { return }
        finish(jobs[i].id, .failed(message))
    }

    func flushBackground() { Self.backgroundCompletion?(); Self.backgroundCompletion = nil }

    private func finish(_ id: UUID, _ state: SaveJob.State) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        if state != .denied, let file = jobs[i].file {
            try? FileManager.default.removeItem(at: file)
            jobs[i].file = nil
        }
        jobs[i].state = state
        pump()
        if jobs.allSatisfy(\.isSettled) {
            let ok = jobs.allSatisfy { $0.state == .done }
            UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error)
            AccessibilityNotification.Announcement(SavePill(jobs)?.text ?? "").post()
        }
    }

    /// After any change: the Live Activity, and clearing the pill once nothing is left to do.
    private func changed() {
        sync()
        clearTask?.cancel()
        if !jobs.isEmpty, jobs.allSatisfy(\.isSettled) { scheduleClear() }
    }

    private func scheduleClear() {
        guard !demo else { return }
        let ok = jobs.allSatisfy { $0.state == .done }
        clearTask?.cancel()
        clearTask = Task {
            try? await Task.sleep(for: .seconds(ok ? Self.linger : max(6, Self.linger)))   // longer when there's something to tap
            guard !Task.isCancelled else { return }
            for f in jobs.compactMap(\.file) { try? FileManager.default.removeItem(at: f) }
            jobs.removeAll()
            sync()
        }
    }

    private func index(_ desc: String?) -> Int? {
        guard let id = desc?.split(separator: "|").first.flatMap({ UUID(uuidString: String($0)) }) else { return nil }
        return jobs.firstIndex { $0.id == id }
    }

    /// The app was relaunched by the system to deliver a finished download: rebuild a job for it.
    private func adopt(_ desc: String?) -> Int? {
        guard let parts = desc?.split(separator: "|", maxSplits: 1), parts.count == 2 else { return nil }
        var job = SaveJob(url: URL(string: "about:blank")!, fileName: String(parts[1]), isVideo: false)
        job.state = .downloading
        jobs.append(job)
        return jobs.count - 1
    }

    // MARK: Live Activity

    private func sync() {
        guard !demo, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let cur = jobs.first { $0.state == .downloading || $0.state == .saving }
            ?? jobs.first { $0.isFailed || $0.state == .denied }
            ?? jobs.first { $0.state == .done }
        guard let cur else { return endActivity() }
        let phase: DownloadAttributes.ContentState.Phase
        switch cur.state {
        case .done: phase = .done
        case .failed, .denied: phase = .failed
        case .saving: phase = .saving
        default: phase = .downloading
        }
        let progress = cur.progress ?? 0
        let state = DownloadAttributes.ContentState(fileName: cur.fileName, progress: progress, phase: phase,
                                                    remaining: jobs.filter { $0.state == .queued }.count)
        // Throttle: ActivityKit rate-limits updates, and a 1% change isn't visible anyway.
        if phase == .downloading, abs(progress - lastPushed) < 0.02, progress < 1, activity != nil { return }
        lastPushed = progress
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            nonisolated(unsafe) let act = activity
            Task { await act.update(content) }
        } else if !jobs.allSatisfy(\.isSettled) {
            activity = try? Activity.request(attributes: DownloadAttributes(), content: content)
        }
        if phase == .done { endActivity(after: 4) }
    }

    private func endActivity(after seconds: Double = 0) {
        guard let a = activity else { return }
        activity = nil
        nonisolated(unsafe) let act = a
        Task { await act.end(nil, dismissalPolicy: seconds > 0 ? .after(.now + seconds) : .immediate) }
    }

    // MARK: Photos

    static func name(_ given: String?, _ url: URL) -> String {
        if let given, !given.isEmpty { return given }
        let last = url.lastPathComponent
        return last.isEmpty ? "tyDB media" : last
    }

    /// Add-only access. The first call shows the system prompt; calls made while it is up wait for the same answer.
    private func authorize() async -> Bool {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited: return true
        case .notDetermined: break
        default: return false
        }
        if let authTask { return await authTask.value }
        // Nobody is there to answer; `becameActive` asks when they are.
        guard UIApplication.shared.applicationState != .background else { return false }
        let task = Task { () -> Bool in
            let s = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            return s == .authorized || s == .limited
        }
        authTask = task
        defer { authTask = nil }
        return await task.value
    }

    nonisolated static func saveToPhotos(_ file: URL, isVideo: Bool) async throws {
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: isVideo ? .video : .photo, fileURL: file, options: nil)
                req.creationDate = Date()   // when it was saved, not the date inside the file, so it sorts as new
            }
        } catch {
            // Photos refuses an image whose bytes don't match its extension, which an archive has plenty of.
            guard !isVideo, let image = UIImage(contentsOfFile: file.path) else { throw error }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image).creationDate = Date()
            }
        }
    }
}

/// Background-session callbacks arrive off the main actor; they just forward.
final class SaveSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        let d = t.taskDescription, p = e > 0 ? Double(w) / Double(e) : nil
        Task { @MainActor in SaveManager.shared.progress(d, p) }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let d = t.taskDescription
        func fail(_ m: String) { Task { @MainActor in SaveManager.shared.failed(d, m) } }
        if let code = (t.response as? HTTPURLResponse)?.statusCode, code >= 400 { return fail("Server error \(code)") }
        // The name says what the file is, or failing that the server does. Anything else (an error page) isn't media.
        let name = d?.split(separator: "|", maxSplits: 1).last.map(String.init) ?? ""
        let types = [UTType(filenameExtension: (name as NSString).pathExtension), t.response?.mimeType.flatMap { UTType(mimeType: $0) }]
        guard t.response?.mimeType != "text/html",
              let type = types.compactMap({ $0 }).first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) })
        else { return fail("Not a photo or video") }
        // The system deletes `location` when this returns, so move it now, under a name Photos can read.
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("save-\(UUID().uuidString).\(type.preferredFilenameExtension ?? "")")
        guard (try? FileManager.default.moveItem(at: location, to: dest)) != nil else { return fail("Download failed") }
        let isVideo = type.conforms(to: .movie)
        Task { @MainActor in await SaveManager.shared.downloaded(d, file: dest, isVideo: isVideo) }
    }

    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let d = t.taskDescription, m = (error as NSError).code == NSURLErrorCancelled ? "Cancelled" : "Download failed"
        Task { @MainActor in SaveManager.shared.failed(d, m) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        Task { @MainActor in SaveManager.shared.flushBackground() }
    }
}

// MARK: web bridge

/// Turns a tap on a card's Save link into a native download. The anchor keeps its own click handler (the
/// site's check-mark confirmation); we only cancel the browser's default of opening the file.
enum SaveBridge {
    static let handlerName = "tydbSave"

    @MainActor static func makeScript() -> WKUserScript { WKUserScript(source: """
    document.addEventListener('click', function (e) {
      var a = e.target.closest && e.target.closest('a[download]');
      if (!a) return;
      e.preventDefault();
      window.webkit.messageHandlers.\(handlerName).postMessage({url: a.href, name: a.getAttribute('download') || ''});
    }, true);
    // Holding Save a moment too long is still Save. iOS makes no click of it, and would select the text nearby.
    var hold = 0, held = false, x = 0, y = 0;
    function selectable(v) { document.documentElement.style.webkitUserSelect = v ? '' : 'none'; }
    function letGo() { clearTimeout(hold); setTimeout(selectable, 300, true); }
    document.addEventListener('touchstart', function (e) {
      var a = e.target.closest && e.target.closest('a[download]');
      clearTimeout(hold); held = false;
      if (!a || e.touches.length !== 1) return;
      selectable(false);
      x = e.touches[0].clientX; y = e.touches[0].clientY;
      hold = setTimeout(function () { held = true; a.click(); }, 400);
    }, {capture: true, passive: true});
    document.addEventListener('touchmove', function (e) {
      if (Math.hypot(e.touches[0].clientX - x, e.touches[0].clientY - y) > 10) clearTimeout(hold);
    }, {capture: true, passive: true});
    document.addEventListener('touchcancel', letGo, true);
    document.addEventListener('touchend', function (e) {
      letGo();
      if (!held) return;
      held = false;
      e.preventDefault();
    }, {capture: true, passive: false});
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true) }

    private static let mediaExtensions: Set = ["mp4", "mov", "m4v", "jpg", "jpeg", "png", "webp", "gif", "heic"]

    /// A media file rather than a page: anything on the CDN, anything named like one, or a link asking to be
    /// downloaded. The app never shows one of these as a page, however the navigation came about; it saves it.
    static func isSaveURL(_ url: URL) -> Bool {
        guard url.scheme == "https" || url.scheme == "http" else { return false }
        return url.host() == "media.marcomiralles.com" || mediaExtensions.contains(url.pathExtension.lowercased())
            || URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "download" && $0.value == "1" } == true
    }

    @MainActor static func handle(_ body: Any) {
        guard let m = body as? [String: Any], let s = m["url"] as? String, let url = URL(string: s) else { return }
        let name = (m["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        SaveManager.shared.enqueue(url: url, fileName: name)
    }
}

final class SaveMessageHandler: NSObject, WKScriptMessageHandler {
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor in SaveBridge.handle(body) }
    }
}

/// Neutralises the feed's wall-clock `videoPosition` sync (commit 1e4dfc7) when an older web bundle
/// is still cached or deployed: feed `<video>` elements inside `[data-index]` only accept programmatic
/// rewinds to `0` (except inside immersive mode, whose scrubber seeks), while native scrubber drags and the 3D gallery's detached `<video>` textures are untouched.
enum VideoScrubBridge {
    @MainActor static func makeScript() -> WKUserScript {
        #if DEBUG
        let debugAttr = """
        var probe = document.createElement('span');
        probe.id = 'tydb-video-probe';
        probe.style.cssText = 'position:fixed;bottom:0;left:0;font-size:2px;color:#000;pointer-events:none;z-index:9999';
        var events = [];
        ['seeking', 'seeked'].forEach(function (ev) {
          document.addEventListener(ev, function (e) {
            var t = e.target;
            events.push(ev + '@' + (t && t.currentTime ? t.currentTime.toFixed(1) : '0'));
          }, true);
        });
        document.addEventListener('timeupdate', function (e) {
          var v = e.target;
          if (!v || v.tagName !== 'VIDEO') return;
          var sec = v.closest && v.closest('[data-index]');
          if (!sec || sec.hasAttribute('inert')) return;
          var idx = sec.getAttribute('data-index') || '0';
          if (v.dataset.tydbIdx !== idx) {
            v.dataset.tydbIdx = idx;
            delete v.dataset.tydbFirstTime;
          }
          if (v.dataset.tydbFirstTime === undefined && v.currentTime > 0) {
            v.dataset.tydbFirstTime = v.currentTime.toFixed(2);
          }
          if (!probe.isConnected && document.body) document.body.appendChild(probe);
          var lane = document.documentElement.dataset.lane || 'none';
          probe.textContent = 'videoStart=' + (v.dataset.tydbFirstTime || '0.00') + '|idx=' + idx + '|t=' + v.currentTime.toFixed(2) + '|controls=' + v.controls + '|lane=' + lane + '|ev=' + events.slice(-6).join(',');
        }, true);
        """
        #else
        let debugAttr = ""
        #endif
        return WKUserScript(source: """
        (function () {
          var origSetInterval = window.setInterval;
          window.setInterval = function (fn, delay) {
            if (delay === 2000 && typeof fn === 'function' && fn.toString().indexOf('videoPosition') !== -1) {
              return 0;
            }
            return origSetInterval.apply(this, arguments);
          };
          var desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'currentTime');
          if (desc && desc.get && desc.set) {
            Object.defineProperty(HTMLMediaElement.prototype, 'currentTime', {
              configurable: true,
              enumerable: true,
              get: desc.get,
              set: function (v) {
                if (v !== 0 && this.closest && this.closest('[data-index]') && !this.closest('[data-immersive]')) return;
                return desc.set.call(this, v);
              }
            });
          }
          var origPlay = HTMLMediaElement.prototype.play;
          HTMLMediaElement.prototype.play = function () {
            var self = this;
            var sec = self.closest && self.closest('[data-index]');
            var wasInert = sec ? sec.hasAttribute('inert') : false;
            var p = origPlay.apply(self, arguments);
            if (sec && !wasInert && self.dataset.tydbActiveIdx !== sec.getAttribute('data-index')) {
              self.dataset.tydbActiveIdx = sec.getAttribute('data-index') || '';
              if (desc && desc.set && self.currentTime > 0.25) desc.set.call(self, 0);
            }
            if (wasInert && p && typeof p.then === 'function') {
              p.then(function () {
                if (sec.hasAttribute('inert')) {
                  self.pause();
                  if (desc && desc.set) desc.set.call(self, 0);
                }
              }, function () {});
            }
            return p;
          };
          var touchStartY = 0, touchStartX = 0, touchBottomBand = false;
          document.addEventListener('touchstart', function (e) {
            var t = e.target;
            var v = t && t.tagName === 'VIDEO' ? t : (t && t.closest && t.closest('video'));
            if (v && v.controls && e.touches && e.touches.length === 1) {
              var rect = v.getBoundingClientRect();
              touchStartX = e.touches[0].clientX;
              touchStartY = e.touches[0].clientY;
              touchBottomBand = touchStartY >= rect.bottom - 72;
              if (touchBottomBand) e.stopPropagation();
            } else {
              touchBottomBand = false;
            }
          }, true);
          ['touchmove', 'touchend', 'touchcancel'].forEach(function (ev) {
            document.addEventListener(ev, function (e) {
              var t = e.target;
              var v = t && t.tagName === 'VIDEO' ? t : (t && t.closest && t.closest('video'));
              if (!v || !v.controls) return;
              if (touchBottomBand) {
                e.stopPropagation();
                return;
              }
              if (ev === 'touchmove' && e.touches && e.touches.length === 1) {
                var dx = Math.abs(e.touches[0].clientX - touchStartX);
                var dy = Math.abs(e.touches[0].clientY - touchStartY);
                if (dx > dy) e.stopPropagation();
              }
            }, true);
          });
          \(debugAttr)
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }
}

#if DEBUG
extension SaveManager {
    /// `-tydbDemoSave single|unknown|saving|stack|done|fail|denied|live`: frozen states for screenshots, no network.
    func loadDemo(_ kind: String) {
        func job(_ n: String, _ p: Double?, _ s: SaveJob.State) -> SaveJob {
            var j = SaveJob(url: URL(string: "https://example.com/\(n)")!, fileName: n, isVideo: n.hasSuffix("mp4")); j.progress = p; j.state = s
            return j
        }
        if kind.hasPrefix("http") {   // real downloads, comma separated
            for u in kind.split(separator: ",") { enqueue(url: URL(string: String(u))!, fileName: nil) }
            return
        }
        demo = true
        switch kind {
        case "single": jobs = [job("cat.mp4", 0.42, .downloading)]
        case "unknown": jobs = [job("cat.png", nil, .downloading)]
        case "saving": jobs = [job("cat.mp4", 1, .saving)]
        case "done": jobs = [job("cat.mp4", 1, .done)]
        case "fail": jobs = [job("cat.mp4", 0.3, .failed("x"))]
        case "denied": jobs = [job("cat.png", 1, .denied)]
        case "stack": jobs = [job("a.mp4", 1, .done), job("b.png", 0.64, .downloading), job("c.png", nil, .queued), job("d.mp4", nil, .queued)]
        default:   // "live": a real Live Activity at 64%
            jobs = [job("cat.mp4", 0.64, .downloading)]
            activity = try? Activity.request(attributes: DownloadAttributes(), content: .init(
                state: .init(fileName: "cat.mp4", progress: 0.64, phase: .downloading, remaining: 2), staleDate: nil))
        }
    }
}
#endif
