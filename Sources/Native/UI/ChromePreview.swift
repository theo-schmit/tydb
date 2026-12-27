#if DEBUG
import AVFoundation
import SwiftUI

// OWNED BY THE UI WORKER. `-tydbChromePreview 1`: the chrome over a still, hosted the way the engine hosts it
// (passthrough container, UIHostingController, header at the safe area), with stand-ins for the engine's controls row.
// Nothing here touches the network: every action only writes its name to the "preview.log" label.
//   -tydbPreviewItem video|image|landscape|square|long|bare   -tydbPreviewAnchor topic|search|lane
//   -tydbPreviewImmersive 1   -tydbPreviewStatus loading|empty|error   -tydbPreviewMedia <image path>

struct ChromePreview: View {
    static var isOn: Bool { arg("-tydbChromePreview") == "1" }
    static func arg(_ name: String) -> String? { UserDefaults.standard.string(forKey: String(name.dropFirst())) }

    @State private var log = PreviewLog()

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let s = Self.arg("-tydbPreviewStatus") {
                ChromeFactory.live().status(s == "error" ? .error("The Internet connection appears to be offline.") : s == "empty" ? .empty : .loading) { log.text = "retry" }
            } else {
                Host(log: log)
            }
            Text(log.text).font(.system(size: 2)).foregroundStyle(.black).accessibilityIdentifier("preview.log").allowsHitTesting(false)
        }
        .background(.black)
        .ignoresSafeArea()
        .sheet(isPresented: $log.menu) { MenuSheet(webView: nil) }
    }

    static let item: FeedItem = {
        let which = arg("-tydbPreviewItem") ?? "video"
        let file: (String, String) = switch which {
        case "image": ("fixture-img-pink", "jpg")
        case "landscape": ("fixture-v2", "mp4")
        case "square": ("fixture-v3", "mp4")
        default: ("fixture-v1", "mp4")
        }
        let url = arg("-tydbPreviewMedia").map { URL(fileURLWithPath: $0) } ?? Bundle.main.url(forResource: file.0, withExtension: file.1)!
        var i = FeedItem(id: "8075", mediaType: which == "image" ? .image : .video, fileName: url.lastPathComponent, title: "Kitchen Antics",
                         description: "A man **peeks** around a kitchen cabinet door, **glances** nervously, and quickly **dances** or skips across the floor in a comical, repeated motion. The humor stems from the **absurdity** of the exaggerated, rhythmic movement performed in a completely ordinary kitchen.",
                         transcript: "[Music playing]", url: url)
        switch which {
        case "image":
            i.id = "6120"; i.title = "Monday, Again"; i.transcript = "No transcript available."
            i.description = "A plain **pink square** stands in for the reader's will to live on a Monday morning."
        case "square":
            i.id = "7590"; i.title = "Kitchen Antics with a Feline Cameraman"
            i.transcript = "So the next thing I'm going to talk is Bro can you can you record properly?"
            i.songTitle = "Polozhenie - Slowed+Reverb"; i.songArtist = "niclas666"
            i.description = "A muscular man is **filming a video in the kitchen**, preparing to talk about fitness or nutrition, when he abruptly stops to **scold the camera operator**. The perspective then wildly shifts to a **shocked and expressive cat holding the camera**, revealing that the pet was filming the whole time. The humor stems from the absurdity of a cat operating a camera."
        case "landscape", "long":
            i.id = "4312"; i.title = "When Your Abuela Finds Out You Skipped Lunch and Calls the Whole Family About It Before You Even Get Home"
            i.transcript = "What do you mean you didn't eat?\n\nI made rice, I made beans, I made the chicken you like. Sit down. No, sit down. I'm calling your mother, and then I'm calling your aunt, and then we are going to talk about this as a family."
            i.transcriptOriginal = "¿Cómo que no comiste?\n\nHice arroz, hice frijoles, hice el pollo que te gusta. Siéntate. No, siéntate. Voy a llamar a tu mamá, y luego a tu tía, y luego vamos a hablar de esto en familia."
            i.transcriptLanguage = "Spanish"; i.songTitle = "Amor Prohibido"; i.songArtist = "Selena"
            i.description = "A grandmother **interrogates** her grandson over a skipped lunch, listing every dish she cooked while **dialing relatives** one by one. The escalation from a simple question to a **full family emergency** is the joke, and anyone raised by an abuela will recognise the exact tone of voice."
        case "bare":
            i.id = "9001"; i.title = nil; i.description = nil; i.transcript = nil
        default: break
        }
        return i
    }()

    static func still(_ item: FeedItem) async -> UIImage? {
        if item.url.pathExtension == "mp4" {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: item.url)); g.appliesPreferredTrackTransform = true
            g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero   // the fixtures flash white each second
            return try? await UIImage(cgImage: g.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image)
        }
        return UIImage(contentsOfFile: item.url.path)
    }

    private struct Host: UIViewControllerRepresentable {
        let log: PreviewLog
        func makeUIViewController(context: Context) -> PreviewController { PreviewController(log: log) }
        func updateUIViewController(_ vc: PreviewController, context: Context) {}
    }
}

@MainActor @Observable
final class PreviewLog { var text = "ready"; var menu = false }

@MainActor
private final class PreviewController: UIViewController {
    let log: PreviewLog, state = FeedHeaderState(), item = ChromePreview.item
    private let media = UIImageView(), chrome = ChromeFactory.live(), playback = ItemPlayback(item: ChromePreview.item)
    private var overlayBox = Passthrough(), headerBox = Passthrough()
    private let mute = PreviewController.icon("speaker.wave.2.fill"), full = PreviewController.icon("arrow.up.left.and.arrow.down.right")
    private let bar = UIView(), time = UILabel()

