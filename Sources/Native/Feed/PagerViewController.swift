import AVFoundation
import SwiftUI
import UIKit

// OWNED BY THE ENGINE WORKER. The 2D pager: vertical through a lane, horizontal into and out of branches.
//
// A custom pan + closed-form spring rather than UICollectionView paging (reels-physics §1 lists both): the spec asks
// for a tunable flick threshold, a critically damped settle that carries the release velocity, and an interruptible
// settle on two axes, none of which isPagingEnabled exposes. Up to five pages exist at once — the settled page and its
// four neighbours — positioned by transform only, so a frame of dragging does no layout and no allocation.
//
// Gestures: one pan on the root, never waiting on any other recognizer (zero added latency). A zero-duration press
// recognizer catches a settling page on touch-down, before the pan's own slop, so grabbing mid-flight never jumps.
// Immersive mode is this same pager with the chrome faded out — same physics, handoff, mute and pool.

@MainActor
final class PagerViewController: UIViewController, UIGestureRecognizerDelegate {
    let store: FeedStore
    let coordinator = PlaybackCoordinator()
    let chrome: any FeedChrome
    let headerState = FeedHeaderState()
    private(set) var actions = FeedActions()

    private var pages: [String: PageView] = [:]
    private var neighbors: [PageDirection: FeedItem] = [:]
    private var settled: FeedItem?

    // Motion state. `offset` is along `axis`, positive toward the next page (down / right).
    private(set) var axis: Axis?
    private(set) var offset: CGFloat = 0
    private var dragStartRaw: CGFloat = 0
    private var spring: CriticalSpring?
    private var springStart: CFTimeInterval = 0
    private var springLink: CADisplayLink?
    private var grabbed = false
    private var dragging = false
    private(set) var isImmersive = false

    private var header: UIHostingController<AnyView>?
    private let headerContainer = PassthroughView()
    #if DEBUG
    private let debugLabel = UILabel()
    #endif

    init(source: any FeedSource, chrome: any FeedChrome) {
        store = FeedStore(source: source)
        self.chrome = chrome
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true

        actions.selectAnchor = { [weak self] in self?.store.select($0) }
        actions.openSideLane = { [weak self] in self?.animate(to: .right) }
        actions.share = { [weak self] in self?.share($0) }
        actions.flag = { _ in }   // TODO(native v1): flag flow (site's FlagNameBridge); deliberately a no-op for now
        actions.save = { _ in }   // TODO(native v1): SaveManager.enqueue with the media URL
        actions.openMenu = { [weak self] in self?.present(UIHostingController(rootView: MenuSheet(webView: nil)), animated: true) }

        let h = UIHostingController(rootView: chrome.header(state: headerState, actions: actions))
        h.view.backgroundColor = .clear
        h.sizingOptions = .intrinsicContentSize
        addChild(h)
        headerContainer.passthrough = h.view
        headerContainer.frame = view.bounds
        headerContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        h.view.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(h.view)
        NSLayoutConstraint.activate([
            h.view.topAnchor.constraint(equalTo: headerContainer.safeAreaLayoutGuide.topAnchor),
            h.view.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
            h.view.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
        ])
        view.addSubview(headerContainer)
        h.didMove(toParent: self)
        header = h

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        let catcher = UILongPressGestureRecognizer(target: self, action: #selector(handleCatch(_:)))
        catcher.minimumPressDuration = 0
        catcher.cancelsTouchesInView = false
        catcher.delaysTouchesBegan = false
        catcher.delegate = self
        view.addGestureRecognizer(catcher)

        coordinator.onAssignmentChange = { [weak self] in self?.bindPlayers() }
        coordinator.onTick = { [weak self] item in self?.tick(item) }
        coordinator.onStateChange = { [weak self] in self?.refreshControls() }
        store.onChange = { [weak self] in self?.storeChanged() }

        #if DEBUG
        debugLabel.font = .systemFont(ofSize: 2)
        debugLabel.textColor = UIColor.black.withAlphaComponent(0.05)
        debugLabel.accessibilityIdentifier = "engineDebug"
        debugLabel.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
        view.addSubview(debugLabel)
        #endif

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        store.start()
    }

    @objc private func willResignActive() { coordinator.suspend() }
    @objc private func didBecomeActive() { coordinator.resume() }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPages()
    }

    private func pageLength(_ a: Axis?) -> CGFloat { a == .horizontal ? view.bounds.width : view.bounds.height }

    private func dirs(_ a: Axis) -> (prev: PageDirection, next: PageDirection) { a == .vertical ? (.up, .down) : (.left, .right) }

    // MARK: store → pages

