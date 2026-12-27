import SwiftUI
import UIKit

// OWNED BY THE ENGINE WORKER. One page of the feed: media, the UI worker's overlay, the engine's controls, and the
// page's taps. Layering (bottom → top): media, chrome.itemOverlay, controls.
//
// Taps, and why single taps are not delayed: the page is split in thirds. The middle third has only a single tap
// (pause/play), with no double tap to wait for, so it fires on touch-up. The outer thirds have the double tap
// (skip ∓5 s); a single tap there also toggles pause but must wait out the double-tap window (~250 ms), the
// documented cost of `require(toFail:)` (reels-physics §7). None of the taps gate the pager's pan, which never waits
// on any recognizer. Long press (0.3 s, 10 pt) toggles immersive and fails into the pan as soon as the finger moves.

@MainActor
final class PageView: UIView, UIGestureRecognizerDelegate {
    let item: FeedItem
    let media: MediaView
    let controls: PlayerControls
    let overlay: UIHostingController<AnyView>
    private let overlayContainer = PassthroughView()

    var onTogglePause: () -> Void = {}
    var onSkip: (Double) -> Void = { _ in }
    var onToggleImmersive: () -> Void = {}
    /// False while the pager is mid-settle: a touch then only catches the page.
    var tapsEnabled: () -> Bool = { true }

    init(item: FeedItem, overlay: AnyView) {
        self.item = item
        media = MediaView(item: item)
        controls = PlayerControls(isVideo: item.isVideo)
        self.overlay = UIHostingController(rootView: overlay)
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        accessibilityIdentifier = "enginePage-\(item.id)"
        self.overlay.view.backgroundColor = .clear
        self.overlay.safeAreaRegions = .all
        overlayContainer.passthrough = self.overlay.view
        for v in [media, overlayContainer, controls] as [UIView] {
            v.frame = bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(v)
        }
        self.overlay.view.frame = overlayContainer.bounds
        self.overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlayContainer.addSubview(self.overlay.view)

        let center = UITapGestureRecognizer(target: self, action: #selector(centerTap))
        let sideDouble = UITapGestureRecognizer(target: self, action: #selector(sideDoubleTap(_:)))
        sideDouble.numberOfTapsRequired = 2
        let sideSingle = UITapGestureRecognizer(target: self, action: #selector(centerTap))
        sideSingle.require(toFail: sideDouble)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        hold.minimumPressDuration = 0.3
        hold.allowableMovement = 10
        for g in [center, sideDouble, sideSingle, hold] {
            g.delegate = self
            g.cancelsTouchesInView = false
            addGestureRecognizer(g)
        }
        centerTapRecognizer = center
    }

    private var centerTapRecognizer: UITapGestureRecognizer?

    required init?(coder: NSCoder) { fatalError() }

    @objc private func centerTap() { if tapsEnabled(), item.isVideo { onTogglePause() } }

    @objc private func sideDoubleTap(_ g: UITapGestureRecognizer) {
        guard tapsEnabled(), item.isVideo else { return }
        onSkip(g.location(in: self).x < bounds.midX ? -PagerPhysics.skipSeconds : PagerPhysics.skipSeconds)
    }

    @objc private func longPress(_ g: UILongPressGestureRecognizer) {
        if g.state == .began, tapsEnabled() { onToggleImmersive() }
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false }
        guard g is UITapGestureRecognizer else { return true }
        let x = touch.location(in: self).x / max(bounds.width, 1)
        let inCenter = x > 1.0 / 3 && x < 2.0 / 3
        return (g === centerTapRecognizer) == inCenter
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: state

    func setImmersive(_ on: Bool, animated: Bool) {
        let apply = { self.overlayContainer.alpha = on ? 0 : 1 }
        overlayContainer.isUserInteractionEnabled = !on
        controls.setImmersive(on)
        if animated { UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply) } else { apply() }
    }
}

/// Lets touches through wherever the hosted SwiftUI content has nothing to hit.
@MainActor
final class PassthroughView: UIView {
    weak var passthrough: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let v = super.hitTest(point, with: event)
        return v === self || v === passthrough ? nil : v
    }
}
