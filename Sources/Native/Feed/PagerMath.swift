import CoreGraphics
import Foundation

// OWNED BY THE ENGINE WORKER. Pure pager/playback math, unit-tested in Tests/NativeEngineMathTests.swift.
// Constants come from ~/tydb-shots-export/swift-v1/research/reels-physics.md (§2–§5, "Tunable Constants Table")
// and avfoundation-playback.md (§3.1 handoff rule, §6 skips); deviations are noted inline.

enum PagerPhysics {
    /// UIScrollView.DecelerationRate.fast. Used to project a slow release's travel (reels-physics §2).
    static let deceleration: CGFloat = 0.99
    /// A release at least this fast (pt/s) commits one page in its direction regardless of distance (§2, rule 3).
    static let flickVelocity: CGFloat = 300
    /// Critically damped settle, no overshoot (§3). `response` is the spring period in seconds.
    static let verticalResponse: Double = 0.34
    static let horizontalResponse: Double = 0.36
    /// Apple's UIScrollView rubber-band constant (§4).
    static let rubberBand: CGFloat = 0.55
    /// Horizontal wins only when |dx| > |dy| * 1.25: diagonals go vertical (§5).
    static let horizontalBias: CGFloat = 1.25
    /// A page starts playing the moment this much of it is visible (avfoundation-playback §3.1).
    static let handoffFraction: CGFloat = 0.25
    /// Double-tap skip. ±5 s, not YouTube's 10: tyDB clips run 5–60 s, so 10 s would skip most of a meme.
    static let skipSeconds: Double = 5
}

enum Axis: Equatable, Sendable { case vertical, horizontal }

enum PagerMath {
    /// WWDC18 "Designing Fluid Interfaces" projection: distance travelled from `velocity` (pt/s) until rest.
    static func project(_ velocity: CGFloat, rate: CGFloat = PagerPhysics.deceleration) -> CGFloat {
        (velocity / 1000) * rate / (1 - rate)
    }

    /// Which page a release lands on, relative to the settled page: -1, 0 or +1 (never more than one per swipe).
    /// `offset` is how far the content has moved toward the next page (pt), `velocity` the same axis in pt/s.
    /// A flick commits in its own direction, but only away from where the finger already is: dragging 60% toward the
    /// next page and flicking back snaps back rather than jumping to the previous page (§2, rule 4).
    static func pageDelta(offset: CGFloat, velocity: CGFloat, pageLength: CGFloat) -> Int {
        guard pageLength > 0 else { return 0 }
        let p = offset / pageLength
        let raw: CGFloat
        if velocity >= PagerPhysics.flickVelocity { raw = p > 0 ? 1 : 0 }
        else if velocity <= -PagerPhysics.flickVelocity { raw = p < 0 ? -1 : 0 }
        else { raw = ((offset + project(velocity)) / pageLength).rounded() }
        return Int(max(-1, min(1, raw)))
    }

    /// Apple's rubber band: `x` raw overscroll (pt, signed), `d` the viewport length on that axis.
    static func rubberBand(_ x: CGFloat, dimension d: CGFloat, c: CGFloat = PagerPhysics.rubberBand) -> CGFloat {
        guard d > 0 else { return 0 }
        let a = abs(x)
        return (x < 0 ? -1 : 1) * (1 - 1 / (a * c / d + 1)) * d
    }

    /// The raw overscroll that rubber-bands to `b`, so grabbing a bouncing edge does not jump.
    static func rubberBandInverse(_ b: CGFloat, dimension d: CGFloat, c: CGFloat = PagerPhysics.rubberBand) -> CGFloat {
        let a = min(abs(b), d * 0.999)
        return (b < 0 ? -1 : 1) * a * d / (c * (d - a))
    }

    /// A finger-driven raw offset, rubber-banded past the pages that exist.
    static func constrain(_ raw: CGFloat, hasPrev: Bool, hasNext: Bool, pageLength: CGFloat) -> CGFloat {
        let lo: CGFloat = hasPrev ? -pageLength : 0, hi: CGFloat = hasNext ? pageLength : 0
        if raw > hi { return hi + rubberBand(raw - hi, dimension: pageLength) }
        if raw < lo { return lo + rubberBand(raw - lo, dimension: pageLength) }
        return raw
    }

