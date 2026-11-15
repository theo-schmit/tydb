import ActivityKit
import AVFoundation
import Observation
import Photos
import UIKit
import UniformTypeIdentifiers
import WebKit

/// One card's Save: queued → downloading → saving → done (or failed / denied).
struct SaveJob: Identifiable, Equatable {
    enum State: Equatable { case queued, downloading, saving, done, failed(String), denied }
    let id = UUID()
    let url: URL
    var fileName: String
    var thumbnail: UIImage?
    var progress = 0.0
    var state = State.queued
}

/// Serial Save-to-Photos queue. Downloads run on a background URLSession (they survive the app being
/// suspended), one at a time; the overlay and the Live Activity both read from here.
@MainActor @Observable
final class SaveManager {
    static let shared = SaveManager()
    static var backgroundCompletion: (() -> Void)?
    /// Seconds a finished row stays up before clearing.
    static let linger: Duration = {
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "-tydbSaveLinger"), i + 1 < CommandLine.arguments.count,
           let n = Int(CommandLine.arguments[i + 1]) { return .seconds(n) }
        #endif
        return .seconds(3)
    }()

    private(set) var jobs: [SaveJob] = []
    var demo = false                      // screenshot mode: freeze states, no network
    @ObservationIgnored private var activity: Activity<DownloadAttributes>?
    @ObservationIgnored private var lastPushed = -1.0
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

    /// `hint` is the card's poster/image URL, for a thumbnail before the file exists.
    func enqueue(url: URL, fileName: String?, hint: URL?) {
        guard url.scheme == "https" || url.scheme == "http" else { return }
        // Tapping Save twice on the same item shouldn't download it twice.
        if jobs.contains(where: { $0.url == url && $0.state != .done }) { return }
        var job = SaveJob(url: url, fileName: Self.name(fileName, url))
        job.state = .queued
        jobs.append(job)
        let id = job.id
        if let hint {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: hint), let img = UIImage(data: data) else { return }
                if let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].thumbnail == nil { jobs[i].thumbnail = img }
            }
        }
        Task { _ = await Self.authorize() }   // ask up front, but never hold the download for the prompt
        pump()
    }

    func retry(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = .queued; jobs[i].progress = 0
        pump()
    }

    func dismiss(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        sync()
    }

    // MARK: queue

    private func pump() {
        guard !demo, !jobs.contains(where: { $0.state == .downloading || $0.state == .saving }),
              let i = jobs.firstIndex(where: { $0.state == .queued }) else { return sync() }
        jobs[i].state = .downloading
        let job = jobs[i]
        let task = session.downloadTask(with: job.url)
        task.taskDescription = "\(job.id.uuidString)|\(job.fileName)"
        task.resume()
        sync()
    }

    func progress(_ taskDesc: String?, _ p: Double) {
        guard let i = index(taskDesc) else { return }
        jobs[i].progress = p
        sync()
    }

    func downloaded(_ taskDesc: String?, file: URL?, error: String?) async {
        let i = index(taskDesc) ?? adopt(taskDesc)
        guard let i else { return }
        let id = jobs[i].id
        guard let file, error == nil else { return finish(id, .failed(error ?? "Download failed")) }
        jobs[i].progress = 1
        jobs[i].state = .saving
        sync()
        jobs[i].thumbnail = await Self.thumbnail(of: file) ?? jobs[i].thumbnail   // the real frame beats the page's hint
        guard await Self.authorize() else { try? FileManager.default.removeItem(at: file); return finish(id, .denied) }
        do {
            try await Self.saveToPhotos(file)
            finish(id, .done)
        } catch {
            try? FileManager.default.removeItem(at: file)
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
        jobs[i].state = state
        sync()
        if state == .done {
            Task {
                try? await Task.sleep(for: Self.linger)
                dismiss(id)
            }
        }
        pump()
    }

    private func index(_ desc: String?) -> Int? {
        guard let id = desc?.split(separator: "|").first.flatMap({ UUID(uuidString: String($0)) }) else { return nil }
        return jobs.firstIndex { $0.id == id }
    }

    /// The app was relaunched by the system to deliver a finished download: rebuild a row for it.
    private func adopt(_ desc: String?) -> Int? {
        guard let parts = desc?.split(separator: "|", maxSplits: 1), parts.count == 2 else { return nil }
        var job = SaveJob(url: URL(string: "about:blank")!, fileName: String(parts[1]))
        job.state = .downloading
        jobs.append(job)
        return jobs.count - 1
    }

    // MARK: Live Activity

    private func sync() {
        guard !demo, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let cur = jobs.first { $0.state == .downloading || $0.state == .saving }
            ?? jobs.first { if case .failed = $0.state { return true }; return $0.state == .denied }
            ?? jobs.first { $0.state == .done }
        guard let cur else { return endActivity() }
        let phase: DownloadAttributes.ContentState.Phase
        switch cur.state {
        case .done: phase = .done
        case .failed, .denied: phase = .failed
        case .saving: phase = .saving
        default: phase = .downloading
        }
        let state = DownloadAttributes.ContentState(fileName: cur.fileName, progress: cur.progress, phase: phase,
                                                    remaining: jobs.filter { $0.state == .queued }.count)
        // Throttle: ActivityKit rate-limits updates, and a 1% change isn't visible anyway.
        if phase == .downloading, abs(cur.progress - lastPushed) < 0.02, cur.progress < 1, activity != nil { return }
        lastPushed = cur.progress
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            Task { await activity.update(content) }
        } else {
            activity = try? Activity.request(attributes: DownloadAttributes(), content: content)
        }
        if phase == .done, jobs.allSatisfy({ $0.state == .done }) { endActivity(after: 4) }
    }

    private func endActivity(after seconds: Double = 0) {
        guard let a = activity else { return }
        activity = nil
        Task { await a.end(nil, dismissalPolicy: seconds > 0 ? .after(.now + seconds) : .immediate) }
    }

    // MARK: helpers

    static func name(_ given: String?, _ url: URL) -> String {
        if let given, !given.isEmpty { return given }
        let last = url.lastPathComponent
        return last.isEmpty ? "tyDB media" : last
    }

    nonisolated static func authorize() async -> Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if s == .notDetermined { return await PHPhotoLibrary.requestAuthorization(for: .addOnly) != .denied }
        return s == .authorized || s == .limited
    }

    nonisolated static func saveToPhotos(_ file: URL) async throws {
        let isVideo = UTType(filenameExtension: file.pathExtension)?.conforms(to: .movie) ?? false
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.shouldMoveFile = true
            req.addResource(with: isVideo ? .video : .photo, fileURL: file, options: opts)
        }
    }

    nonisolated static func thumbnail(of file: URL) async -> UIImage? {
        if let img = UIImage(contentsOfFile: file.path) { return img.preparingThumbnail(of: CGSize(width: 160, height: 160)) }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 160, height: 160)
        guard let (cg, _) = try? await gen.image(at: .zero) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Background-session callbacks arrive off the main actor; they just forward.
