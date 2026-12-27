import XCTest
@testable import tyDB

final class NativeEngineMathTests: XCTestCase {
    func testPageDelta() {
        let h: CGFloat = 800
        func d(_ p: CGFloat, _ v: CGFloat) -> Int { PagerMath.pageDelta(offset: p * h, velocity: v, pageLength: h) }
        XCTAssertEqual(d(0.05, 900), 1, "a short flick pages")
        XCTAssertEqual(d(-0.05, -900), -1)
        XCTAssertEqual(d(0.3, 0), 0, "a slow short drag returns")
        XCTAssertEqual(d(0.55, 0), 1)
        XCTAssertEqual(d(0.6, -900), 0, "flicking back never jumps to the other side")
        XCTAssertEqual(d(0.2, 9000), 1, "never more than one page")
    }

    func testFlicksFromAPageStillSlidingIn() {
        let h: CGFloat = 800
        func d(_ p: CGFloat, _ v: CGFloat, from s: CGFloat) -> Int { PagerMath.pageDelta(offset: p * h, velocity: v, pageLength: h, start: s * h) }
        XCTAssertEqual(PagerMath.pageDelta(offset: 0, velocity: 900, pageLength: h), 1, "a flick too short to have moved anything")
        for s: CGFloat in [-0.9, -0.5, -0.1] {
            XCTAssertEqual(d(s + 0.05, 900, from: s), 1, "onward, although the page is still short of its place")
            XCTAssertEqual(d(s, 900, from: s), 1)
            XCTAssertEqual(d(s + 0.05, 100, from: s), 0, "a gentle nudge onward never goes back")
            XCTAssertEqual(d(s - 0.05, -900, from: s), -1, "and back again is back")
            XCTAssertEqual(d(-s - 0.05, -900, from: -s), -1, "the same the other way")
            XCTAssertEqual(d(-s + 0.05, 900, from: -s), 1)
        }
    }

    @MainActor func testTheTitleLineMovesTheMediaDownWithoutResizingIt() {
        for (size, top) in [(CGSize(width: 402, height: 874), 62.0), (CGSize(width: 375, height: 667), 20), (CGSize(width: 440, height: 956), 62)] {
            let a = FaithfulLayout.mediaRect(in: size, safeTop: top, anchored: false), b = FaithfulLayout.mediaRect(in: size, safeTop: top, anchored: true)
            XCTAssertEqual(a.size, b.size); XCTAssertEqual(b.minY - a.minY, FaithfulLayout.anchorLine)
            XCTAssertGreaterThan(size.height - b.maxY, 120, "there is still a caption")
        }
    }

    func testAxisLockAndRubberBand() {
        XCTAssertEqual(PagerMath.lockAxis(translation: CGPoint(x: 10, y: 9), velocity: .zero), .vertical)
        XCTAssertEqual(PagerMath.lockAxis(translation: CGPoint(x: 14, y: 9), velocity: .zero), .horizontal)
        for x: CGFloat in [-300, -20, 0, 20, 300, 900] {
            let shown = PagerMath.constrain(x, hasPrev: false, hasNext: false, pageLength: 800)
            XCTAssertLessThanOrEqual(abs(shown), abs(x))
            XCTAssertEqual(PagerMath.unconstrain(shown, hasPrev: false, hasNext: false, pageLength: 800), x, accuracy: 0.01)
        }
    }

    func testSpringNeverOvershootsAndSettlesFast() {
        for v: CGFloat in [0, 500, 3000, 12000] {
            let s = CriticalSpring(from: 200, target: 800, velocity: v, response: PagerPhysics.verticalResponse)
            var last: CGFloat = 200
            for i in 0...120 {
                let x = s.value(at: CGFloat(i) / 120)
                XCTAssertGreaterThanOrEqual(x, last - 0.01)
                XCTAssertLessThanOrEqual(x, 800.01)
                last = x
            }
            XCTAssertTrue(s.isSettled(at: 0.65))
        }
    }

    func testPlayingRule() {
        // Forward: takes over at exactly 25%.
        XCTAssertEqual(PagerMath.playing(active: "a", last: ["a": 0.76, "b": 0.24], now: ["a": 0.751, "b": 0.249]), "a")
        XCTAssertEqual(PagerMath.playing(active: "a", last: ["a": 0.76, "b": 0.24], now: ["a": 0.75, "b": 0.25]), "b")
        // Reversing early hands back when the newcomer drops under 25%.
        XCTAssertEqual(PagerMath.playing(active: "b", last: ["a": 0.74, "b": 0.26], now: ["a": 0.76, "b": 0.24]), "a")
        // Reversing late: the first one comes back into frame through 25%.
        XCTAssertEqual(PagerMath.playing(active: "b", last: ["a": 0.2, "b": 0.8], now: ["a": 0.26, "b": 0.74]), "a")
        // Caught mid-settle with 30% of the old one still showing: no flip.
        XCTAssertEqual(PagerMath.playing(active: "b", last: ["a": 0.35, "b": 0.65], now: ["a": 0.3, "b": 0.7, "c": 0]), "b")
        XCTAssertEqual(PagerMath.playing(active: nil, last: [:], now: ["a": 1]), "a")
    }

    func testVisibleFractionUsesTheVideoNotThePage() {
        let v = CGSize(width: 400, height: 800)
        let landscape = CGRect(x: 0, y: 300, width: 400, height: 200)
        XCTAssertEqual(PagerMath.visibleFraction(of: landscape, shiftedBy: CGPoint(x: 0, y: 500), in: v), 0)
        XCTAssertEqual(PagerMath.visibleFraction(of: landscape, shiftedBy: CGPoint(x: 0, y: 450), in: v), 0.25)
        XCTAssertEqual(PagerMath.visibleFraction(of: landscape, shiftedBy: CGPoint(x: 300, y: 0), in: v), 0.25)
    }

    func testRemaining() {
        XCTAssertEqual(PagerMath.remaining(current: 0, duration: 65), "-1:05")
        XCTAssertEqual(PagerMath.remaining(current: 64.2, duration: 65), "-0:01")
        XCTAssertEqual(PagerMath.remaining(current: 65, duration: 65), "-0:00")
        XCTAssertEqual(PagerMath.remaining(current: 0, duration: .nan), "-0:00")
    }
}