    /// Inverse of `constrain`, for resuming a drag from a displayed offset.
    static func unconstrain(_ shown: CGFloat, hasPrev: Bool, hasNext: Bool, pageLength: CGFloat) -> CGFloat {
        let lo: CGFloat = hasPrev ? -pageLength : 0, hi: CGFloat = hasNext ? pageLength : 0
        if shown > hi { return hi + rubberBandInverse(shown - hi, dimension: pageLength) }
        if shown < lo { return lo + rubberBandInverse(shown - lo, dimension: pageLength) }
        return shown
    }

    /// Axis for a drag that has just begun; diagonals are biased vertical (§5).
    static func lockAxis(translation t: CGPoint, velocity v: CGPoint) -> Axis {
        let d = abs(t.x) + abs(t.y) > 2 ? t : v
        return abs(d.x) > abs(d.y) * PagerPhysics.horizontalBias ? .horizontal : .vertical
    }

    /// Visible fraction of the page `k` pages from the settled one when the content has moved `p` pages.
    static func visibleFraction(page k: Int, offsetPages p: CGFloat) -> CGFloat {
        max(0, min(1, 1 - abs(CGFloat(k) - p)))
    }

    /// Which page plays (-1, 0, +1): a neighbour as soon as ≥ 25% of it shows, otherwise the settled page.
    /// Relative to the settled page, so reversing a drag hands back at the same 25% line with no dead zone and no
    /// flip-flop at 50% (avfoundation-playback §3.1, the symmetric variant).
    static func playingPage(offsetPages p: CGFloat, hasPrev: Bool, hasNext: Bool) -> Int {
        let eps: CGFloat = 1e-9
        if hasNext, visibleFraction(page: 1, offsetPages: p) >= PagerPhysics.handoffFraction - eps { return 1 }
        if hasPrev, visibleFraction(page: -1, offsetPages: p) >= PagerPhysics.handoffFraction - eps { return -1 }
        return 0
    }

    /// "-m:ss" remaining. Rounded up, so it reads -0:01 until the last frame and -0:00 at the end.
    static func remaining(current: Double, duration: Double) -> String {
        guard duration.isFinite, current.isFinite, duration > 0 else { return "-0:00" }
        let s = Int(max(0, duration - current).rounded(.up))
        return String(format: "-%d:%02d", s / 60, s % 60)
    }
}

/// Analytic critically damped spring (ζ = 1) toward `target`, carrying the release velocity.
/// Deviation from reels-physics §3 (UIViewPropertyAnimator + UISpringTimingParameters): the pager needs the offset on
/// every frame to run the 25% handoff during the settle, and a closed-form spring stepped by a 120 Hz CADisplayLink
/// gives that directly, with interruption reduced to "stop the link; the value is wherever it was".
struct CriticalSpring {
    var from: CGFloat
    var target: CGFloat
    var velocity: CGFloat
    var omega: CGFloat

    init(from: CGFloat, target: CGFloat, velocity: CGFloat, response: Double) {
        self.from = from; self.target = target
        omega = 2 * .pi / CGFloat(response)
        // A critically damped spring overshoots once if it starts faster than ω·distance toward the target, which would
        // flash a sliver of the page beyond. Cap it there (the research's unit-velocity clamp, ±20, is the same idea).
        let x0 = from - target, cap = omega * abs(x0)
        let toward = -velocity * (x0 < 0 ? -1 : 1)          // speed toward the target
        self.velocity = toward > cap ? -cap * (x0 < 0 ? -1 : 1) : velocity
    }

    func value(at t: CGFloat) -> CGFloat {
        let x0 = from - target
        return target + (x0 + (velocity + omega * x0) * t) * exp(-omega * t)
    }

    func speed(at t: CGFloat) -> CGFloat {
        let x0 = from - target
        return (velocity - omega * (velocity + omega * x0) * t) * exp(-omega * t)
    }

    func isSettled(at t: CGFloat) -> Bool { abs(value(at: t) - target) < 0.5 && abs(speed(at: t)) < 20 }
}