final class SaveSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        let d = t.taskDescription, p = e > 0 ? Double(w) / Double(e) : 0
        Task { @MainActor in SaveManager.shared.progress(d, p) }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let d = t.taskDescription
        if let code = (t.response as? HTTPURLResponse)?.statusCode, code >= 400 {
            Task { @MainActor in await SaveManager.shared.downloaded(d, file: nil, error: "Server error \(code)") }
            return
        }
        // The system deletes `location` when this returns, so move it now, under a name Photos can read.
        var ext = (d?.split(separator: "|").last.map(String.init) as NSString?)?.pathExtension ?? ""
        if ext.isEmpty, let mime = t.response?.mimeType { ext = UTType(mimeType: mime)?.preferredFilenameExtension ?? "" }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("save-\(UUID().uuidString).\(ext)")
        let moved = (try? FileManager.default.moveItem(at: location, to: dest)) != nil
        Task { @MainActor in await SaveManager.shared.downloaded(d, file: moved ? dest : nil, error: moved ? nil : "Download failed") }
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
      var hint = '', n = a;
      for (var i = 0; i < 8 && n && !hint; i++, n = n.parentElement) {
        var v = n.querySelector('video[poster]'), im = n.querySelector('img');
        hint = (v && v.poster) || (im && (im.currentSrc || im.src)) || '';
      }
      window.webkit.messageHandlers.\(handlerName).postMessage({url: a.href, name: a.getAttribute('download') || '', hint: hint});
    }, true);
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true) }

    /// Fallback for a Save link the script doesn't see (opened as a navigation): the CDN's `?download=1`.
    static func isSaveURL(_ url: URL) -> Bool {
        (url.scheme == "https" || url.scheme == "http")
            && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "download" && $0.value == "1" } == true
    }

    @MainActor static func handle(_ body: Any) {
        guard let m = body as? [String: Any], let s = m["url"] as? String, let url = URL(string: s) else { return }
        let name = (m["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        SaveManager.shared.enqueue(url: url, fileName: name, hint: (m["hint"] as? String).flatMap(URL.init(string:)))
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
/// rewinds to `0`, while native scrubber drags and the 3D gallery's detached `<video>` textures are untouched.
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
                if (v !== 0 && this.closest && this.closest('[data-index]')) return;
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
    /// `-tydbDemoSave single|stack|done|fail|live`: frozen states for screenshots, no network.
    func loadDemo(_ kind: String) {
        func art(_ a: UIColor, _ b: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 80, height: 80)).image { c in
                let g = CGGradient(colorsSpace: nil, colors: [a.cgColor, b.cgColor] as CFArray, locations: nil)!
                c.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 80, y: 80), options: [])
            }
        }
        func job(_ n: String, _ p: Double, _ s: SaveJob.State, _ a: UIColor, _ b: UIColor) -> SaveJob {
            var j = SaveJob(url: URL(string: "https://example.com/\(n)")!, fileName: n); j.progress = p; j.state = s
            j.thumbnail = art(a, b); return j
        }
        if kind.hasPrefix("http") { enqueue(url: URL(string: kind)!, fileName: nil, hint: nil); return }   // real download
        demo = true
        switch kind {
        case "single": jobs = [job("cat.mp4", 0.42, .downloading, .systemPink, .systemOrange)]
        case "done": jobs = [job("cat.mp4", 1, .done, .systemPink, .systemOrange)]
        case "fail": jobs = [job("cat.mp4", 0.3, .failed("x"), .systemPink, .systemOrange)]
        case "stack": jobs = [job("a.mp4", 1, .done, .systemTeal, .systemBlue), job("b.mp4", 0.64, .downloading, .systemPink, .systemOrange),
                              job("c.png", 0, .queued, .systemPurple, .systemIndigo), job("d.mp4", 0, .queued, .systemGreen, .systemMint)]
        default:   // "live": a real Live Activity at 64%
            jobs = [job("cat.mp4", 0.64, .downloading, .systemPink, .systemOrange)]
            demo = false
            activity = try? Activity.request(attributes: DownloadAttributes(), content: .init(
                state: .init(fileName: "cat.mp4", progress: 0.64, phase: .downloading, remaining: 2), staleDate: nil))
            demo = true
        }
    }
}
#endif

