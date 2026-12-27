import SwiftUI
import UIKit

// OWNED BY THE ENGINE WORKER. One page of the feed: media, the UI worker's overlay, the engine's controls, and the
// page's taps. Layering (bottom → top): media, chrome.itemOverlay, controls.
//
// Taps act on touch-up, always: nothing waits to see whether a second tap is coming. In the outer thirds a second tap
// on the same side within the window makes the pair a skip of 5 s: it takes back the first tap's pause and skips. Only
// the picture and sound answer the first side tap at once; the pause icon and controls hold off until the window has
// passed, so a double tap shows its "+5s" and nothing else.
// While the controls are hidden, a tap where they live (the bottom strip) brings them up without pausing.
// None of the taps gate the pager's pan, which never waits
// on any recognizer. Long press (0.3 s, 10 pt) toggles immersive and fails into the pan as soon as the finger moves.
// In immersive mode two fingers zoom the media, 1x to 4x, and one finger then moves it around instead of paging. Only the
// media's transform changes, so the video plays on; back at 1x everything is as before.

@MainActor
final class PageView: UIView, UIGestureRecognizerDelegate {
    let item: FeedItem
    let media: MediaView
    let subtitles = SubtitleOverlayView()
    let controls: PlayerControls
    let overlay: UIHostingController<AnyView>
    private let playback: ItemPlayback
    private let overlayContainer = PassthroughView()

    var onTogglePause: () -> Void = {}
    var onSkip: (Double) -> Void = { _ in }
    var onToggleImmersive: () -> Void = {}
    /// False while the pager is mid-settle: a touch then only catches the page.
    var tapsEnabled: () -> Bool = { true }
    /// Whether this is the page on screen: only that one can be zoomed.
    var isSettled: () -> Bool = { true }
    /// Two fingers have the page: a swipe the first of them began is off.
    var onPinchBegan: () -> Void = {}
    var onZoomChanged: () -> Void = {}

