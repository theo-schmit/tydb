import AVFoundation
import SafariServices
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
final class PagerViewController: UIViewController, UIGestureRecognizerDelegate, @preconcurrency SFSafariViewControllerDelegate {
    let store: FeedStore
    let coordinator = PlaybackCoordinator()
    private(set) var chrome: any FeedChrome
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
    private var statusHost: UIHostingController<AnyView>?
    private var shownStatus: FeedStatus?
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

        actions.goHome = { [weak self] in self?.goHome() }
        actions.search = { [weak self] in self?.search($0) }
        actions.openFeed = { [weak self] in self?.openFeed($0) }
        actions.setCovered = { [weak self] in if $0 { self?.coordinator.hold(.covered) } else { self?.coordinator.release(.covered) } }
        actions.openSideLane = { [weak self] in self?.openSideLane() }
        actions.share = { [weak self] in self?.share($0) }
        actions.flag = { [weak self] in self?.flag($0) }
        actions.save = { SaveManager.shared.enqueue(url: $0.url, fileName: $0.fileName) }
        actions.openMenu = { [weak self] in self?.present(UIHostingController(rootView: MenuSheet(webView: nil)), animated: true) }

        headerContainer.frame = view.bounds
        headerContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(headerContainer)
        installHeader()

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        pagerPan = pan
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
        Feedback.nativePage = { [weak self] in self.flatMap { p in p.store.current.map { ($0.pageURL.absoluteString, p.debugState) } } }
        store.start()
    }

    private func installHeader() {
        if let old = header { old.willMove(toParent: nil); old.view.removeFromSuperview(); old.removeFromParent() }
        let h = UIHostingController(rootView: chrome.header(state: headerState, actions: actions))
        h.view.backgroundColor = .clear
        h.sizingOptions = .intrinsicContentSize
        h.safeAreaRegions = []
        addChild(h)
        headerContainer.passthrough = h.view
        h.view.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(h.view)
        NSLayoutConstraint.activate([
            h.view.topAnchor.constraint(equalTo: headerContainer.safeAreaLayoutGuide.topAnchor, constant: -FaithfulLayout.headerReach),
            h.view.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
            h.view.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
        ])
        h.didMove(toParent: self)
        header = h
    }

    /// Swap the design without touching the feed: same item, same player, same playhead.
    func setChrome(_ new: any FeedChrome) {
        chrome = new
        guard isViewLoaded else { return }
        installHeader()
        shownStatus = nil
        for id in Array(pages.keys) { dropPage(id) }
        stopSpring()
        axis = nil
        offset = 0
        rebuild()
    }

    @objc private func willResignActive() { coordinator.hold(.background) }
    @objc private func didBecomeActive() {
        coordinator.release(.background)
        coordinator.release(.interruption)   // iOS does not always say when an interruption ended
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        for page in pages.values { page.bounds = CGRect(origin: .zero, size: view.bounds.size); page.setNeedsLayout() }
        updatePlacement()
        layoutPages()
    }

    private func pageLength(_ a: Axis?) -> CGFloat { a == .horizontal ? view.bounds.width : view.bounds.height }

    private func dirs(_ a: Axis) -> (prev: PageDirection, next: PageDirection) { a == .vertical ? (.up, .down) : (.left, .right) }

    // MARK: store → pages

    private func storeChanged() {
        headerState.topics = store.topics
        if pendingSlide == nil { headerState.anchor = store.lane.anchor }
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
        for id in Array(pages.keys) where !ids.contains(id) { dropPage(id) }
        for item in wanted where pages[item.id] == nil { pages[item.id] = makePage(item) }
        coordinator.forgetPlaybacks(keeping: ids)
        // Pool priority: on screen, then down, right, left, up (reels-physics §6: next first, previous kept warm).
        coordinator.prepare([settled, neighbors[.down], neighbors[.right], neighbors[.up], neighbors[.left], store.afterNext].compactMap { $0 })
        bindPlayers()
        updatePlacement()
        layoutPages()
        updateStatus()
        runPendingSlide()
        handoff()
        refreshControls()
    }

    private func dropPage(_ id: String) {
        guard let page = pages.removeValue(forKey: id) else { return }
        page.media.player = nil
        page.overlay.willMove(toParent: nil)
        page.removeFromSuperview()
        page.overlay.removeFromParent()
    }

    private func updatePlacement() {
        let p = chrome.placement(in: view.bounds.size, safeArea: view.safeAreaInsets, state: headerState)
        for page in pages.values { page.placement = p }
    }

    private func updateStatus() {
        let status = store.status
        guard status != shownStatus || (status != nil && statusHost == nil) else { return }
        shownStatus = status
        if let old = statusHost { old.willMove(toParent: nil); old.view.removeFromSuperview(); old.removeFromParent(); statusHost = nil }
        guard let status else { return }
        let h = UIHostingController(rootView: chrome.status(status, retry: { [weak self] in self?.store.retry() }))
        h.view.backgroundColor = .clear
        h.view.frame = view.bounds
        h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(h)
        view.insertSubview(h.view, belowSubview: headerContainer)
        h.didMove(toParent: self)
        statusHost = h
    }

    private func makePage(_ item: FeedItem) -> PageView {
        let playback = coordinator.playback(for: item)
        let page = PageView(item: item, playback: playback, overlay: chrome.itemOverlay(item: item, playback: playback, actions: actions))
        addChild(page.overlay)
        page.bounds = CGRect(origin: .zero, size: view.bounds.size)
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
            page.center = CGPoint(x: w / 2, y: h / 2)
            page.transform = CGAffineTransform(translationX: dx * w - shift.x, y: dy * h - shift.y)
        }
        // The moving axis goes last: the same meme can be both the next one down and the first related one, and its one
        // page must be where the finger is pulling from.
        let vertical = { place(self.neighbors[.up], 0, -1); place(self.neighbors[.down], 0, 1) }
        let horizontal = { place(self.neighbors[.left], -1, 0); place(self.neighbors[.right], 1, 0) }
        if axis == .horizontal { vertical(); horizontal() } else { horizontal(); vertical() }
        place(settled, 0, 0)
    }

    private var lastVisible: [String: CGFloat] = [:]

    /// The 25% rule, evaluated on every offset change (drag frame, settle frame).
    private func handoff() {
        guard let settled else { lastVisible = [:]; coordinator.activate(nil); return }
        var shown = [settled]
        if let a = axis { let d = dirs(a); shown += [neighbors[d.prev], neighbors[d.next]].compactMap { $0 } }
        let now = Dictionary(shown.map { ($0.id, visibleFraction($0)) }, uniquingKeysWith: max)
        let id = PagerMath.playing(active: coordinator.activeID, last: lastVisible, now: now)
        lastVisible = now
        if id != coordinator.activeID, let item = shown.first(where: { $0.id == id }) { coordinator.activate(item) }
        updateDebug()
    }

    /// How much of this item's own video (not its page: a landscape clip has empty space around it) is on screen.
    func visibleFraction(_ item: FeedItem) -> CGFloat {
        guard let page = pages[item.id] else { return 0 }
        return PagerMath.visibleFraction(of: page.media.frame, shiftedBy: CGPoint(x: page.transform.tx, y: page.transform.ty), in: view.bounds.size)
    }

    /// Drive the pager to `shown` on `a` — the one path for finger, spring and tests.
    func setOffset(_ shown: CGFloat, axis a: Axis) {
        if axis != a {
            axis = a
            // The drag's direction gets a player now if the pool had none for it (four neighbours, four slots).
            let d = dirs(a)
            coordinator.prepare([settled, neighbors[d.next], neighbors[d.prev], neighbors[.down], neighbors[.right], neighbors[.up], neighbors[.left]].compactMap { $0 })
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
            // The last few points of a settle are imperceptible: finish them, so a tap then is a tap, not a catch.
            if let s = spring, abs(offset - s.target) < 12 { completeSpring() }
            wasSettlingAtTouch = spring != nil
            if headerState.isSearching {          // this touch puts the keyboard away, nothing else
                view.endEditing(true)
                wasSettlingAtTouch = true
            }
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
        guard let a = axis else { return }
        setOffset(s.value(at: t), axis: a)
        // Already past halfway to the page it was going to: that page is the settled one now, so the next swipe can go
        // one further. This is what makes quick repeated swipes chain instead of hitting a wall.
        let len = pageLength(a)
        guard abs(s.target) > 1, offset / s.target > 0.5 else { return }
        let rest = offset - s.target
        commitPage(s.target > 0 ? 1 : -1, axis: a)
        axis = a
        offset = max(-len, min(len, rest))
        rebuild()
    }

    private func completeSpring() {
        guard let s = spring, let a = axis else { return }
        stopSpring()
        setOffset(s.target, axis: a)
        finishSettle()
    }

    private func commitPage(_ delta: Int, axis a: Axis) {
        let d = dirs(a)
        if delta == 1 { store.commit(d.next) } else if delta == -1 { store.commit(d.prev) }
        headerState.anchor = store.lane.anchor
        headerState.inSideLane = store.depth > 0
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

    // MARK: lane changes from the header (feed-client.tsx handleSearch, handleRandom, branchRight, openFeed)

    /// Set while a header action waits for the network: what to slide to when it is in. A swipe or another action
    /// replaces it, so an answer that comes late never moves a feed the reader has moved on from.
    private var pendingSlide: (dir: PageDirection, from: String?)?

    private func slideWhenReady(_ dir: PageDirection) {
        pendingSlide = (dir, settled?.id)
        runPendingSlide()
    }

    private func runPendingSlide() {
        guard let p = pendingSlide, axis == nil, spring == nil, !dragging else { return }
        guard p.from == settled?.id else { pendingSlide = nil; syncHeader(); return }
        guard neighbors[p.dir] != nil else { return }
        pendingSlide = nil
        animate(to: p.dir)
    }

    private func syncHeader() {
        headerState.anchor = store.lane.anchor
        headerState.inSideLane = store.depth > 0
        updatePlacement()
    }

    /// End any motion where it is, before the lanes under it are replaced.
    private func settleNow() {
        stopSpring()
        pendingSlide = nil
        axis = nil
        offset = 0
    }

    /// "topic": branch off this item. Its related items are usually here already; if not, slide when they are.
    private func openSideLane() {
        guard settled != nil else { return }
        completeSpring()
        slideWhenReady(.right)
        store.ensureLoaded()
    }

    private func search(_ query: String) {
        guard store.lane.anchor?.kind != .search || store.lane.anchor?.key != query else { return }
        guard store.current != nil else { return openFeed(FeedAnchor(kind: .search, key: query, label: query)) }
        completeSpring()
        headerState.anchor = FeedAnchor(kind: .search, key: query, label: query)   // answer the reader at once
        let from = settled?.id
        Task {
            do {
                guard settled?.id == from else { return syncHeader() }
                let found = try await store.search(query)
                if found { slideWhenReady(.right) } else { syncHeader(); say("No memes found", "Nothing matched “\(query)”.") }
            } catch { syncHeader(); say("Couldn't search", "tyDB didn't answer. Try again in a moment.") }
        }
    }

    private func goHome() {
        completeSpring()
        Task {
            do { if try await store.prepareHome() { slideWhenReady(.left) } }
            catch { say("Couldn't load the feed", "tyDB didn't answer. Try again in a moment.") }
        }
    }

    private func openFeed(_ anchor: FeedAnchor?) {
        settleNow()
        store.openFeed(anchor)
    }

    private func say(_ title: String, _ message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        (presentedViewController ?? self).present(a, animated: true)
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
            completeSpring()
        } else {
            setOffset(s.value(at: t), axis: a)
        }
    }

    /// Advance the spring by hand (tests): `seconds` after it started.
    func stepSpring(to seconds: Double) {
        guard let s = spring, let a = axis else { return }
        if s.isSettled(at: CGFloat(seconds)) { completeSpring() }
        else { setOffset(s.value(at: CGFloat(seconds)), axis: a) }
    }

    var isSettling: Bool { spring != nil }

    private func finishSettle() {
        guard let a = axis else { return }
        let delta = Int((offset / max(pageLength(a), 1)).rounded())
        axis = nil
        offset = 0
        commitPage(delta, axis: a)
        rebuild()
    }

    private var pagerPan: UIPanGestureRecognizer?

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Scrubbing the progress bar and anything in the header are not swipes.
        !(touch.view is ProgressBar) && touch.view?.isDescendant(of: headerContainer) != true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The catcher runs alongside everything; the pan alongside the page's taps and holds (they fail on movement),
        // but never alongside a scroll view's own pan.
        !(g === pagerPan && other.view is UIScrollView)
    }

    /// A caption long enough to scroll keeps the drag until it reaches its edge; then the drag pages the feed.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pagerPan, let pan = pagerPan, axis == nil || abs(offset) < 0.5,
              let hit = view.hitTest(pan.location(in: view), with: nil) else { return true }
        let t = pan.translation(in: view)
        guard PagerMath.lockAxis(translation: t, velocity: pan.velocity(in: view)) == .vertical else { return true }
        var v: UIView? = hit
        while let cur = v, cur !== view {
            if let sv = cur as? UIScrollView, sv.isScrollEnabled {
                let top = -sv.adjustedContentInset.top, bottom = sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height
                if t.y < 0 ? sv.contentOffset.y < bottom - 1 : sv.contentOffset.y > top + 1 { return false }
            }
            v = cur.superview
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        g === pagerPan && other is UIPanGestureRecognizer && other.view is UIScrollView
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

    // MARK: flag + share

    private func flag(_ item: FeedItem) {
        Task { [source = store.source] in
            do { try await source.flag(item, name: SharerName.current) } catch {
                FlagStore.shared.unflag(item.id)     // it did not happen, so it must not look as if it had
                self.say("Couldn't flag this meme", "tyDB didn't accept it. Try again in a moment.")
            }
        }
    }

    private func share(_ item: FeedItem) {
        let vc = UIActivityViewController(activityItems: [item.pageURL], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = view
        present(vc, animated: true)
    }

    // MARK: universal links

    /// `/v/<id>` shows that meme, then what is related to it. If it can't be fetched the web feed can still open it.
    func open(_ url: URL) {
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "v"), i + 1 < parts.count else { return }
        let id = parts[i + 1]
        Task { [source = store.source] in
            if let item = try? await source.item(id: id) {
                self.settleNow()
                self.store.show(item)
            } else {
                // The site can still open it. The feed goes quiet first: never two videos at once.
                let web = SFSafariViewController(url: url)
                web.modalPresentationStyle = .fullScreen
                web.delegate = self
                self.coordinator.hold(.covered)
                self.present(web, animated: true)
            }
        }
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) { coordinator.release(.covered) }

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
            "anchor=\((store.lane.anchor?.label ?? "-").replacingOccurrences(of: " ", with: "_"))",
            "tol=\(coordinator.lastSeekTolerance == .zero ? 0 : 1)",
            "clock=\(coordinator.clockReport)",
        ].joined(separator: " ")
    }

    private func updateDebug() {
        #if DEBUG
        // Not every frame of a swipe: re-laying out text 120 times a second would be the dropped frame it reports.
        if axis != nil, CACurrentMediaTime() - lastDebug < 0.1 { return }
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