    private func storeChanged() {
        headerState.topics = store.topics
        headerState.anchor = store.lane.anchor
        headerState.inSideLane = store.depth > 0
        // Mid-motion the neighbour set stays as it is; a page that arrived meanwhile appears at the next settle.
        guard axis == nil, spring == nil else { return }
        rebuild()
    }

    /// Re-derive the settled page and its neighbours, create/drop page views, bind players, hand off.
    private func rebuild() {
        settled = store.current
        neighbors = [:]
        for d in PageDirection.allCases { neighbors[d] = store.neighbor(d) }
        let wanted = ([settled] + PageDirection.allCases.map { neighbors[$0] }).compactMap { $0 }
        let ids = Set(wanted.map(\.id))
        for (id, page) in pages where !ids.contains(id) {
            page.overlay.willMove(toParent: nil)
            page.removeFromSuperview()
            page.overlay.removeFromParent()
            pages[id] = nil
        }
        for item in wanted where pages[item.id] == nil { pages[item.id] = makePage(item) }
        coordinator.forgetPlaybacks(keeping: ids)
        // Pool priority: on screen, then down, right, left, up (reels-physics §6: next first, previous kept warm).
        coordinator.prepare([settled, neighbors[.down], neighbors[.right], neighbors[.left], neighbors[.up]].compactMap { $0 })
        bindPlayers()
        layoutPages()
        handoff()
        refreshControls()
    }

