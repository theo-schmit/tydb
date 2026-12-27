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

    init(item: FeedItem) {
        self.item = item
        super.init(frame: .zero)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect   // memes carry captions in the frame: never crop them
        poster.contentMode = .scaleAspectFit
        poster.frame = bounds
        poster.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(poster)
        if let url = item.isVideo ? item.thumbnail : item.url { load(url) }
    }

    required init?(coder: NSCoder) { fatalError() }

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            guard newValue !== playerLayer.player else { return }
            playerLayer.player = newValue
            poster.isHidden = item.isVideo && playerLayer.isReadyForDisplay
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                Task { @MainActor in if let self, self.item.isVideo { self.poster.isHidden = ready } }
            }
        }
    }

    var isReadyForDisplay: Bool { playerLayer.isReadyForDisplay }

    private func load(_ url: URL) {
        Task { [weak self] in
            // Fetch and decode off the main thread so the first frame on screen does not wait for it (reels-physics §6.3).
            guard let image = await Self.decode(url) else { return }
            self?.poster.image = image
        }
    }

    nonisolated private static func decode(_ url: URL) async -> UIImage? {
        let data: Data? = url.isFileURL ? try? Data(contentsOf: url) : try? await URLSession.shared.data(from: url).0
        guard let data else { return nil }
        return await UIImage(data: data)?.byPreparingForDisplay()
    }
}
