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
    private(set) var store: FeedStore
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
    /// Where the page was when the finger took hold: off 0 when it caught a page still sliding in.
    private var dragStart: CGFloat = 0
    private var spring: CriticalSpring?
    private var springStart: CFTimeInterval = 0
    private var springLink: CADisplayLink?
    private var grabbed = false
    private var dragging = false
    private(set) var isImmersive = false
    /// Pages further behind than a neighbour that very fast swipes left on screen, by position from the settled page.
    private var trail: [(item: FeedItem, axis: Axis, at: Int)] = []
    /// What is left of a slide on the other axis after a swipe turned the corner. It runs out by itself.
    private var drift: (axis: Axis, spring: CriticalSpring, start: CFTimeInterval)?
    /// How many slides a touch has interrupted (tests).
    private(set) var catches = 0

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
        actions.openStart = { [weak self] in self?.openStart() }
        actions.leaveStart = { [weak self] in self?.completeSpring(); self?.animate(to: .down) }
        actions.toggleGrid = { [weak self] in self.map { $0.setGrid(!$0.headerState.isGrid) } }
        actions.openSideLane = { [weak self] in self?.openSideLane() }
        actions.share = { [weak self] in self?.share($0) }
        actions.like = { [weak self] item in
            guard let self else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            LikeStore.shared.toggle(item, source: self.store.source)
        }
        actions.flag = { [weak self] in self?.flag($0) }
        actions.unflag = { [weak self] in self?.unflag($0, name: $1) }
        actions.save = { SaveManager.shared.enqueue(url: $0.url, fileName: $0.fileName) }
        actions.enterReview = { [weak self] in self?.enterReview() }
        actions.exitReview = { [weak self] in self?.exitReview() }
        actions.openMenu = { [weak self] in self?.present(UIHostingController(rootView: MenuSheet(webView: nil)), animated: true) }
        actions.openWrapped = { [weak self] in self?.presentWrapped() }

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
        coordinator.onEnded = { [weak self] in self?.autoAdvance() ?? false }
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
        Feedback.nativePage = { [weak self] in self.flatMap { p in p.store.item.map { ($0.pageURL.absoluteString, p.debugState) } } }
        store.start()
        watchAutoplay()
        watchSmartCaptions()
        SubtitleStore.shared.onUpdate = { [weak self] id in
            guard let self, let active = self.coordinator.activeItem, active.id == id else { return }
            self.updateSubtitle(for: active)
        }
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
        updateGrid()
        if !promised, pendingSlide == nil, spring == nil { syncHeader() }
        // Mid-motion the pages stay as they are, except that one that was missing is put in: a burst of swipes that
        // reached the end of what was loaded goes on as soon as there is more.
        if axis != nil || spring != nil {
            guard settled != nil, store.current?.id == settled?.id,
                  PageDirection.allCases.contains(where: { neighbors[$0] == nil && store.neighbor($0) != nil }) else { return }
        }
        rebuild()
    }

    /// Re-derive the settled page and its neighbours, create/drop page views, bind players, hand off.
    private func rebuild() {
        settled = store.current
        neighbors = [:]
        for d in PageDirection.allCases { neighbors[d] = store.neighbor(d) }
        var wanted = ([settled] + PageDirection.allCases.map { neighbors[$0] }).compactMap { $0 }
        let near = Set(wanted.map(\.id))
        trail.removeAll { near.contains($0.item.id) }
        wanted += trail.map(\.item)
        let ids = Set(wanted.map(\.id) + [FeedItem.start.id])      // the start screen, once made, stays ready
        for id in Array(pages.keys) where !ids.contains(id) { dropPage(id) }
        for item in wanted where pages[item.id] == nil { pages[item.id] = makePage(item) }
        for (id, page) in pages where id != settled?.id { page.resetZoom() }
        coordinator.forgetPlaybacks(keeping: ids)
        // Pool priority: on screen, then down, right, left, up (reels-physics §6: next first, previous kept warm).
        coordinator.prepare([settled, neighbors[.down], neighbors[.right], neighbors[.up]].compactMap { $0 }
            + trail.map(\.item) + [neighbors[.left], store.afterNext].compactMap { $0 })
        MediaView.warm(store.ahead)
        MediaView.warm(store.beside)
        prefetchSubtitles()
        bindPlayers()
        updatePlacement()
        layoutPages()
        updateStatus()
        runPendingSlide()
        handoff()
        refreshControls()
        armDwell()
    }

    private func dropPage(_ id: String) {
        guard let page = pages.removeValue(forKey: id) else { return }
        page.media.player = nil
        page.overlay.willMove(toParent: nil)
        page.removeFromSuperview()
        page.overlay.removeFromParent()
    }

    /// Every page is laid out for its own lane before it is seen, and stays so until it is gone: sideways, pages only
    /// ever move sideways.
    private func updatePlacement() {
        func box(_ anchor: FeedAnchor?) -> MediaPlacement {
            let s = FeedHeaderState()
            s.anchor = anchor
            s.isReview = headerState.isReview
            return chrome.placement(in: view.bounds.size, safeArea: view.safeAreaInsets, state: s)
        }
        let here = box(store.lane.anchor)
        for t in trail { pages[t.item.id]?.setPlacement(here) }
        for d in PageDirection.allCases { neighbors[d].flatMap { pages[$0.id] }?.setPlacement(box(store.place(toward: d).anchor)) }
        settled.flatMap { pages[$0.id] }?.setPlacement(here)
    }

    /// Each lane's title rides above its own page.
    private func updateTitles(shift: CGFloat) {
        let w = view.bounds.width
        var titles = [(store.lane.anchor, -shift)]
        if shift > 0, neighbors[.right] != nil { titles.append((store.place(toward: .right).anchor, w - shift)) }
        if shift < 0, neighbors[.left] != nil { titles.append((store.place(toward: .left).anchor, -w - shift)) }
        let shown = titles.compactMap { a, x in a.flatMap { abs(x) < w ? FeedHeaderState.LaneTitle(text: $0.label, x: x) : nil } }
        if headerState.titles != shown { headerState.titles = shown }
    }

    /// The header already shows where a tap or swipe is going; the store gets there later.
    private var promised = false

    private func promise(_ dir: PageDirection?) {
        let to = store.place(toward: dir)
        promised = true
        setHeader(to.anchor, side: to.side)
    }

    private func setHeader(_ anchor: FeedAnchor?, side: Bool) {
        if headerState.inSideLane != side { headerState.inSideLane = side }
        if headerState.anchor != anchor { headerState.anchor = anchor }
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
        let page = PageView(item: item, playback: playback, overlay: item.isStart
            ? chrome.start(state: headerState, playback: playback, actions: actions)
            : chrome.itemOverlay(item: item, playback: playback, actions: actions))
        addChild(page.overlay)
        page.bounds = CGRect(origin: .zero, size: view.bounds.size)
        view.insertSubview(page, belowSubview: headerContainer)
        page.overlay.didMove(toParent: self)
        page.onTogglePause = { [weak self] in
            guard let self else { return }
            self.coordinator.togglePause()
            self.pauseLag = self.liftedAt.map { CACurrentMediaTime() - $0 } ?? 0
            self.updateDebug()
        }
        page.onSkip = { [weak self] in self?.coordinator.skip(by: $0) }
        page.onToggleImmersive = { [weak self] in self?.setImmersive(!(self?.isImmersive ?? false)) }
        page.tapsEnabled = { [weak self] in self.map { $0.spring == nil && !$0.wasSettlingAtTouch } ?? false }
        page.isSettled = { [weak self] in self.map { $0.settled?.id == item.id && $0.spring == nil } ?? false }
        page.onPinchBegan = { [weak self] in self?.dropSwipe() }
        page.onZoomChanged = { [weak self] in self?.updateDebug() }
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
        let side = drift.map { $0.spring.value(at: CGFloat(CACurrentMediaTime() - $0.start)) } ?? 0
        let shift = CGPoint(x: (axis == .horizontal ? offset : 0) + (drift?.axis == .horizontal ? side : 0),
                            y: (axis == .vertical ? offset : 0) + (drift?.axis == .vertical ? side : 0))
        func place(_ item: FeedItem?, _ dx: CGFloat, _ dy: CGFloat) {
            guard let item, let page = pages[item.id] else { return }
            page.center = CGPoint(x: w / 2, y: h / 2)
            page.transform = CGAffineTransform(translationX: dx * w - shift.x, y: dy * h - shift.y)
        }
        // The moving axis goes last: the same meme can be both the next one down and the first related one, and its one
        // page must be where the finger is pulling from.
        for t in trail { t.axis == .vertical ? place(t.item, 0, CGFloat(t.at)) : place(t.item, CGFloat(t.at), 0) }
        let vertical = { place(self.neighbors[.up], 0, -1); place(self.neighbors[.down], 0, 1) }
        let horizontal = { place(self.neighbors[.left], -1, 0); place(self.neighbors[.right], 1, 0) }
        if axis == .horizontal { vertical(); horizontal() } else { horizontal(); vertical() }
        place(settled, 0, 0)
        updateTitles(shift: shift.x)
        // The start screen has its own search bar: the header makes way as it comes in.
        if !isImmersive {
            headerContainer.alpha = 1 - min(1, 2 * (pages[FeedItem.start.id].map(shownPart) ?? 0))
            headerContainer.isUserInteractionEnabled = headerContainer.alpha > 0.5      // pressable as soon as it can be seen
        }
    }

    /// How much of a page's height is on screen.
    private func shownPart(_ page: PageView) -> CGFloat {
        max(0, 1 - abs(page.transform.ty) / max(view.bounds.height, 1)) * (abs(page.transform.tx) < view.bounds.width ? 1 : 0)
    }

    private var lastVisible: [String: CGFloat] = [:]

    /// The 25% rule, evaluated on every offset change (drag frame, settle frame).
    private func handoff() {
        guard let settled else { lastVisible = [:]; coordinator.activate(nil); return }
        var shown = [settled] + trail.map(\.item)
        for a in [axis, drift?.axis].compactMap({ $0 }) { let d = dirs(a); shown += [neighbors[d.prev], neighbors[d.next]].compactMap { $0 } }
        let now = Dictionary(shown.map { ($0.id, visibleFraction($0)) }, uniquingKeysWith: max)
        let id = PagerMath.playing(active: coordinator.activeID, last: lastVisible, now: now)
        lastVisible = now
        if id != coordinator.activeID, let item = shown.first(where: { $0.id == id }) { coordinator.activate(item) }
        updateDebug()
    }

    /// How much of this item's own video (not its page: a landscape clip has empty space around it) is on screen.
    func visibleFraction(_ item: FeedItem) -> CGFloat {
        guard let page = pages[item.id] else { return 0 }
        return PagerMath.visibleFraction(of: page.mediaFrame, shiftedBy: CGPoint(x: page.transform.tx, y: page.transform.ty), in: view.bounds.size)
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
    private var liftedAt: CFTimeInterval?
    /// From the finger leaving the glass to the player being told to pause or play (tests).
    private(set) var pauseLag: Double = 0

    @objc private func handleCatch(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began: touchDown()
        case .ended, .cancelled, .failed: touchUp()
        default: break
        }
    }

    func touchDown() {
        liftedAt = nil
        dwell?.cancel()
        // The last few points of a settle are imperceptible: finish them, so a tap then is a tap, not a catch.
        if let s = spring, abs(offset - s.target) < 12 { completeSpring() }
        wasSettlingAtTouch = spring != nil
        if headerState.isSearching {          // this touch puts the keyboard away, nothing else
            view.endEditing(true)
            wasSettlingAtTouch = true
        }
        if spring != nil { freeze() }
    }

    func touchUp() {
        liftedAt = CACurrentMediaTime()
        // Touched and let go without dragging: finish the interrupted settle from where it was held.
        if grabbed, !dragging, let a = axis { startSpring(to: 0, velocity: 0, response: response(a)) }
        grabbed = false
        armDwell()
        DispatchQueue.main.async { self.wasSettlingAtTouch = false }
    }

    /// Catch a sliding page. The page it was sliding to counts as reached at once, however far it still has to go, so
    /// the swipe that follows goes one further instead of asking for the same page again.
    private func freeze() {
        guard let s = spring else { return }
        stopSpring()
        grabbed = true
        catches += 1
        guard let a = axis else { return }      // held where it was last drawn, not where the clock says it should be
        guard abs(s.target) > 1 else { return }
        let len = pageLength(a), delta = s.target > 0 ? 1 : -1, d = dirs(a)
        let rest = max(-2 * len, min(2 * len, offset - s.target))
        // The page behind the one being left may still show when the swipes come very fast.
        var behind = trail.filter { $0.axis == a }.map { ($0.item, a, $0.at - delta) }
        if let old = neighbors[delta > 0 ? d.prev : d.next] { behind.append((old, a, -2 * delta)) }
        trail = behind.filter { abs(CGFloat($0.2) * len - rest) < len }
        commitPage(delta, axis: a)
        axis = a
        offset = rest
        rebuild()
    }

    private func response(_ a: Axis) -> Double { a == .vertical ? PagerPhysics.verticalResponse : PagerPhysics.horizontalResponse }

    private func completeSpring() {
        // Held by a tap that turned out to be a button's: the button has it now, and lifting the finger must not undo it.
        if spring == nil, grabbed, !dragging, let a = axis {
            grabbed = false
            setOffset(0, axis: a)
            return finishSettle()
        }
        guard let s = spring, let a = axis else { return }
        stopSpring()
        setOffset(s.target, axis: a)
        finishSettle()
    }

    private func commitPage(_ delta: Int, axis a: Axis) {
        let d = dirs(a)
        if delta == 1 { store.commit(d.next) } else if delta == -1 { store.commit(d.prev) }
        promised = false
        headerState.anchor = store.lane.anchor      // laid out by the rebuild that follows
        headerState.inSideLane = store.depth > 0
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: view), v = g.velocity(in: view)
        switch g.state {
        case .began:
            beginDrag(translation: t, velocity: v)
            g.setTranslation(.zero, in: view)   // absorb the recognizer's slop so the page does not jump
        case .changed:
            guard let a = axis else { return }
            drag(toRaw: dragStartRaw - (a == .vertical ? t.y : t.x))
        case .ended, .cancelled:
            guard dragging else { return }      // two fingers took over
            guard let a = axis else { dragging = false; grabbed = false; return }
            endDrag(velocity: -(a == .vertical ? v.y : v.x))
        default: break
        }
    }

    func beginDrag(translation t: CGPoint, velocity v: CGPoint) {
        if spring != nil { freeze() }
        if store.atStart { view.endEditing(true) }
        dragging = true
        if let a = axis, abs(offset) >= 0.5 {
            // A page still moving keeps its axis, unless this swipe is clearly along the other one.
            let along = a == .vertical ? abs(t.y) : abs(t.x), across = a == .vertical ? abs(t.x) : abs(t.y)
            if across > along * PagerPhysics.turnBias {
                drift = (a, CriticalSpring(from: offset, target: 0, velocity: 0, response: response(a)), CACurrentMediaTime())
                lock(a.other)
                startLink()
            }
        } else {
            lock(PagerMath.lockAxis(translation: t, velocity: v))
        }
        guard let a = axis else { return }
        let d = dirs(a)
        dragStart = offset
        dragStartRaw = abs(offset) > pageLength(a) ? offset
            : PagerMath.unconstrain(offset, hasPrev: neighbors[d.prev] != nil, hasNext: neighbors[d.next] != nil, pageLength: pageLength(a))
    }

    /// The finger that began a swipe was the first of two: the page goes back to its place, whatever its speed.
    private func dropSwipe() {
        if dragging {
            dragging = false
            pagerPan?.isEnabled = false
            pagerPan?.isEnabled = true
        }
        grabbed = false
        if let a = axis, spring == nil { startSpring(to: 0, velocity: 0, response: response(a)) }
    }

    /// Start a drag on `a`, from where that axis is: 0, or what is left of its drift.
    private func lock(_ a: Axis) {
        var from: CGFloat = 0
        if let d = drift, d.axis == a { from = d.spring.value(at: CGFloat(CACurrentMediaTime() - d.start)); drift = nil }
        axis = nil
        offset = 0
        setOffset(from, axis: a)
    }

    /// A finger position (unbounded) → shown offset, rubber-banded past the pages that exist.
    func drag(toRaw raw: CGFloat) {
        guard let a = axis else { return }
        let d = dirs(a), len = pageLength(a)
        // Caught more than a page behind: free on the way in, no further out than it was.
        if dragStart < -len, raw < -len { return setOffset(max(raw, dragStart), axis: a) }
        if dragStart > len, raw > len { return setOffset(min(raw, dragStart), axis: a) }
        setOffset(PagerMath.constrain(raw, hasPrev: neighbors[d.prev] != nil, hasNext: neighbors[d.next] != nil, pageLength: len), axis: a)
    }

    /// `points` further along than the finger is now (tests).
    func nudge(_ points: CGFloat) { dragStartRaw += points; drag(toRaw: dragStartRaw) }

    func endDrag(velocity: CGFloat) {
        dragging = false
        grabbed = false
        release(velocity: velocity, start: dragStart)
        dragStart = 0
    }

    /// Finger up with `velocity` (pt/s, positive toward next): pick the page and settle onto it.
    func release(velocity: CGFloat, start: CGFloat = 0) {
        guard let a = axis else { return }
        let d = dirs(a), len = pageLength(a)
        var delta = PagerMath.pageDelta(offset: offset, velocity: velocity, pageLength: len, start: start)
        if delta == 1, neighbors[d.next] == nil { delta = 0 }
        if delta == -1, neighbors[d.prev] == nil { delta = 0 }
        startSpring(to: CGFloat(delta) * len, velocity: velocity, response: response(a))
    }

    /// Chrome's openSideLane, and anything else that pages without a finger.
    func animate(to dir: PageDirection) {
        guard spring == nil, !dragging, neighbors[dir] != nil else { return }
        let a: Axis = dir == .up || dir == .down ? .vertical : .horizontal
        setOffset(0, axis: a)
        let sign: CGFloat = dir == .down || dir == .right ? 1 : -1
        startSpring(to: sign * pageLength(a), velocity: 0, response: response(a))
    }

    // MARK: lane changes from the header (feed-client.tsx handleSearch, handleRandom, branchRight, openFeed)

    /// Set while a header action waits for the network: what to slide to when it is in. A swipe or another action
    /// replaces it, so an answer that comes late never moves a feed the reader has moved on from.
    private var pendingSlide: (dir: PageDirection, from: String?)?
    /// True while sliding into newly submitted search results so they default to grid view on settle.
    private var openGridOnSearchCommit = false

    private func slideWhenReady(_ dir: PageDirection) {
        pendingSlide = (dir, settled?.id)
        runPendingSlide()
    }

    private func runPendingSlide() {
        guard let p = pendingSlide, axis == nil, spring == nil, !dragging else { return }
        guard p.from == settled?.id else { pendingSlide = nil; syncHeader(); return }
        guard neighbors[p.dir] != nil else {
            if p.dir == .right, let id = settled?.id, store.barren.contains(id) { pendingSlide = nil; syncHeader() }   // nothing related
            return
        }
        pendingSlide = nil
        animate(to: p.dir)
    }

    private func syncHeader() {
        promised = false
        setHeader(store.lane.anchor, side: store.depth > 0)
    }

    /// End any motion where it is, before the lanes under it are replaced.
    private func settleNow() {
        stopSpring()
        pendingSlide = nil
        trail = []
        drift = nil
        axis = nil
        offset = 0
    }

    /// "topic": branch off this item. Its related items are usually here already; if not, slide when they are.
    private func openSideLane() {
        guard store.item != nil, !store.atStart else { return }
        if headerState.isGrid, store.lane.anchor?.kind == .search { setGrid(false) }
        completeSpring()
        promise(.right)
        slideWhenReady(.right)
        store.ensureLoaded()
    }

    private func search(_ query: String) {
        if store.lane.anchor?.kind == .search, store.lane.anchor?.key == query {
            if !headerState.isGrid { setGrid(true) }
            return
        }
        guard store.current != nil, !store.atStart else { return openFeed(FeedAnchor(kind: .search, key: query, label: query)) }
        completeSpring()
        promised = true     // answer the reader at once
        setHeader(FeedAnchor(kind: .search, key: query, label: query), side: true)
        let from = settled?.id, store = store
        Task {
            do {
                guard settled?.id == from else { return syncHeader() }
                let found = try await store.search(query)
                guard store === self.store else { return }
                if found {
                    openGridOnSearchCommit = true
                    slideWhenReady(.right)
                } else {
                    openGridOnSearchCommit = false
                    syncHeader(); say("No memes found", "Nothing matched “\(query)”.")
                }
            } catch {
                openGridOnSearchCommit = false
                syncHeader(); say("Couldn't search", "tyDB didn't answer. Try again in a moment.")
            }
        }
    }

    private func goHome() {
        if headerState.isGrid, store.lane.anchor?.kind == .search { setGrid(false) }
        completeSpring()
        promised = true
        setHeader(nil, side: false)
        let store = store
        Task {
            do {
                let ready = try await store.prepareHome()
                guard store === self.store else { return }
                if ready { slideWhenReady(.left) } else { syncHeader() }
            } catch { syncHeader(); say("Couldn't load the feed", "tyDB didn't answer. Try again in a moment.") }
        }
    }

    private var opening = 0

    /// From the start screen: fetch the new feed, then scroll down into it. Leaving the start screen first, or picking
    /// something else, calls it off.
    private func openFeed(_ anchor: FeedAnchor?) {
        if anchor?.kind != .search, headerState.isGrid, store.lane.anchor?.kind == .search { setGrid(false) }
        completeSpring()
        opening += 1
        let mine = opening, fromStart = store.atStart, store = store
        Task {
            var called = false
            do {
                let found = try await store.openFeed(anchor) {
                    called = opening != mine || store.atStart != fromStart || axis != nil
                    return !called
                }
                if found {
                    if fromStart {
                        openGridOnSearchCommit = (anchor?.kind == .search)
                        slideWhenReady(.down)
                    } else if anchor?.kind == .search {
                        setGrid(true)
                    }
                }
                else if !called { say("No memes found", "Nothing matched “\(anchor?.label ?? "random")”.") }
            } catch { if opening == mine { say("Couldn't load the feed", "tyDB didn't answer. Try again in a moment.") } }
        }
    }

    /// The start screen is the page above, however far down the feed this is.
    private func openStart() {
        if headerState.isGrid { setGrid(false) }
        completeSpring()
        guard !store.atStart, store.item != nil else { return }
        store.startAbove = true
        rebuild()
        animate(to: .up)
    }

    private func say(_ title: String, _ message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        (presentedViewController ?? self).present(a, animated: true)
    }

    private func startSpring(to target: CGFloat, velocity: CGFloat, response: Double) {
        stopSpring()
        spring = CriticalSpring(from: offset, target: target, velocity: velocity, response: response)
        if let a = axis { promise(target > 1 ? dirs(a).next : target < -1 ? dirs(a).prev : nil) }
        springStart = CACurrentMediaTime()
        startLink()
    }

    private func startLink() {
        guard springLink == nil else { return }
        let link = CADisplayLink(target: SpringLinkProxy(self), selector: #selector(SpringLinkProxy.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // ProMotion (§6.1)
        link.add(to: .main, forMode: .common)
        springLink = link
    }

    private func stopSpring() {
        spring = nil
        guard drift == nil else { return }
        springLink?.invalidate()
        springLink = nil
    }

    fileprivate func springTick() {
        if let d = drift, d.spring.isSettled(at: CGFloat(CACurrentMediaTime() - d.start)) { drift = nil }
        guard let s = spring, let a = axis else {
            if drift == nil { stopSpring() }
            layoutPages()
            handoff()
            return
        }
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
        trail = []
        commitPage(delta, axis: a)
        store.startAbove = false
        if store.atStart { setImmersive(false) }
        rebuild()
        if openGridOnSearchCommit {
            openGridOnSearchCommit = false
            if store.lane.anchor?.kind == .search { setGrid(true) }
        }
    }

    private var pagerPan: UIPanGestureRecognizer?

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Scrubbing the progress bar and anything in the header are not swipes.
        // Nor is anything in the grid, which scrolls by itself.
        !(touch.view is ProgressBar) && touch.view?.isDescendant(of: headerContainer) != true && !headerState.isGrid
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The catcher runs alongside everything; the pan alongside the page's taps and holds (they fail on movement),
        // but never alongside a scroll view's own pan.
        !(g === pagerPan && other.view is UIScrollView)
    }

    /// A caption long enough to scroll keeps the drag until it reaches its edge; then the drag pages the feed.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === pagerPan, settled.flatMap({ pages[$0.id] })?.isZoomed == true { return false }     // it moves the media
        guard g === pagerPan, let pan = pagerPan, axis == nil || abs(offset) < 0.5,
              let hit = view.hitTest(pan.location(in: view), with: nil) else { return true }
        let t = pan.translation(in: view)
        // The start screen's only way out is down; sideways is for its row of topics.
        guard PagerMath.lockAxis(translation: t, velocity: pan.velocity(in: view)) == .vertical else { return !store.atStart }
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

    // MARK: autoplay (feed-client.tsx `advance`, IMAGE_DWELL_MS)

    static let imageDwell: Double = 5
    private var dwell: Task<Void, Never>?

    /// On to the next item, unless the reader is touching the feed or looking at something over it.
    /// In review mode only a decision moves on (feed-client `handleReviewVote`): `voted`.
    @discardableResult private func autoAdvance(voted: Bool = false) -> Bool {
        guard NativeSettings.shared.autoplay, voted || !headerState.isReview, axis == nil, !grabbed, !dragging, !store.atStart, !coordinator.isHeld,
              voted || settled.flatMap({ pages[$0.id] })?.isZoomed != true,
              presentedViewController == nil, neighbors[.down] != nil else { return false }
        animate(to: .down)
        return true
    }

    /// An image has no end: it gets five seconds from when it settles or was last touched.
    private func armDwell() {
        dwell?.cancel()
        guard NativeSettings.shared.autoplay, let item = settled, !item.isVideo, !item.isStart, axis == nil else { return }
        dwell = Task { [weak self] in
            repeat {    // again if something was in the way
                try? await Task.sleep(for: .seconds(Self.imageDwell))
                guard !Task.isCancelled, let self, self.settled?.id == item.id, NativeSettings.shared.autoplay else { return }
                if self.autoAdvance() { return }
            } while true
        }
    }

    private func watchAutoplay() {
        withObservationTracking { _ = NativeSettings.shared.autoplay } onChange: { [weak self] in
            Task { @MainActor in self?.armDwell(); self?.watchAutoplay() }
        }
    }

    private func watchSmartCaptions() {
        withObservationTracking { _ = NativeSettings.shared.smartCaptions } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.smartCaptionsChanged()
                self.watchSmartCaptions()
            }
        }
    }

    private func smartCaptionsChanged() {
        if NativeSettings.shared.smartCaptions {
            prefetchSubtitles()
            if let active = coordinator.activeItem { updateSubtitle(for: active) }
        } else {
            for page in pages.values { page.subtitles.setText(nil) }
        }
    }

    private func prefetchSubtitles() {
        guard NativeSettings.shared.smartCaptions else { return }
        let items = [settled, neighbors[.down], neighbors[.right], neighbors[.up]].compactMap { $0 }
        SubtitleStore.shared.prefetch(items)
    }

    private func updateSubtitle(for item: FeedItem, at seconds: Double? = nil) {
        guard let page = pages[item.id] else { return }
        guard SubtitleLookup.shouldDisplay(enabled: NativeSettings.shared.smartCaptions, item: item),
              let cues = SubtitleStore.shared.cues(for: item.id) else {
            page.subtitles.setText(nil)
            return
        }
        let t = seconds ?? coordinator.time(of: item).current
        page.subtitles.setText(SubtitleLookup.cue(at: t, in: cues)?.text)
    }

    // MARK: review mode (the site's /review: feed-client.tsx with library "review")

    /// The feed as it was, waiting for review mode to end.
    private var mainStore: FeedStore?
    private var enteringReview = false

    private func enterReview() {
        guard mainStore == nil, !enteringReview else { return }
        enteringReview = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let queue = FeedStore(source: ReviewSource(base: store.source))
        Task {
            defer { enteringReview = false }
            ReviewStore.shared.begin()
            do {
                guard try await queue.openFeed(nil, wanted: { true }) else {
                    return say("Nothing left to review", "All flagged memes in the queue have been reviewed.")
                }
                mainStore = store
                show(queue, review: true)
            } catch is ReviewSource.Unavailable {
                say("Review mode isn't available yet", "tyDB's server has to be updated first.")
            } catch { say("Couldn't open review mode", "tyDB didn't answer. Try again in a moment.") }
        }
    }

    private func exitReview() {
        guard let main = mainStore else { return }
        mainStore = nil
        show(main, review: false)
    }

    private func vote(_ item: FeedItem, _ decision: ReviewStore.Decision?) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        ReviewStore.shared.decide(item.id, decision, source: store.source) { [weak self] in
            self?.say("Couldn't save that", "tyDB didn't accept it. Try again in a moment.")
        }
        if decision != nil, settled?.id == item.id { autoAdvance(voted: true) }
    }

    /// Put another feed on screen, where that one was left.
    private func show(_ new: FeedStore, review: Bool) {
        view.endEditing(true)
        setGrid(false)
        let before = view.snapshotView(afterScreenUpdates: false)
        opening += 1        // whatever the old feed was still fetching is not for this one
        dragging = false
        grabbed = false
        settleNow()
        store.onChange = {}
        store = new
        store.onChange = { [weak self] in self?.storeChanged() }
        headerState.isReview = review
        headerState.topics = store.topics
        syncHeader()
        actions.vote = review ? { [weak self] in self?.vote($0, $1) } : nil
        setChrome(chrome)
        if let before {
            view.addSubview(before)
            UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { before.alpha = 0 } completion: { _ in before.removeFromSuperview() }
        }
    }

    // MARK: grid

    private var grid: UIHostingController<AnyView>?

    func setGrid(_ on: Bool) {
        guard on != headerState.isGrid else { return }
        completeSpring()
        headerState.isGrid = on
        if on {
            coordinator.hold(.grid)
            let h = UIHostingController(rootView: gridContent())
            h.view.backgroundColor = .black
            h.safeAreaRegions = .container
            h.view.frame = view.bounds
            h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            h.view.alpha = 0
            addChild(h)
            view.insertSubview(h.view, belowSubview: headerContainer)
            h.didMove(toParent: self)
            grid = h
            h.view.layoutIfNeeded()     // the tiles are laid out before the fade, not during it
            UIView.animate(withDuration: 0.15, delay: 0, options: .allowUserInteraction) { h.view.alpha = 1 }
        } else if let h = grid {
            grid = nil
            h.view.isUserInteractionEnabled = false
            coordinator.release(.grid)
            UIView.animate(withDuration: 0.15, delay: 0, options: .allowUserInteraction) { h.view.alpha = 0 } completion: { _ in
                h.willMove(toParent: nil); h.view.removeFromSuperview(); h.removeFromParent()
            }
        }
        updateDebug()
    }

    private func updateGrid() { grid?.rootView = gridContent() }

    private func gridContent() -> AnyView {
        let top = view.safeAreaInsets.top + FaithfulLayout.mediaTop + (store.lane.anchor == nil ? 0 : FaithfulLayout.anchorLine)
            + (headerState.isReview ? FaithfulLayout.reviewLine : 0)
        return AnyView(FeedGrid(items: store.lane.items, currentID: store.item?.id, topInset: top, onPick: { [weak self] item in
            guard let self else { return }
            self.settleNow()
            self.store.jump(to: item.id)
            self.setGrid(false)
        }, onNearEnd: { [weak self] in self?.store.loadMore() })
            .id(store.lane.generation)      // another lane starts at its own place
            .overlay(alignment: .top) {     // the header stays readable over what scrolls under it
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.8), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: top).allowsHitTesting(false)
            }
            .ignoresSafeArea())
    }

    // MARK: controls

    func setImmersive(_ on: Bool) {
        guard on != isImmersive else { return }
        isImmersive = on
        headerState.isImmersive = on
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.headerContainer.alpha = on || self.store.atStart ? 0 : 1
        }
        headerContainer.isUserInteractionEnabled = !on && !store.atStart
        for page in pages.values { page.setImmersive(on, animated: page.item.id == settled?.id) }
        updateDebug()
    }

    private func scrub(_ item: FeedItem, fraction: Double, phase: ProgressBar.Phase) {
        guard item.id == coordinator.activeID else { return }
        pages[item.id]?.controls.reveal()
        let d = coordinator.time(of: item).duration
        guard d > 0 else { return }
        coordinator.setScrubbing(phase != .ended)
        coordinator.seek(to: fraction * d, tolerance: phase == .ended ? .zero : CMTime(seconds: 0.1, preferredTimescale: 600))
        pages[item.id]?.controls.update(current: fraction * d, duration: d)
        updateSubtitle(for: item, at: fraction * d)
    }

    private func tick(_ item: FeedItem) {
        let page = pages[item.id]
        let controlsShown = page?.controls.isShown == true
        let cues = SubtitleLookup.shouldDisplay(enabled: NativeSettings.shared.smartCaptions, item: item)
            ? SubtitleStore.shared.cues(for: item.id)
            : nil
        // Asking a player for its time can hold up the main thread for whole frames: only while controls or captions need it.
        if controlsShown || cues != nil {
            let t = coordinator.time(of: item)
            if controlsShown { page?.controls.update(current: t.current, duration: t.duration) }
            if let cues {
                page?.subtitles.setText(SubtitleLookup.cue(at: t.current, in: cues)?.text)
            } else {
                page?.subtitles.setText(nil)
            }
        } else {
            page?.subtitles.setText(nil)
        }
        #if DEBUG
        if CACurrentMediaTime() - lastDebug > 0.1 { updateDebug() }
        #endif
    }

    private func refreshControls() {
        let muted = NativeSettings.shared.isMuted
        for page in pages.values {
            page.controls.setMuted(muted)
            let active = page.item.id == coordinator.activeID
            page.controls.setPaused(active && coordinator.isPaused)
            if !active {
                page.controls.hide()     // so it opens clean when it comes back
                page.subtitles.setText(nil)
            }
        }
        if let active = coordinator.activeItem {
            prefetchSubtitles()
            updateSubtitle(for: active)
        }
        updateDebug()
    }

    // MARK: flag + share

    private func flag(_ item: FeedItem) {
        let source = store.source
        let name = FlagStore.shared.savedName(for: item.id) ?? SharerName.current
        FlagStore.shared.enqueue(itemId: item.id) { [weak self] in
            do { try await source.flag(item, name: name) } catch {
                if FlagStore.shared.isFlagged(item.id) {
                    FlagStore.shared.unflag(item.id)     // it did not happen, so it must not look as if it had
                }
                self?.say("Couldn't flag this meme", "tyDB didn't accept it. Try again in a moment.")
            }
        }
    }

    private func unflag(_ item: FeedItem, name: String?) {
        let source = store.source
        FlagStore.shared.enqueue(itemId: item.id) { [weak self] in
            do { try await source.unflag(item, name: name) } catch {
                if !FlagStore.shared.isFlagged(item.id) {
                    FlagStore.shared.restoreFlagged(item.id, name: name)
                }
                self?.say("Couldn't remove flag", "tyDB didn't accept it. Try again in a moment.")
            }
        }
    }

    private func share(_ item: FeedItem) {
        let vc = UIActivityViewController(activityItems: [item.pageURL], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = view
        present(vc, animated: true)
    }

    private func presentWrapped() {
        guard presentedViewController == nil else { return }
        coordinator.hold(.covered)
        let initial: WrappedData? = NativeSettings.shared.useFixtures ? .fixture : nil
        let screen = WrappedScreen(
            onClose: { [weak self] in
                self?.dismiss(animated: true) {
                    self?.coordinator.release(.covered)
                }
            },
            onOpenMeme: { [weak self] id in
                self?.dismiss(animated: true) {
                    self?.coordinator.release(.covered)
                    self?.open(TyDBSite.url("/v/\(id)"))
                }
            },
            initialData: initial
        )
        let vc = UIHostingController(rootView: screen)
        vc.modalPresentationStyle = UIModalPresentationStyle.fullScreen
        vc.view.backgroundColor = UIColor.black
        present(vc, animated: true)
    }

    // MARK: universal links

    /// `/v/<id>` shows that meme, then what is related to it. When opened from a widget or synced Live Activity
    /// (`?from=widget`), opens the shared Widget history lane starting at `<id>` so swiping up steps backward
    /// through previously shown widgets. If it can't be fetched the web feed can still open it.
    func open(_ url: URL) {
        let parts = url.pathComponents
        if parts.contains("wrapped") || url.host == "wrapped" {
            presentWrapped()
            return
        }
        guard let i = parts.firstIndex(of: "v"), i + 1 < parts.count else { return }
        let id = parts[i + 1]
        if TyDBSite.isWidgetDeepLink(url) {
            openWidgetHistory(id: id, fallbackURL: url)
            return
        }
        Task { [source = store.source] in
            if let item = try? await source.item(id: id) {
                self.exitReview()
                if self.headerState.isGrid { self.setGrid(false) }
                self.settleNow()
                self.store.show(item)
            } else {
                // The site can still open it. The feed goes quiet first: never two videos at once.
                self.presentWebFallback(url)
            }
        }
    }

    private func openWidgetHistory(id: String, fallbackURL: URL) {
        Task { [source = store.source] in
            let items = await FeedStore.resolveWidgetHistory(tappedID: id, source: source)
            if !items.isEmpty {
                self.exitReview()
                if self.headerState.isGrid { self.setGrid(false) }
                self.settleNow()
                self.store.showWidgetHistory(items)
            } else {
                self.presentWebFallback(fallbackURL)
            }
        }
    }

    private func presentWebFallback(_ url: URL) {
        let web = SFSafariViewController(url: url)
        web.modalPresentationStyle = .fullScreen
        web.delegate = self
        coordinator.hold(.covered)
        present(web, animated: true)
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) { coordinator.release(.covered) }

    /// The page showing `id`, if there is one (tests).
    func page(_ id: String) -> PageView? { pages[id] }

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
            "controls=\(active.flatMap { pages[$0.id] }?.controls.isShown == true ? 1 : 0)",
            "lag=\(Int(pauseLag * 1000))",
            "catches=\(catches)",
            "grid=\(headerState.isGrid ? 1 : 0)",
            "library=\(headerState.isReview ? "review" : "main")",
            String(format: "zoom=%.2f", settled.flatMap { pages[$0.id] }?.zoom.scale ?? 1),
        ].joined(separator: " ")
    }

    #if DEBUG
    /// The label asks the player for its time: off while frames are being timed.
    var reportsDebug = true
    #endif

    private func updateDebug() {
        #if DEBUG
        guard reportsDebug else { return }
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
