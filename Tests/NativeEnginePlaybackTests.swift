import AVFoundation
import XCTest
@testable import tyDB

/// The playback rules, checked on the real pager with real AVPlayers and the bundled fixture videos.
@MainActor
final class NativeEnginePlaybackTests: XCTestCase {
    private var window: UIWindow!
    private var pager: PagerViewController!
    private var c: PlaybackCoordinator { pager.coordinator }

    override func setUp() async throws {
        NativeSettings.shared.isMuted = false
        pager = PagerViewController(source: FixtureFeedSource(), chrome: ChromeFactory.make())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.rootViewController = pager
        window.makeKeyAndVisible()
        try await until("feed loaded and playing") { self.c.playingCount == 1 && self.pager.store.neighbor(.right) != nil }
        try await neighborsReady()
    }

    override func tearDown() async throws {
        c.activate(nil)
        window.isHidden = true
        window = nil
        pager = nil
    }

    private func until(_ what: String, _ timeout: Double = 8, _ ok: () -> Bool) async throws {
        let end = CACurrentMediaTime() + timeout
        while !ok() {
            if CACurrentMediaTime() > end { XCTFail("timed out: \(what) [\(pager.debugState)]"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func neighborsReady() async throws {
        try await until("neighbours buffered") {
            PageDirection.allCases.compactMap { self.pager.store.neighbor($0) }.filter(\.isVideo)
                .allSatisfy { self.c.player(for: $0.id)?.currentItem?.status == .readyToPlay }
        }
    }

    /// Exactly the active video plays, nothing else, right now (same turn).
    private func assertOnlyActivePlays(_ note: String, line: UInt = #line) {
        let playing = c.slots.filter { $0.player.rate > 0 }.compactMap { $0.item?.id }
        XCTAssertEqual(playing, c.activeItem?.isVideo == true ? [c.activeID!] : [], note, line: line)
    }

    /// Drag slowly to the next page, checking the rule on every step.
    private func sweep(_ dir: PageDirection, line: UInt = #line) throws {
        let from = try XCTUnwrap(c.activeItem), to = try XCTUnwrap(pager.store.neighbor(dir), "no neighbour \(dir)", line: line)
        let axis: Axis = dir == .left || dir == .right ? .horizontal : .vertical
        let sign: CGFloat = dir == .down || dir == .right ? 1 : -1
        let len = axis == .vertical ? pager.view.bounds.height : pager.view.bounds.width
        var switched = false
        for i in 0...100 {
            pager.setOffset(sign * len * CGFloat(i) / 100, axis: axis)
            let seen = pager.visibleFraction(to)
            if seen >= 0.25 - 1e-6 { switched = true }
            XCTAssertEqual(c.activeID, switched ? to.id : from.id, "\(dir) at \(i)%: \(seen) of the new video visible", line: line)
            assertOnlyActivePlays("\(dir) at \(i)%", line: line)
        }
        XCTAssertTrue(switched, line: line)
        // ...and back, then forward again and settle.
        for i in stride(from: 99, through: 0, by: -1) {
            pager.setOffset(sign * len * CGFloat(i) / 100, axis: axis)
            assertOnlyActivePlays("\(dir) back at \(i)%", line: line)
        }
        XCTAssertEqual(c.activeID, from.id, "dragged all the way back", line: line)
        pager.setOffset(sign * len * 0.6, axis: axis)
        pager.release(velocity: 0)
        pager.stepSpring(to: 2)
        XCTAssertEqual(c.activeID, to.id, line: line)
        XCTAssertEqual(pager.store.current?.id, to.id, line: line)
        assertOnlyActivePlays("\(dir) settled", line: line)
    }

    func test25PercentHandoffInEveryDirection() async throws {
        for dir in [PageDirection.down, .down, .up, .right, .down, .left, .down, .down, .down, .up] {
            try sweep(dir)
            try await until("branch loaded") { self.pager.store.neighbor(.right) != nil && self.pager.store.neighbor(.down) != nil }
            try await neighborsReady()
        }
        XCTAssertEqual(c.maxPlayingObserved, 1, "two videos played at once")
    }

    func testIncomingVideoIsAlreadyBufferedAndMovingWhenItSettles() async throws {
        for dir in [PageDirection.down, .right, .left, .up] {
            let to = try XCTUnwrap(pager.store.neighbor(dir))
            let len = dir == .left || dir == .right ? pager.view.bounds.width : pager.view.bounds.height
            let sign: CGFloat = dir == .down || dir == .right ? 1 : -1
            pager.setOffset(sign * len * 0.45, axis: dir == .left || dir == .right ? .horizontal : .vertical)
            XCTAssertEqual(c.activeID, to.id)
            let t0 = CACurrentMediaTime()
            let player = try XCTUnwrap(c.player(for: to.id))
            let start = player.currentTime().seconds
            try await until("moving", 1) { player.timeControlStatus == .playing && player.currentTime().seconds > start }
            print("LATENCY \(dir): \(Int((CACurrentMediaTime() - t0) * 1000)) ms from 25% to a moving clock")
            pager.release(velocity: sign * 800)
            pager.stepSpring(to: 2)
            try await until("neighbours") { self.pager.store.neighbor(.right) != nil }
            try await neighborsReady()
        }
    }

    func testRapidSwipesChainAndNeverOverlap() async throws {
        let first = pager.store.lane.activeIndex
        for _ in 0..<6 {
            pager.setOffset(120, axis: .vertical)
            pager.release(velocity: 2500)
            try await until("settled", 2) { !self.pager.isSettling }
            assertOnlyActivePlays("rapid")
        }
        XCTAssertEqual(pager.store.lane.activeIndex, first + 6)
        XCTAssertEqual(c.maxPlayingObserved, 1)
    }

    /// One quick swipe through the gesture path a finger takes: 30 ms on the glass, 10 pt a frame.
    private func flick(_ dir: PageDirection, check: () -> Void = {}) async throws {
        let v: CGVector = switch dir { case .down: .init(dx: 0, dy: -1); case .up: .init(dx: 0, dy: 1); case .right: .init(dx: -1, dy: 0); case .left: .init(dx: 1, dy: 0) }
        pager.touchDown(); check()
        pager.beginDrag(translation: CGPoint(x: v.dx * 12, y: v.dy * 12), velocity: CGPoint(x: v.dx * 1800, y: v.dy * 1800)); check()
        for _ in 0..<3 { try await Task.sleep(for: .milliseconds(10)); pager.nudge(10 * (dir == .down || dir == .right ? 1 : -1)); check() }
        pager.touchUp()
        pager.endDrag(velocity: dir == .down || dir == .right ? 1800 : -1800); check()
    }

    private func assertCentred(_ id: String, line: UInt = #line) throws {
        let page = try XCTUnwrap(pager.page(id), "\(id) has no page", line: line)
        XCTAssertEqual(page.transform, .identity, "off-centre", line: line)
        XCTAssertEqual(page.center, CGPoint(x: pager.view.bounds.midX, y: pager.view.bounds.midY), line: line)
        XCTAssertNotNil(page.superview, line: line)
        if page.item.isVideo { XCTAssertNotNil(page.media.player?.currentItem, "blank", line: line) }
    }

    private final class Gaps: NSObject {
        var last: CFTimeInterval = 0, all: [Double] = []
        @objc func tick(_ l: CADisplayLink) { let now = CACurrentMediaTime(); if last > 0 { all.append((now - last) * 1000) }; last = now }
    }

    /// Eight swipes, one every 110 ms, against a slide that takes ~450: eight pages, whatever the slides were doing.
    func testSpamSwipesAllCount() async throws {
        let gaps = Gaps(), link = CADisplayLink(target: gaps, selector: #selector(Gaps.tick))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate(); let g = gaps.all.sorted(); print("SPAM frames \(g.count), median \(Int(g[g.count / 2])) ms, p99 \(Int(g[g.count * 99 / 100])) ms, worst \(Int(g.last!)) ms") }
        for immersive in [false, true] {
            pager.setImmersive(immersive)
            for dir in [PageDirection.down, .up] {
                try await until("enough loaded") { self.pager.store.lane.items.count > self.pager.store.lane.activeIndex + 9 }
                let first = pager.store.lane.activeIndex, before = pager.catches, t0 = CACurrentMediaTime()
                for _ in 0..<8 {
                    try await flick(dir) { self.assertOnlyActivePlays("mid-swipe") }
                    try await Task.sleep(for: .milliseconds(70))
                    assertOnlyActivePlays("between swipes")
                }
                let took = CACurrentMediaTime() - t0
                try await until("settled", 2) { !self.pager.isSettling }
                XCTAssertEqual(pager.store.lane.activeIndex, first + (dir == .down ? 8 : -8), "every swipe turned a page")
                XCTAssertGreaterThanOrEqual(pager.catches - before, 6, "the swipes really did interrupt slides")
                print("SPAM \(dir) immersive=\(immersive): 8 pages in \(Int(took * 1000)) ms, \(pager.catches - before) caught mid-slide, max playing \(c.maxPlayingObserved)")
                try assertCentred(pager.store.current!.id)
                assertOnlyActivePlays("settled")
            }
        }
        XCTAssertEqual(c.maxPlayingObserved, 1)
        XCTAssertEqual(c.activeID, "fmain-0")
    }

    /// Catching a slide moves nothing on screen: not the page coming in, not the one leaving.
    func testCatchingASlideDoesNotJump() async throws {
        try await flick(.down)
        for wait in [30, 60, 90, 120] {
            try await Task.sleep(for: .milliseconds(wait))
            let id = try XCTUnwrap(c.activeID), page = try XCTUnwrap(pager.page(id)), y = page.transform.ty
            pager.touchDown()
            XCTAssertEqual(pager.page(id)?.transform.ty ?? .infinity, y, accuracy: 0.01, "caught after \(wait) ms")
            XCTAssertTrue(pager.page(id) === page, "the page on screen was replaced")
            pager.beginDrag(translation: CGPoint(x: 0, y: -12), velocity: CGPoint(x: 0, y: -1500))
            pager.touchUp()
            pager.endDrag(velocity: 1500)
        }
        try await until("settled", 2) { !self.pager.isSettling }
        XCTAssertEqual(pager.store.lane.activeIndex, 5)
        XCTAssertEqual(c.maxPlayingObserved, 1)
    }

    /// Touching a sliding page and letting go lets it arrive.
    func testTouchWithoutASwipeLetsThePageArrive() async throws {
        try await flick(.down)
        try await Task.sleep(for: .milliseconds(40))
        pager.touchDown()
        pager.touchUp()
        try await until("settled", 2) { !self.pager.isSettling }
        XCTAssertEqual(pager.store.lane.activeIndex, 1)
        try assertCentred("fmain-1")
    }

    /// A header button pressed while a page slides: the touch catches the page, then the button's own slide wins.
    func testHeaderButtonsWorkMidSlide() async throws {
        for (go, there) in [(pager.actions.openStart, "start"), (pager.actions.leaveStart, "fmain-1")] {
            if there == "start" { try await flick(.down); try await Task.sleep(for: .milliseconds(60)) }
            pager.touchDown()
            go()
            pager.touchUp()
            if there == "start" { try await Task.sleep(for: .milliseconds(80)) }
            else { try await until("settled", 2) { !self.pager.isSettling } }
            if there == "start" { XCTAssertTrue(pager.store.startAbove || pager.store.atStart) }
        }
        XCTAssertFalse(pager.store.atStart)
        XCTAssertEqual(c.activeID, "fmain-1")
        XCTAssertEqual(c.maxPlayingObserved, 1)
        try assertCentred("fmain-1")
    }

    /// A feed that did not start from the shuffle still has it to the left, and itself to the right of that.
    func testSwipingLeftFromAnOpenedTopicOrLinkGoesToRandom() async throws {
        for open in ["topic", "link"] {
            if open == "topic" {
                let opened = try await pager.store.openFeed(FeedAnchor(kind: .topic, key: "latest", label: "Latest")) { true }
                XCTAssertTrue(opened)
            } else { pager.store.show(try XCTUnwrap(pager.store.item)) }
            let first = try XCTUnwrap(pager.store.item).id
            XCTAssertEqual(pager.store.depth, 0)
            XCTAssertNotNil(pager.store.lane.anchor)
            try await until("the shuffle is ready", 3) { self.pager.store.neighbor(.left) != nil }
            try await flick(.left)
            try await until("settled", 2) { !self.pager.isSettling }
            XCTAssertNil(pager.store.lane.anchor, "\(open): Random"); XCTAssertNil(pager.headerState.anchor)
            XCTAssertEqual(pager.store.depth, 0); XCTAssertFalse(pager.headerState.inSideLane)
            XCTAssertNotEqual(c.activeID, first)
            try assertCentred(try XCTUnwrap(c.activeID))
            // Back to the right: the same meme it was left at.
            try await flick(.right)
            try await until("settled", 2) { !self.pager.isSettling }
            XCTAssertEqual(c.activeID, first); XCTAssertEqual(pager.store.depth, 1)
            // The header's "random" goes the same way.
            pager.actions.goHome()
            try await until("home", 3) { self.pager.store.depth == 0 && !self.pager.isSettling }
            XCTAssertNil(pager.store.lane.anchor)
        }
        XCTAssertEqual(c.maxPlayingObserved, 1)
    }

    /// Going into a lane nothing moves but sideways: not the page leaving, not the one coming; the title rides with its page.
    func testSideSlidesOnlyMoveSideways() async throws {
        try await until("its lane", 3) { self.pager.store.neighbor(.right) != nil }
        let from = try XCTUnwrap(pager.page("fmain-0")), to = try XCTUnwrap(pager.page(try XCTUnwrap(pager.store.neighbor(.right)).id))
        try await until("both pictures are in", 5) { from.media.naturalSize != nil && to.media.naturalSize != nil }
        pager.view.layoutIfNeeded()
        let w = pager.view.bounds.width, frames = (from.media.frame, to.media.frame)
        XCTAssertEqual(frames.1.minY - frames.0.minY, FaithfulLayout.anchorLine, "laid out for its lane before it is seen")
        for dir in [PageDirection.right, .left] {
            try await flick(dir)
            while pager.isSettling {
                XCTAssertEqual(from.media.frame, frames.0); XCTAssertEqual(to.media.frame, frames.1)
                XCTAssertEqual(from.transform.ty, 0); XCTAssertEqual(to.transform.ty, 0)
                XCTAssertEqual(to.transform.tx - from.transform.tx, w, accuracy: 0.01)
                let title = try XCTUnwrap(pager.headerState.titles?.first)
                XCTAssertEqual(title.x, to.transform.tx, accuracy: 0.01)
                try await Task.sleep(for: .milliseconds(8))
            }
            XCTAssertEqual(pager.headerState.titles?.count, dir == .right ? 1 : 0)
        }
    }

    /// The same slides both ways, timed frame by frame: what the main thread spends, and how evenly the page moves.
    func testSideSlidesAreAsSmoothAsVerticalOnes() async throws {
        try await until("its lane", 3) { self.pager.store.neighbor(.right) != nil }
        pager.reportsDebug = false
        var report = [String: (median: Double, p95: Double, worst: Double)]()
        for (name, there, back) in [("vertical", PageDirection.down, PageDirection.up), ("horizontal", .right, .left)] {
            let gaps = Gaps(), link = CADisplayLink(target: gaps, selector: #selector(Gaps.tick))
            for _ in 0..<4 {
                for dir in [there, back] {
                    try await until("neighbour", 3) { self.pager.store.neighbor(dir) != nil }
                    gaps.last = 0
                    link.add(to: .main, forMode: .common)
                    try await flick(dir)
                    try await until("settled", 2) { !self.pager.isSettling }
                    link.remove(from: .main, forMode: .common)
                    try await Task.sleep(for: .milliseconds(400))
                }
            }
            link.invalidate()
            let g = gaps.all.sorted()
            report[name] = (g[g.count / 2], g[g.count * 95 / 100], g.last!)
            print("SMOOTH \(name): \(g.count) frames, median \(Int(g[g.count / 2])), p95 \(Int(g[g.count * 95 / 100])), worst \(Int(g.last!)) ms, over 25 ms: \(g.filter { $0 > 25 }.count)")
        }
        XCTAssertLessThan(try XCTUnwrap(report["horizontal"]).p95, try XCTUnwrap(report["vertical"]).p95 + 17, "no worse than a frame off")
    }

    /// The fixtures with captions as long as the real ones.
    private struct WordySource: FeedSource {
        let base = FixtureFeedSource()
        private func wordy(_ i: FeedItem) -> FeedItem {
            var i = i
            i.transcript = String(repeating: "Many people have asked me to suggest **date haircuts**, so here is one. ", count: 8)
            i.description = String(repeating: "This video features a man wearing a **top hat, monocle, and mustache** overlay. ", count: 6)
            return i
        }
        func page(_ r: FeedPageRequest) async throws -> FeedPage { var p = try await base.page(r); p.items = p.items.map(wordy); return p }
        func topics() async throws -> [Topic] { try await base.topics() }
        func item(id: String) async throws -> FeedItem? { try await base.item(id: id).map(wordy) }
        func flag(_ item: FeedItem, name: String?) async throws {}
    }

    /// Every change of mode, timed frame by frame with captions of real length: how much later than due the frames came.
    func testTransitionsDoNotHitch() async throws {
        pager = PagerViewController(source: WordySource(), chrome: ChromeFactory.make())
        window.rootViewController = pager
        try await until("feed loaded") { self.c.playingCount == 1 && self.pager.store.neighbor(.right) != nil }
        try await flick(.down); try await Task.sleep(for: .seconds(1))
        pager.reportsDebug = false
        func fields(_ v: UIView) -> [UITextField] { v.subviews.flatMap { ($0 as? UITextField).map { [$0] } ?? fields($0) } }
        let header = pager.view.subviews.last { $0 is PassthroughView }!
        let field = try XCTUnwrap(fields(header).first)
        field.becomeFirstResponder(); try await Task.sleep(for: .seconds(2)); field.resignFirstResponder()   // the system loads its keyboard once
        try await Task.sleep(for: .seconds(1))
        let steps: [(String, () -> Void)] = [
            ("immersive on", { self.pager.setImmersive(true) }), ("immersive off", { self.pager.setImmersive(false) }),
            ("grid on", { self.pager.setGrid(true) }), ("grid off", { self.pager.setGrid(false) }),
            ("search open", { field.becomeFirstResponder() }), ("search close", { field.resignFirstResponder() }),
            ("start open", { self.pager.actions.openStart() }), ("start leave", { self.pager.actions.leaveStart() }),
            ("topic", { self.pager.actions.openSideLane() }), ("random", { self.pager.actions.goHome() }),
        ]
        for (name, act) in steps {
            var first = 0.0, late = 0.0, worst = 0.0, call = 0.0
            for _ in 0..<3 {
                // Each step runs on its own; its opposite undoes it, unmeasured, before the next round.
                let i = steps.firstIndex { $0.0 == name }!, undo = steps[i % 2 == 0 ? i + 1 : i - 1].1
                if i % 2 == 1 { undo(); try await Task.sleep(for: .milliseconds(700)) }
                let gaps = Gaps(), link = CADisplayLink(target: gaps, selector: #selector(Gaps.tick))
                link.add(to: .main, forMode: .common)
                try await Task.sleep(for: .milliseconds(60)); gaps.all = []
                let t0 = CACurrentMediaTime()
                act()
                call += (CACurrentMediaTime() - t0) * 1000 / 3
                try await Task.sleep(for: .milliseconds(500))
                link.invalidate()
                // The frame the tap itself is handled in, then the motion, where a late frame shows as a stutter.
                first = max(first, gaps.all.prefix(2).max() ?? 0)
                let motion = gaps.all.dropFirst(2)
                late += motion.map { max(0, $0 - 17) }.reduce(0, +) / 3; worst = max(worst, motion.max() ?? 0)
                if i % 2 == 0 { undo(); try await Task.sleep(for: .milliseconds(700)) }
            }
            print("HITCH \(name): call \(Int(call)) ms, first frame \(Int(first)) ms, then \(Int(late)) ms late in all, worst \(Int(worst)) ms")
        }
        XCTAssertEqual(c.maxPlayingObserved, 1)
    }

    /// Down, into the side lane and back, each before the last has arrived.
    func testTurningTheCornerMidSlide() async throws {
        try await flick(.down)
        try await until("its lane", 2) { self.pager.store.neighbor(.right) != nil }
        try await flick(.right)
        try await Task.sleep(for: .milliseconds(60))
        try await flick(.down)
        assertOnlyActivePlays("turned")
        try await Task.sleep(for: .milliseconds(60))
        try await flick(.left)
        try await until("settled", 2) { !self.pager.isSettling }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(pager.store.depth, 0)
        XCTAssertEqual(pager.store.lane.activeIndex, 1)
        try assertCentred("fmain-1")
        XCTAssertEqual(c.maxPlayingObserved, 1)
    }

    // MARK: controls

    func testControlsStartHiddenAndGoAwayQuickly() async throws {
        let first = try XCTUnwrap(pager.page("fmain-0"))
        XCTAssertFalse(first.controls.isShown, "hidden when the feed opens")
        for alpha in [first.controls.mute, first.controls.fullscreen, first.controls.progress, first.controls.remaining].map(\.alpha) { XCTAssertEqual(alpha, 0) }
        pager.setOffset(300, axis: .vertical)
        XCTAssertFalse(try XCTUnwrap(pager.page("fmain-1")).controls.isShown, "hidden on the way in")
        pager.release(velocity: 1500)
        try await until("settled", 2) { !self.pager.isSettling }
        let page = try XCTUnwrap(pager.page("fmain-1"))
        XCTAssertFalse(page.controls.isShown, "hidden on arrival")

        // The strip at the bottom brings them up without pausing; they go by themselves.
        page.tap(at: page.convert(CGPoint(x: page.controls.bounds.midX, y: page.controls.bounds.maxY - 12), from: page.controls))
        XCTAssertTrue(page.controls.isShown)
        XCTAssertEqual(c.playingCount, 1, "not paused")
        var t0 = CACurrentMediaTime()
        try await until("gone", 2) { !page.controls.isShown }
        XCTAssertLessThan(CACurrentMediaTime() - t0, 1.5)
        // Paused they stay; resuming clears them at once or nearly.
        page.tap(at: page.media.center)
        XCTAssertTrue(page.controls.isShown)
        try await Task.sleep(for: .seconds(1.6))
        XCTAssertTrue(page.controls.isShown, "paused: still there to scrub with")
        page.tap(at: page.media.center)
        t0 = CACurrentMediaTime()
        try await until("gone after resuming", 2) { !page.controls.isShown }
        XCTAssertLessThan(CACurrentMediaTime() - t0, 0.8)
    }

    func testTapsActAtOnceAndADoubleTapOnlySkips() async throws {
        let page = try XCTUnwrap(pager.page("fmain-0")), item = page.item, w = page.bounds.width
        try await until("duration") { self.c.time(of: item).duration > 0 }
        for x in [0.5, 0.1, 0.9] {      // pause and play in the same turn as the tap, wherever it lands
            page.tap(at: CGPoint(x: w * x, y: page.media.center.y)); XCTAssertEqual(c.playingCount, 0, "pause at \(x)")
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertFalse(page.controls.pauseIcon.isHidden)
            page.tap(at: CGPoint(x: w * x, y: page.media.center.y)); XCTAssertEqual(c.playingCount, 1, "play at \(x)")
            try await Task.sleep(for: .milliseconds(350))
        }
        try await until("controls gone", 2) { !page.controls.isShown }
        XCTAssertEqual(PagerPhysics.skipSeconds, 5)
        for (x, sign, text) in [(0.9, 1.0, "+5s"), (0.1, -1.0, "-5s")] {
            let before = c.time(of: item).current
            page.tap(at: CGPoint(x: w * x, y: page.media.center.y))
            try await Task.sleep(for: .milliseconds(120))
            page.tap(at: CGPoint(x: w * x, y: page.media.center.y))
            XCTAssertEqual(c.time(of: item).current, max(0, before + 5 * sign), accuracy: 0.4)
            XCTAssertEqual(c.playingCount, 1, "still playing")
            let hint = page.controls.skipHint
            XCTAssertEqual(hint.text, text)
            XCTAssertEqual(hint.center.y, page.controls.bounds.midY, accuracy: 0.5)
            let cw = page.controls.bounds.width
            XCTAssertTrue(sign > 0 ? hint.center.x > cw * 0.75 : hint.center.x < cw * 0.25, "by its edge")
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(hint.layer.presentation()?.opacity ?? 0, 1, accuracy: 0.01)
            XCTAssertFalse(page.controls.isShown, "a skip brings up nothing else")
            XCTAssertTrue(page.controls.pauseIcon.isHidden)
            try await until("the hint is gone", 1) { (hint.layer.presentation()?.opacity ?? 0) < 0.01 && hint.alpha == 0 }
        }
        XCTAssertEqual(c.maxPlayingObserved, 1)
    }

    // MARK: start screen, autoplay, grid, header

    func testStartScreenIsThePageAboveAndScrollsBack() async throws {
        for _ in 0..<3 { try await flick(.down); try await Task.sleep(for: .milliseconds(80)) }
        try await until("settled", 2) { !self.pager.isSettling }
        pager.actions.openStart()
        let start = try XCTUnwrap(pager.page("start")), meme = try XCTUnwrap(pager.page("fmain-3"))
        XCTAssertLessThan(start.transform.ty, 0, "comes in from above")
        var last = -CGFloat.infinity
        while pager.isSettling {
            XCTAssertGreaterThanOrEqual(start.transform.ty, last); last = start.transform.ty
            if meme.superview != nil { XCTAssertGreaterThanOrEqual(meme.transform.ty, 0, "the meme leaves downward") }
            try await Task.sleep(for: .milliseconds(8))
        }
        XCTAssertTrue(pager.store.atStart)
        XCTAssertEqual(c.playingCount, 0, "nothing plays behind it")
        try assertCentred("start")
        // Down again: the meme it was opened from.
        try await flick(.down)
        try await until("settled", 2) { !self.pager.isSettling }
        XCTAssertEqual(c.activeID, "fmain-3")
        XCTAssertEqual(c.playingCount, 1)
        // From the first meme it is simply the page above.
        for _ in 0..<4 { try await flick(.up); try await Task.sleep(for: .milliseconds(80)) }
        try await until("settled", 2) { !self.pager.isSettling }
        XCTAssertTrue(pager.store.atStart)
        XCTAssertEqual(c.playingCount, 0)
        XCTAssertEqual(c.maxPlayingObserved, 1)
    }

    func testAutoplayGoesOnAtTheEndAndLoopsWithout() async throws {
        defer { NativeSettings.shared.autoplay = false }
        func nearTheEnd() async throws {
            let item = try XCTUnwrap(c.activeItem)
            try await until("duration") { self.c.time(of: item).duration > 0 }
            c.seek(to: c.time(of: item).duration - 0.3)
        }
        NativeSettings.shared.autoplay = false
        try await nearTheEnd()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(c.activeID, "fmain-0", "loops")
        NativeSettings.shared.autoplay = true
        try await nearTheEnd()
        try await until("on to the next", 3) { self.c.activeID == "fmain-1" && !self.pager.isSettling }
        XCTAssertEqual(c.maxPlayingObserved, 1)
        // An image gets five seconds.
        for _ in 0..<3 { try await flick(.down); try await Task.sleep(for: .milliseconds(80)) }
        try await until("on the image", 2) { self.c.activeID == "fmain-4" && !self.pager.isSettling }
        let t0 = CACurrentMediaTime()
        try await until("past the image", 7) { self.c.activeID == "fmain-5" }
        XCTAssertGreaterThan(CACurrentMediaTime() - t0, 4.5)
    }

    func testGridQuietsTheFeedAndPickingGoesThere() async throws {
        pager.setGrid(true)
        XCTAssertEqual(c.playingCount, 0)
        XCTAssertTrue(pager.headerState.isGrid)
        pager.setGrid(false)
        XCTAssertEqual(c.playingCount, 1)
        pager.store.jump(to: "fmain-6")
        XCTAssertEqual(c.activeID, "fmain-6")
        try assertCentred("fmain-6")
    }

    /// Every frame of going into a topic and back: the header's controls do not move, and it says so at once.
    func testHeaderTopStaysPut() async throws {
        func tops() -> [CGFloat] {
            func markers(_ v: UIView) -> [UIView] { v.subviews.flatMap { ($0 is ChromeTarget.Marker ? [$0] : []) + markers($0) } }
            let box = pager.view.subviews.last { $0 is PassthroughView }!
            return markers(box).map { m in (m.layer.presentation() ?? m.layer).convert(m.bounds, to: nil).minY }.sorted()
        }
        try await Task.sleep(for: .milliseconds(300))
        let rest = tops()
        XCTAssertGreaterThanOrEqual(rest.count, 5)
        for go in [pager.actions.openSideLane, pager.actions.goHome] {
            let was = pager.headerState.inSideLane
            go()
            XCTAssertNotEqual(pager.headerState.inSideLane, was, "the chip answers in the same turn")
            for _ in 0..<60 {
                XCTAssertEqual(try XCTUnwrap(tops().first), try XCTUnwrap(rest.first), accuracy: 0.01)
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(Array(tops().prefix(rest.count)), rest)      // a lane's title below may add its own
        }
    }

    func testMuteIsGlobalAndUnmutedByDefault() async throws {
        XCTAssertTrue(c.slots.allSatisfy { !$0.player.isMuted }, "unmuted by default")
        c.setMuted(true)
        XCTAssertTrue(c.slots.allSatisfy(\.player.isMuted))
        for dir in [PageDirection.down, .right, .down] {
            try sweep(dir)
            XCTAssertTrue(c.slots.allSatisfy(\.player.isMuted), "still muted after \(dir)")
            try await until("neighbours") { self.pager.store.neighbor(.right) != nil && self.pager.store.neighbor(.down) != nil }
            try await neighborsReady()
        }
        c.setMuted(false)
        try sweep(.up)
        XCTAssertTrue(c.slots.allSatisfy { !$0.player.isMuted })
    }

    func testImmersiveUsesTheSamePagerAndRules() async throws {
        pager.setImmersive(true)
        try await test25PercentHandoffInEveryDirection()
        XCTAssertTrue(pager.isImmersive, "stays immersive while swiping")
        pager.setImmersive(false)
        assertOnlyActivePlays("left immersive")
    }

    func testPauseClearsOnTheNextVideoAndBackgroundPauses() async throws {
        c.togglePause()
        XCTAssertEqual(c.playingCount, 0)
        XCTAssertTrue(c.isPaused)
        pager.setOffset(pager.view.bounds.height * 0.6, axis: .vertical)
        XCTAssertEqual(c.playingCount, 1, "the next video plays even though the last one was paused")
        c.hold(.background)
        XCTAssertEqual(c.playingCount, 0)
        c.release(.background)
        XCTAssertEqual(c.playingCount, 1)
    }

    func testAStoppedVideoRestartsItself() async throws {
        try XCTUnwrap(c.player(for: c.activeID!)).pause()
        try await until("recovered", 1) { self.c.playingCount == 1 }
    }

    func testSkipAndScrub() async throws {
        let item = try XCTUnwrap(c.activeItem)
        try await until("duration") { self.c.time(of: item).duration > 0 }
        let before = c.time(of: item).current
        c.skip(by: 5)
        XCTAssertEqual(c.time(of: item).current, before + 5, accuracy: 0.3)
        XCTAssertEqual(c.lastSeekTolerance, .zero)
        c.skip(by: -100)
        XCTAssertEqual(c.time(of: item).current, 0, accuracy: 0.05)
        c.setScrubbing(true)
        XCTAssertEqual(c.playingCount, 0, "holds while scrubbing")
        c.seek(to: 3, tolerance: CMTime(seconds: 0.1, preferredTimescale: 600))
        c.seek(to: 4)
        c.setScrubbing(false)
        XCTAssertEqual(c.playingCount, 1)
        let p = try XCTUnwrap(c.player(for: item.id))
        try await until("landed on the last target", 2) { p.currentTime().seconds > 4 && p.currentTime().seconds < 5.5 }
    }

    /// The fixtures flash white for the first 0.1 s of every second, together with their beep. The frame on screen must
    /// agree with the clock that also drives the audio: at start, after a skip, after a handoff and across a loop.
    func testPictureFollowsTheAudioClock() async throws {
        func check(_ note: String) async throws {
            let player = try XCTUnwrap(c.player(for: c.activeID!)), item = try XCTUnwrap(player.currentItem)
            let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            item.add(out)
            defer { item.remove(out) }
            var frames = 0, worst = 0.0
            let end = CACurrentMediaTime() + 1.6
            while CACurrentMediaTime() < end {
                try await Task.sleep(for: .milliseconds(8))
                let now = item.currentTime()
                var shown = CMTime.invalid
                guard out.hasNewPixelBuffer(forItemTime: now), let b = out.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &shown) else { continue }
                frames += 1
                worst = max(worst, abs(now.seconds - shown.seconds))
                let phase = shown.seconds.truncatingRemainder(dividingBy: 1)
                if phase > 0.03 && phase < 0.07 { XCTAssertTrue(Self.isWhite(b), "\(note): no flash at \(shown.seconds)") }
                if phase > 0.2 && phase < 0.9 { XCTAssertFalse(Self.isWhite(b), "\(note): flash at \(shown.seconds)") }
            }
            print("AVSYNC \(note): \(frames) frames, worst \(Int(worst * 1000)) ms behind the clock")
            XCTAssertGreaterThan(frames, 20, note)
            XCTAssertLessThan(worst, 0.045, "\(note): within the 45 ms lip-sync limit")
        }
        try await check("start")
        c.skip(by: 5)
        try await Task.sleep(for: .milliseconds(300))
        try await check("after skip, across the loop")
        try sweep(.down)
        try await check("after handoff")
    }

    private static func isWhite(_ b: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        var sum = 0, n = 0
        for y in stride(from: h / 8, to: h, by: h / 8) { for x in stride(from: w / 8, to: w, by: w / 8) {
            let p = base + y * row + x * 4
            sum += Int(p[0]) + Int(p[1]) + Int(p[2]); n += 3
        } }
        return sum / n > 235
    }

    /// Work per frame of a drag must fit well inside a 120 Hz frame (8.3 ms), page turns inside two.
    func testFrameCost() async throws {
        var worst = 0.0, total = 0.0
        for i in 0..<600 {
            let t = CACurrentMediaTime()
            pager.setOffset(CGFloat(i % 200), axis: .vertical)
            let dt = CACurrentMediaTime() - t
            worst = max(worst, dt); total += dt
        }
        pager.setOffset(400, axis: .vertical)
        pager.release(velocity: 1000)
        let t = CACurrentMediaTime()
        pager.stepSpring(to: 2)
        let turn = CACurrentMediaTime() - t
        print(String(format: "FRAMECOST drag avg %.3f ms, worst %.3f ms, page turn %.2f ms", total / 600 * 1000, worst * 1000, turn * 1000))
        XCTAssertLessThan(total / 600, 0.002)
    }

    func testOpenedLinkShowsThatMeme() async throws {
        pager.open(URL(string: "https://tyepicdb.com/v/fmain-12")!)
        try await until("linked meme playing") { self.c.activeID == "fmain-12" && self.c.playingCount == 1 }
    }

    /// Leaving a video in any direction (vertical down/up, horizontal right/left) and returning restarts it at 0:00,
    /// while pausing/unpausing or toggling immersive mode on the same video keeps its playhead intact.
    func testVideoRestartsFromZeroOnReturnInAllDirections() async throws {
        func advanceActive(to seconds: Double) async throws -> FeedItem {
            let item = try XCTUnwrap(c.activeItem)
            try await until("duration") { self.c.time(of: item).duration > seconds + 0.5 }
            c.seek(to: seconds)
            let p = try XCTUnwrap(c.player(for: item.id))
            try await until("seeked past \(seconds)s") { p.currentTime().seconds >= seconds - 0.15 }
            return item
        }

        func assertRestartedNearZero(_ item: FeedItem, _ note: String, line: UInt = #line) async throws {
            let p = try XCTUnwrap(c.player(for: item.id), line: line)
            try await until("restarted \(note)", 2) {
                self.c.activeID == item.id && p.rate > 0 && p.currentTime().seconds < 0.6
            }
            XCTAssertLessThan(p.currentTime().seconds, 0.6, note, line: line)
            assertOnlyActivePlays(note, line: line)
        }

        // 1. Pause/unpause and immersive toggle on the SAME video must NOT restart.
        let first = try await advanceActive(to: 2.5)
        c.togglePause()
        XCTAssertEqual(c.playingCount, 0)
        c.togglePause()
        XCTAssertEqual(c.playingCount, 1)
        XCTAssertGreaterThan(c.time(of: first).current, 2.0, "pause/unpause keeps playhead")

        pager.setImmersive(true)
        try await Task.sleep(for: .milliseconds(100))
        pager.setImmersive(false)
        XCTAssertGreaterThan(c.time(of: first).current, 2.0, "immersive toggle keeps playhead")

        // 2. Vertical down then return up -> first restarts at 0:00.
        try await flick(.down)
        try await until("settled down", 2) { !self.pager.isSettling && self.c.activeID == "fmain-1" }
        let second = try await advanceActive(to: 2.5)
        try await flick(.up)
        try await until("settled back up", 2) { !self.pager.isSettling && self.c.activeID == first.id }
        try await assertRestartedNearZero(first, "vertical down -> up")

        // 3. Vertical up then return down -> second restarts at 0:00.
        try await flick(.down)
        try await until("settled back down", 2) { !self.pager.isSettling && self.c.activeID == second.id }
        try await assertRestartedNearZero(second, "vertical up -> down")

        // 4. Horizontal right into side lane and return left -> both lanes restart at 0:00 on return.
        try await until("side lane ready", 3) { self.pager.store.neighbor(.right) != nil }
        _ = try await advanceActive(to: 2.5)
        try await flick(.right)
        try await until("settled right", 2) { !self.pager.isSettling && self.pager.store.depth == 1 }
        let side = try await advanceActive(to: 2.5)

        try await flick(.left)
        try await until("settled left", 2) { !self.pager.isSettling && self.pager.store.depth == 0 && self.c.activeID == second.id }
        try await assertRestartedNearZero(second, "horizontal right -> left")

        try await flick(.right)
        try await until("settled back right", 2) { !self.pager.isSettling && self.pager.store.depth == 1 && self.c.activeID == side.id }
        try await assertRestartedNearZero(side, "horizontal left -> right")

        XCTAssertEqual(c.maxPlayingObserved, 1, "never two videos playing at once")
    }
}

/// A source that fails, then works.
private final class FlakySource: FeedSource, @unchecked Sendable {
    var failures = 1
    let real = FixtureFeedSource()
    func page(_ r: FeedPageRequest) async throws -> FeedPage {
        if failures > 0 { failures -= 1; throw URLError(.notConnectedToInternet) }
        return try await real.page(r)
    }
    func topics() async throws -> [Topic] { [] }
    func item(id: String) async throws -> FeedItem? { nil }
    func flag(_ item: FeedItem, name: String?) async throws {}
}

@MainActor
final class NativeEngineStoreTests: XCTestCase {
    func testFailedFeedShowsAnErrorThenRecovers() async throws {
        let store = FeedStore(source: FlakySource())
        XCTAssertEqual(store.status, .loading)
        store.start()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.status, .error("Couldn't reach tyDB."))
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertNil(store.status)
        XCTAssertNotNil(store.current)
    }
}