    init(log: PreviewLog) { self.log = log; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    private static func icon(_ name: String) -> UIImageView {
        let v = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)))
        v.tintColor = .white; v.contentMode = .center
        return v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        media.contentMode = .scaleAspectFit; media.clipsToBounds = true
        view.addSubview(media)

        state.topics = ["Latest", "Among Us", "Cats", "Family Guy", "Spongebob", "Minecraft", "Anime", "Skibidi", "Gym", "Office", "Politics", "Dogs"]
            .map { Topic(id: $0.lowercased().replacingOccurrences(of: " ", with: "-"), label: $0) }
        switch ChromePreview.arg("-tydbPreviewAnchor") {
        case "topic": state.anchor = FeedAnchor(kind: .topic, key: "family-guy", label: "Family Guy")
        case "search": state.anchor = FeedAnchor(kind: .search, key: "cat filming", label: "cat filming")
        case "lane": state.anchor = FeedAnchor(kind: .video, key: "8075", label: "Kitchen Antics"); state.inSideLane = true
        default: break
        }
        var a = FeedActions()
        let follow: (FeedAnchor?) -> Void = { [state, log, weak self] in
            state.anchor = $0; state.inSideLane = false; log.text = "anchor:\($0?.label ?? "random")"; self?.relayout()
        }
        a.goHome = { follow(nil) }
        a.openFeed = follow
        a.search = { follow(FeedAnchor(kind: .search, key: $0, label: $0)) }
        a.openStart = { [log] in log.text = "start" }
        a.toggleGrid = { [state, log] in state.isGrid.toggle(); log.text = "grid:\(state.isGrid)" }
        a.openSideLane = { [state, log, item, weak self] in state.anchor = .related(to: item); state.inSideLane = true; log.text = "sideLane"; self?.relayout() }
        a.flag = { [log] in log.text = "flag:\($0.id)" }
        a.share = { [log] in log.text = "share:\($0.id)" }
        a.save = { [log] in log.text = "save:\($0.id)" }
        a.openMenu = { [log] in log.menu = true }

        playback.isActive = true; playback.isPlaying = true; playback.duration = 24; playback.currentTime = 9
        host(chrome.itemOverlay(item: item, playback: playback, actions: a), in: overlayBox, fill: true)
        host(chrome.header(state: state, actions: a), in: headerBox, fill: false)

        time.text = "-0:15"; time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold); time.textColor = .white; time.textAlignment = .right
        bar.backgroundColor = .white.withAlphaComponent(0.28); bar.layer.cornerRadius = 1.5
        let fill = UIView(frame: CGRect(x: 0, y: 0, width: 90, height: 3)); fill.backgroundColor = .white; fill.layer.cornerRadius = 1.5; bar.addSubview(fill)
        for v in [mute, full, bar, time] { view.addSubview(v); if v !== full { v.isHidden = !item.isVideo } }
        if ChromePreview.arg("-tydbPreviewImmersive") == "1" { state.isImmersive = true; playback.isImmersive = true; headerBox.isHidden = true }

        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        Task { if let image = await ChromePreview.still(item) { media.image = image; relayout() } }
    }

    /// A tap that reached the page rather than the chrome.
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if view.hitTest(g.location(in: view), with: nil) === view { log.text = "page" }
    }

    private func host(_ content: AnyView, in box: Passthrough, fill: Bool) {
        let h = UIHostingController(rootView: content)
        h.view.backgroundColor = .clear
        if !fill { h.sizingOptions = .intrinsicContentSize }
        addChild(h)
        box.passthrough = h.view
        box.frame = view.bounds; box.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(box)
        box.addSubview(h.view)
        h.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            h.view.topAnchor.constraint(equalTo: fill ? box.topAnchor : box.safeAreaLayoutGuide.topAnchor, constant: fill ? 0 : -FaithfulLayout.headerReach),
            h.view.leadingAnchor.constraint(equalTo: box.leadingAnchor), h.view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        if fill { h.view.bottomAnchor.constraint(equalTo: box.bottomAnchor).isActive = true }
        h.didMove(toParent: self)
    }

    private func relayout() { view.setNeedsLayout(); UIView.animate(withDuration: 0.3) { self.view.layoutIfNeeded() } }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds, s = view.safeAreaInsets
        let place = state.isImmersive ? MediaPlacement(box: b) : chrome.placement(in: b.size, safeArea: s, state: state)
        var fit = place.box
        if let size = media.image?.size {
            fit = AVMakeRect(aspectRatio: size, insideRect: place.box)
            if place.alignTop { fit.origin.y = place.box.minY }
        }
        media.frame = fit
        media.layer.cornerRadius = place.cornerRadius
        playback.mediaRect = fit
        let right = place.controlsInMedia ? fit.maxX : b.width, left = place.controlsInMedia ? fit.minX : 0
        let y = place.controlsInMedia ? fit.maxY - 36 - 4 : b.height - max(s.bottom, 8) - 36
        full.frame = CGRect(x: right - 44, y: y, width: 36, height: 36)
        mute.frame = full.frame.offsetBy(dx: -36, dy: 0)
        time.frame = CGRect(x: mute.frame.minX - 40, y: y, width: 40, height: 36)
        bar.frame = CGRect(x: left + 14, y: y + 16.5, width: time.frame.minX - 22 - left, height: 3)
    }
}

/// The engine's PassthroughView with the `ChromeTarget` rule.
@MainActor
private final class Passthrough: UIView {
    weak var passthrough: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let v = super.hitTest(point, with: event)
        if v === self { return nil }
        return v === passthrough && !ChromeTarget.contains(point, in: self) ? nil : v
    }
}
#endif
