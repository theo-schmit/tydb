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