    init(item: FeedItem, playback: ItemPlayback, overlay: AnyView) {
        self.item = item
        self.playback = playback
        media = MediaView(item: item)
        controls = PlayerControls(isVideo: item.isVideo)
        self.overlay = UIHostingController(rootView: overlay)
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        accessibilityIdentifier = "enginePage-\(item.id)"
        self.overlay.view.backgroundColor = .clear
        self.overlay.safeAreaRegions = .container    // the caption does not make room for the search's keyboard
        if item.isStart { media.isHidden = true; controls.isHidden = true }     // the overlay is the whole page
        else { overlayContainer.passthrough = self.overlay.view }
        for v in [media, subtitles, overlayContainer, controls] as [UIView] { addSubview(v) }
        media.onSizeKnown = { [weak self] in self?.place() }
        controls.onVisibilityChange = { [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.placeSubtitles()
            }
        }
        self.overlay.view.frame = overlayContainer.bounds
        self.overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlayContainer.addSubview(self.overlay.view)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        hold.minimumPressDuration = 0.3
        hold.allowableMovement = 10
        // The hold must fail first or its finger-up would also count as a tap; it fails on lift, so nothing waits.
        tap.require(toFail: hold)
        for g in [tap, hold] {
            g.delegate = self
            g.cancelsTouchesInView = false
            addGestureRecognizer(g)
        }
        singles = [tap, hold]
        zoomPan.maximumNumberOfTouches = 1
        for g in [pinch, zoomPan] as [UIGestureRecognizer] {     // these do cancel a button's touch
            g.delegate = self
            addGestureRecognizer(g)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The first tap of what may become a double tap.
    private var sideTap: (forward: Bool, at: CFTimeInterval)?

    @objc private func tapped(_ g: UITapGestureRecognizer) { tap(at: g.location(in: self)) }

    func tap(at p: CGPoint) {
        guard tapsEnabled() else { return }
        let first = sideTap
        sideTap = nil
        guard item.isVideo else { return controls.reveal() }
        let x = p.x / max(bounds.width, 1), now = CACurrentMediaTime()
        let forward: Bool? = x < 1.0 / 3 ? false : x > 2.0 / 3 ? true : nil
        if let forward, let first, first.forward == forward, now - first.at < PagerPhysics.doubleTapWindow {
            onTogglePause()     // back to how it was before the first tap, and only then let the controls look
            controls.quiet = false
            controls.showSkip(forward: forward)
            onSkip(forward ? PagerPhysics.skipSeconds : -PagerPhysics.skipSeconds)
            return
        }
        controls.quiet = false
        if !controls.isShown, controls.strip.contains(convert(p, to: controls)) { return controls.reveal() }
        if let forward {
            sideTap = (forward, now)
            controls.quiet = true
            DispatchQueue.main.asyncAfter(deadline: .now() + PagerPhysics.doubleTapWindow) { [weak self] in
                guard let self, self.sideTap?.at == now else { return }
                self.sideTap = nil
                self.controls.quiet = false
            }
        }
        onTogglePause()
    }

    @objc private func longPress(_ g: UILongPressGestureRecognizer) {
        if g.state == .began, tapsEnabled(), !isPinching { onToggleImmersive() }
    }

    // MARK: zoom (immersive only)

    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
    private lazy var zoomPan = UIPanGestureRecognizer(target: self, action: #selector(zoomPanned(_:)))
    private var singles: [UIGestureRecognizer] = []
    private(set) var zoom = Zoom.identity { didSet { media.transform = zoom.transform; if (oldValue.scale == 1) != (zoom.scale == 1) { onZoomChanged() } } }
    private var zoomSettle: UIViewPropertyAnimator?
    /// Where the gesture under way began.
    private var grip: (zoom: Zoom, at: CGPoint)?

    var isPinching: Bool { pinch.numberOfTouches > 1 }
    /// The media has the drag, not the pager.
    var isZoomed: Bool { zoom.scale > 1 || isPinching }

    private func fromCentre(_ g: UIGestureRecognizer) -> CGPoint {
        let p = g.location(in: self)
        return CGPoint(x: p.x - bounds.midX, y: p.y - bounds.midY)
    }

    /// Take hold of a media still settling, where it is drawn.
    private func catchZoom() {
        guard let a = zoomSettle else { return }
        a.stopAnimation(true)
        zoomSettle = nil
        zoom = Zoom(media.transform)
    }

    private func settleZoom(to end: Zoom, speed: CGFloat = 0) {
        guard end != zoom else { return }
        let way = hypot(end.offset.x - zoom.offset.x, end.offset.y - zoom.offset.y)
        let a = UIViewPropertyAnimator(duration: 0.4, timingParameters: UISpringTimingParameters(dampingRatio: 1, initialVelocity: CGVector(dx: way > 1 ? min(12, speed / way) : 0, dy: 0)))
        a.addAnimations { self.zoom = end }
        a.addCompletion { [weak self, weak a] _ in if let self, self.zoomSettle === a { self.zoomSettle = nil } }
        a.startAnimation()
        zoomSettle = a
    }

    func resetZoom() {
        zoomSettle?.stopAnimation(true)
        zoomSettle = nil
        grip = nil
        if zoom != .identity { zoom = .identity }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            catchZoom()
            for s in singles { s.isEnabled = false; s.isEnabled = true }     // neither a tap nor a hold any more
            sideTap = nil
            controls.quiet = false
            onPinchBegan()
            grip = (zoom, fromCentre(g))
            g.scale = 1
        case .changed:
            // With one finger left the "centre" is that finger: wait for the second, then go on from here.
            guard g.numberOfTouches > 1 else { grip = nil; return }
            guard let grip else { self.grip = (zoom, fromCentre(g)); g.scale = 1; return }
            zoom = grip.zoom.pinched(by: g.scale, from: grip.at, to: fromCentre(g))
        case .ended, .cancelled, .failed:
            let focus = grip?.at ?? .zero
            grip = nil
            settleZoom(to: zoom.settled(around: focus, media: media.bounds.size, page: bounds.size))
            onZoomChanged()
        default: break
        }
    }

    @objc private func zoomPanned(_ g: UIPanGestureRecognizer) {
        guard !isPinching || g.state == .ended || g.state == .cancelled else { return }
        switch g.state {
        case .began:
            catchZoom()
            g.setTranslation(.zero, in: self)       // the recognizer's slop is not part of it
            grip = (zoom, .zero)
        case .changed:
            guard let grip else { return }
            zoom = grip.zoom.panned(by: g.translation(in: self), media: media.bounds.size, page: bounds.size)
        case .ended, .cancelled:
            guard grip != nil, !isPinching else { return }
            grip = nil
            // A flick goes on a little, and stops at the edge.
            let v = g.velocity(in: self), rest: CGFloat = 0.12
            let thrown = Zoom(scale: zoom.scale, offset: CGPoint(x: zoom.offset.x + v.x * rest, y: zoom.offset.y + v.y * rest))
            settleZoom(to: thrown.settled(media: media.bounds.size, page: bounds.size), speed: hypot(v.x, v.y))
        default: break
        }
    }

    // MARK: UIGestureRecognizerDelegate

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === pinch { return immersive && isSettled() }
        if g === zoomPan { return immersive && zoom.scale > 1 && !isPinching }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if item.isStart { return false }
        if g === pinch { return true }      // two fingers are a pinch wherever they land, buttons included
        // A touch the chrome claimed (a button, the caption) is not for the player.
        if touch.view is UIControl || touch.view?.isDescendant(of: overlayContainer) == true { return false }
        if !immersive, placement.controlsInMedia, !mediaFrame.contains(touch.location(in: self)) { return false }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: state

    private var immersive = false
    /// Where the media is at 1x.
    private(set) var mediaFrame = CGRect.zero
    private(set) var placement = MediaPlacement(box: .zero)

    func setPlacement(_ p: MediaPlacement) {
        guard p != placement else { return }
        placement = p
        place()
    }

    override func layoutSubviews() { super.layoutSubviews(); place() }

    /// Media, overlay and controls for the current mode. Page-local, so swiping (a transform) never comes here.
    private func place() {
        guard bounds.width > 0 else { return }
        overlayContainer.frame = bounds
        let box = immersive || placement.box.isEmpty ? bounds : placement.box
        let rect = item.isStart ? bounds : media.fitted(in: box, alignTop: !immersive && placement.alignTop)
        mediaFrame = rect
        media.bounds.size = rect.size       // not `frame`, which means nothing while it is zoomed
        media.center = CGPoint(x: rect.midX, y: rect.midY)
        media.layer.cornerRadius = immersive ? 0 : placement.cornerRadius
        controls.frame = !immersive && placement.controlsInMedia ? rect : bounds
        controls.layoutIfNeeded()
        placeSubtitles()
        // Chrome keeps the normal-mode rect: it is only visible in normal mode.
        if !immersive, playback.mediaRect != rect { playback.mediaRect = rect }
    }

    /// Position Smart Captions at the bottom of the video, above controls when visible and above the immersive footer.
    private func placeSubtitles() {
        guard item.isVideo else { subtitles.isHidden = true; return }
        let target = mediaFrame.isEmpty ? bounds : mediaFrame
        let bottomInset: CGFloat
        if immersive {
            // Leave room for the immersive footer + player controls strip when visible.
            bottomInset = safeAreaInsets.bottom + PlayerControls.height + 44
        } else if controls.isShown {
            bottomInset = PlayerControls.height + 6
        } else {
            bottomInset = 12
        }
        let usableHeight = max(0, target.height - bottomInset)
        subtitles.frame = CGRect(x: target.minX, y: target.minY, width: target.width, height: usableHeight)
    }

    func setImmersive(_ on: Bool, animated: Bool) {
        immersive = on
        playback.isImmersive = on       // the chrome swaps its caption for the immersive footer
        let apply = { self.resetZoom(); self.place() }
        controls.setImmersive(on)
        if animated { UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply) } else { apply() }
    }
}

/// Lets touches through wherever the hosted SwiftUI content has nothing to hit.
/// On iOS 26 SwiftUI buttons have no UIView of their own, so `super.hitTest` returns `passthrough`
/// (the UIHostingController root view); `ChromeTarget.contains` distinguishes real controls from empty space.
@MainActor
final class PassthroughView: UIView {
    weak var passthrough: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let v = super.hitTest(point, with: event)
        if v === self { return nil }
        return v === passthrough && !ChromeTarget.contains(point, in: self) ? nil : v
    }
}