    private func makePage(_ item: FeedItem) -> PageView {
        let playback = coordinator.playback(for: item)
        let page = PageView(item: item, overlay: chrome.itemOverlay(item: item, playback: playback, actions: actions))
        addChild(page.overlay)
        page.frame = view.bounds
        page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(page, belowSubview: headerContainer)
        page.overlay.didMove(toParent: self)
        page.onTogglePause = { [weak self] in self?.coordinator.togglePause() }
        page.onSkip = { [weak self] in self?.coordinator.skip(by: $0) }
        page.onToggleImmersive = { [weak self] in self?.setImmersive(!(self?.isImmersive ?? false)) }
        page.tapsEnabled = { [weak self] in self.map { $0.spring == nil && !$0.wasSettlingAtTouch } ?? false }
        page.controls.mute.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.coordinator.setMuted(!NativeSettings.shared.isMuted)
        }, for: .touchUpInside)
        page.controls.fullscreen.addAction(UIAction { [weak self] _ in self?.setImmersive(!(self?.isImmersive ?? false)) }, for: .touchUpInside)
        page.controls.progress.onScrub = { [weak self] f, phase in self?.scrub(item, fraction: f, phase: phase) }
        page.setImmersive(isImmersive, animated: false)
        return page
    }

    private func bindPlayers() {
        for (id, page) in pages where page.item.isVideo { page.media.player = coordinator.player(for: id) }
    }

    // MARK: layout + handoff

    private func layoutPages() {
        let w = view.bounds.width, h = view.bounds.height
        let shift = CGPoint(x: axis == .horizontal ? offset : 0, y: axis == .vertical ? offset : 0)
        func place(_ item: FeedItem?, _ dx: CGFloat, _ dy: CGFloat) {
            guard let item, let page = pages[item.id] else { return }
            page.transform = CGAffineTransform(translationX: dx * w - shift.x, y: dy * h - shift.y)
        }
        // Neighbours on the other axis sit a whole page away and stay off screen while this axis moves.
        place(neighbors[.up], 0, -1)
        place(neighbors[.down], 0, 1)
        place(neighbors[.left], -1, 0)
        place(neighbors[.right], 1, 0)
        place(settled, 0, 0)
    }

    /// The 25% rule, evaluated on every offset change (drag frame, settle frame).
    private func handoff() {
        guard let settled else { coordinator.activate(nil); return }
        var target = settled
        if let a = axis {
            let d = dirs(a)
            let k = PagerMath.playingPage(offsetPages: offset / max(pageLength(a), 1),
                                          hasPrev: neighbors[d.prev] != nil, hasNext: neighbors[d.next] != nil)
            if k == 1, let n = neighbors[d.next] { target = n }
            if k == -1, let p = neighbors[d.prev] { target = p }
        }
        if target.id != coordinator.activeID {
            coordinator.activate(target)
        }
        updateDebug()
    }

    /// Drive the pager to `shown` on `a` — the one path for finger, spring and tests.
    func setOffset(_ shown: CGFloat, axis a: Axis) {
        if axis != a {
            axis = a
            // The drag's direction gets a player now if the pool had none for it (four neighbours, four slots).
            let d = dirs(a)
            coordinator.prepare([settled, neighbors[d.next], neighbors[d.prev], neighbors[.down], neighbors[.right]].compactMap { $0 })
        }
        offset = shown
        layoutPages()
        handoff()
    }

    // MARK: gestures

    private var wasSettlingAtTouch = false

    @objc private func handleCatch(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            wasSettlingAtTouch = spring != nil
            if spring != nil { freeze() }
        case .ended, .cancelled, .failed:
            // Touched and let go without dragging: finish the interrupted settle from where it was held.
            if grabbed, !dragging { release(velocity: 0) }
            grabbed = false
            DispatchQueue.main.async { self.wasSettlingAtTouch = false }
        default: break
        }
    }

    private func freeze() {
        guard let s = spring else { return }
        let t = CGFloat(CACurrentMediaTime() - springStart)
        stopSpring()
        grabbed = true
        if let a = axis { setOffset(s.value(at: t), axis: a) }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            if spring != nil { freeze() }
            dragging = true
            // A page still moving on one axis keeps that axis; otherwise lock from the first movement (§5).
            if axis == nil || abs(offset) < 0.5 {
                axis = nil
                offset = 0
                let a = PagerMath.lockAxis(translation: g.translation(in: view), velocity: g.velocity(in: view))
                setOffset(0, axis: a)
            }
            guard let a = axis else { return }
            let d = dirs(a)
            dragStartRaw = PagerMath.unconstrain(offset, hasPrev: neighbors[d.prev] != nil, hasNext: neighbors[d.next] != nil, pageLength: pageLength(a))
            g.setTranslation(.zero, in: view)   // absorb the recognizer's slop so the page does not jump
        case .changed:
            guard let a = axis else { return }
            let t = g.translation(in: view)
            let raw = dragStartRaw - (a == .vertical ? t.y : t.x)
            drag(toRaw: raw)
        case .ended, .cancelled:
            dragging = false
            grabbed = false
            guard let a = axis else { return }
            let v = g.velocity(in: view)
            release(velocity: -(a == .vertical ? v.y : v.x))
        default: break
        }
    }

    /// A finger position (unbounded) → shown offset, rubber-banded past the pages that exist.
    func drag(toRaw raw: CGFloat) {
        guard let a = axis else { return }
        let d = dirs(a)
        setOffset(PagerMath.constrain(raw, hasPrev: neighbors[d.prev] != nil, hasNext: neighbors[d.next] != nil, pageLength: pageLength(a)), axis: a)
    }

    /// Finger up with `velocity` (pt/s, positive toward next): pick the page and settle onto it.
    func release(velocity: CGFloat) {
        guard let a = axis else { return }
        let d = dirs(a), len = pageLength(a)
        var delta = PagerMath.pageDelta(offset: offset, velocity: velocity, pageLength: len)
        if delta == 1, neighbors[d.next] == nil { delta = 0 }
        if delta == -1, neighbors[d.prev] == nil { delta = 0 }
        startSpring(to: CGFloat(delta) * len, velocity: velocity, response: a == .vertical ? PagerPhysics.verticalResponse : PagerPhysics.horizontalResponse)
    }

    /// Chrome's openSideLane, and anything else that pages without a finger.
    func animate(to dir: PageDirection) {
        guard spring == nil, !dragging, neighbors[dir] != nil else { return }
        let a: Axis = dir == .up || dir == .down ? .vertical : .horizontal
        setOffset(0, axis: a)
        let sign: CGFloat = dir == .down || dir == .right ? 1 : -1
        startSpring(to: sign * pageLength(a), velocity: 0, response: a == .vertical ? PagerPhysics.verticalResponse : PagerPhysics.horizontalResponse)
    }

    private func startSpring(to target: CGFloat, velocity: CGFloat, response: Double) {
        stopSpring()
        spring = CriticalSpring(from: offset, target: target, velocity: velocity, response: response)
        springStart = CACurrentMediaTime()
        let link = CADisplayLink(target: SpringLinkProxy(self), selector: #selector(SpringLinkProxy.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // ProMotion (§6.1)
        link.add(to: .main, forMode: .common)
        springLink = link
    }

    private func stopSpring() {
        springLink?.invalidate()
        springLink = nil
        spring = nil
    }

    fileprivate func springTick() {
        guard let s = spring, let a = axis else { stopSpring(); return }
        let t = CGFloat(CACurrentMediaTime() - springStart)
        if s.isSettled(at: t) {
            stopSpring()
            setOffset(s.target, axis: a)
            finishSettle()
        } else {
            setOffset(s.value(at: t), axis: a)
        }
    }

    /// Advance the spring by hand (tests): `seconds` after it started.
    func stepSpring(to seconds: Double) {
        guard let s = spring, let a = axis else { return }
        if s.isSettled(at: CGFloat(seconds)) { stopSpring(); setOffset(s.target, axis: a); finishSettle() }
        else { setOffset(s.value(at: CGFloat(seconds)), axis: a) }
    }

    var isSettling: Bool { spring != nil }

    private func finishSettle() {
        guard let a = axis else { return }
        let len = pageLength(a), d = dirs(a)
        let delta = Int((offset / max(len, 1)).rounded())
        axis = nil
        offset = 0
        if delta == 1 { store.commit(d.next) } else if delta == -1 { store.commit(d.prev) }
        headerState.anchor = store.lane.anchor
        headerState.inSideLane = store.depth > 0
        rebuild()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Scrubbing the progress bar is not a swipe.
        !(touch.view is ProgressBar)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The catcher runs alongside everything; the pan alongside the page's taps and holds (they fail on movement).
        true
    }

    // MARK: controls

    func setImmersive(_ on: Bool) {
        guard on != isImmersive else { return }
        isImmersive = on
        headerState.isImmersive = on
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.headerContainer.alpha = on ? 0 : 1
        }
        headerContainer.isUserInteractionEnabled = !on
        for page in pages.values { page.setImmersive(on, animated: true) }
        updateDebug()
    }

    private func scrub(_ item: FeedItem, fraction: Double, phase: ProgressBar.Phase) {
        guard item.id == coordinator.activeID else { return }
        let d = coordinator.time(of: item).duration
        guard d > 0 else { return }
        coordinator.setScrubbing(phase != .ended)
        coordinator.seek(to: fraction * d, tolerance: phase == .ended ? .zero : CMTime(seconds: 0.1, preferredTimescale: 600))
        pages[item.id]?.controls.update(current: fraction * d, duration: d)
    }

    private func tick(_ item: FeedItem) {
        let t = coordinator.time(of: item)
        pages[item.id]?.controls.update(current: t.current, duration: t.duration)
        #if DEBUG
        if CACurrentMediaTime() - lastDebug > 0.1 { updateDebug() }
        #endif
    }

    private func refreshControls() {
        let muted = NativeSettings.shared.isMuted
        for page in pages.values {
            page.controls.setMuted(muted)
            page.controls.setPaused(page.item.id == coordinator.activeID && coordinator.isPaused)
            if page.item.isVideo {
                let t = coordinator.time(of: page.item)
                page.controls.update(current: t.current, duration: t.duration)
            }
        }
        updateDebug()
    }

    // MARK: share

    private func share(_ item: FeedItem) {
        let vc = UIActivityViewController(activityItems: [item.pageURL], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = view
        present(vc, animated: true)
    }

    // MARK: universal links

    /// `/v/<id>`: follow that meme. The feed API has no by-id lookup, so this anchors the current lane to it (the
    /// site's behaviour for an opened video) rather than showing the item itself first.
    func open(_ url: URL) {
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "v"), i + 1 < parts.count else { return }
        store.select(FeedAnchor(kind: .video, key: parts[i + 1], label: "Linked meme"))
    }

    // MARK: debug

    #if DEBUG
    private var lastDebug: CFTimeInterval = 0
    #endif

    /// Hidden label for UI tests: what plays, how many play, mute on every pooled player.
    var debugState: String {
        let active = coordinator.activeItem
        let t = active.map { coordinator.time(of: $0) } ?? (0, 0)
        let mutedPlayers = coordinator.slots.filter(\.player.isMuted).count
        return [
            "active=\(active?.id ?? "-")",
            "playing=\(coordinator.playingCount)",
            "max=\(coordinator.maxPlayingObserved)",
            "muted=\(NativeSettings.shared.isMuted ? 1 : 0)",
            "mutedPlayers=\(mutedPlayers)/\(coordinator.slots.count)",
            "paused=\(coordinator.isPaused ? 1 : 0)",
            "immersive=\(isImmersive ? 1 : 0)",
            "depth=\(store.depth)",
            "index=\(store.lane.activeIndex)",
            String(format: "t=%.2f", t.0),
            String(format: "d=%.2f", t.1),
            "tol=\(coordinator.lastSeekTolerance == .zero ? 0 : 1)",
        ].joined(separator: " ")
    }

    private func updateDebug() {
        #if DEBUG
        lastDebug = CACurrentMediaTime()
        let s = debugState
        if debugLabel.text != s { debugLabel.text = s; debugLabel.accessibilityValue = s }
        #endif
    }
}

private final class SpringLinkProxy: NSObject {
    weak var owner: PagerViewController?
    init(_ owner: PagerViewController) { self.owner = owner }
    @MainActor @objc func tick() { owner?.springTick() }
}
