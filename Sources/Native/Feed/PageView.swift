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

@MainActor
final class PageView: UIView, UIGestureRecognizerDelegate {
    let item: FeedItem
    let media: MediaView
    let controls: PlayerControls
    let overlay: UIHostingController<AnyView>
    private let playback: ItemPlayback
    private let overlayContainer = PassthroughView()

    var onTogglePause: () -> Void = {}
    var onSkip: (Double) -> Void = { _ in }
    var onToggleImmersive: () -> Void = {}
    /// False while the pager is mid-settle: a touch then only catches the page.
    var tapsEnabled: () -> Bool = { true }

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
        for v in [media, overlayContainer, controls] as [UIView] { addSubview(v) }
        media.onSizeKnown = { [weak self] in self?.place() }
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
        if g.state == .began, tapsEnabled() { onToggleImmersive() }
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if item.isStart { return false }
        // A touch the chrome claimed (a button, the caption) is not for the player.
        if touch.view is UIControl || touch.view?.isDescendant(of: overlayContainer) == true { return false }
        if !immersive, placement.controlsInMedia, !media.frame.contains(touch.location(in: self)) { return false }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: state

    private var immersive = false
    private(set) var placement = MediaPlacement(box: .zero)

    /// Animated, the media and the caption under it move together: the header's title line pushes the media down and
    /// the caption gives up the room.
    func setPlacement(_ p: MediaPlacement, animated: Bool) {
        guard p != placement else { return }
        placement = p
        guard animated, !item.isStart else { return place() }
        withAnimation(.smooth(duration: 0.22)) {
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { self.place() }
        }
    }

    override func layoutSubviews() { super.layoutSubviews(); place() }

    /// Media, overlay and controls for the current mode. Page-local, so swiping (a transform) never comes here.
    private func place() {
        guard bounds.width > 0 else { return }
        overlayContainer.frame = bounds
        let box = immersive || placement.box.isEmpty ? bounds : placement.box
        let rect = item.isStart ? bounds : media.fitted(in: box, alignTop: !immersive && placement.alignTop)
        media.frame = rect
        media.layer.cornerRadius = immersive ? 0 : placement.cornerRadius
        controls.frame = !immersive && placement.controlsInMedia ? rect : bounds
        controls.layoutIfNeeded()
        // Chrome keeps the normal-mode rect: it is only visible in normal mode.
        if !immersive, playback.mediaRect != rect { playback.mediaRect = rect }
    }

    func setImmersive(_ on: Bool, animated: Bool) {
        immersive = on
        playback.isImmersive = on       // the chrome swaps its caption for the immersive footer
        let apply = { self.place() }
        controls.setImmersive(on)
        if animated { UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply) } else { apply() }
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
