import AVFoundation
import UIKit

// OWNED BY THE ENGINE WORKER. What a page draws its media with: an AVPlayerLayer for videos (poster on top until the
// layer has a frame, avfoundation-playback §1.4), a plain image view for images (no player).

@MainActor
final class MediaView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private let poster = UIImageView()
    private var readyObservation: NSKeyValueObservation?
    let item: FeedItem
    /// The media's own size, once the poster or the video says. The page hugs it.
    private(set) var naturalSize: CGSize? { didSet { if naturalSize != oldValue { onSizeKnown() } } }
    var onSizeKnown: () -> Void = {}

    init(item: FeedItem) {
        self.item = item
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        layer.cornerCurve = .continuous
        playerLayer.videoGravity = .resizeAspect   // memes carry captions in the frame: never crop them
        poster.contentMode = .scaleAspectFit
        poster.frame = bounds
        poster.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(poster)
        if !item.isStart, let url = item.isVideo ? item.thumbnail : item.url { load(url) }
    }

    required init?(coder: NSCoder) { fatalError() }

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            guard newValue !== playerLayer.player else { return }
            playerLayer.player = newValue
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.readyChanged() }
            }
        }
    }

    var isReadyForDisplay: Bool { playerLayer.isReadyForDisplay }

    private func readyChanged() {
        guard item.isVideo else { return }
        poster.isHidden = playerLayer.isReadyForDisplay
        if playerLayer.isReadyForDisplay, let s = playerLayer.player?.currentItem?.presentationSize, s.width > 0, s.height > 0 { naturalSize = s }
    }

    /// `box` with the media fitted into it, or all of it until the size is known.
    func fitted(in box: CGRect, alignTop: Bool) -> CGRect {
        guard let s = naturalSize else { return box }
        var r = AVMakeRect(aspectRatio: s, insideRect: box)
        if alignTop { r.origin.y = box.minY }
        return r
    }

    private func load(_ url: URL) {
        Task { [weak self] in
            // Fetch and decode off the main thread so the first frame on screen does not wait for it (reels-physics §6.3).
            guard let image = await Self.decode(url), let self else { return }
            self.poster.image = image
            if self.naturalSize == nil { self.naturalSize = image.size }
        }
    }

    private static var warmed = Set<URL>()
    /// Put posters in the URL cache before their pages exist, so pages flicked through quickly are not black.
    static func warm(_ items: some Sequence<FeedItem>) {
        for item in items {
            guard let url = item.isVideo ? item.thumbnail : item.url, !url.isFileURL, warmed.insert(url).inserted else { continue }
            URLSession.shared.dataTask(with: url).resume()
        }
    }

    nonisolated private static func decode(_ url: URL) async -> UIImage? {
        let data: Data? = url.isFileURL ? try? Data(contentsOf: url) : try? await URLSession.shared.data(from: url).0
        guard let data else { return nil }
        return await UIImage(data: data)?.byPreparingForDisplay()
    }
}
