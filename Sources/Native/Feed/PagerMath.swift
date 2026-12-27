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
    static let horizontalResponse: Double = 0.34
    /// Apple's UIScrollView rubber-band constant (§4).
    static let rubberBand: CGFloat = 0.55
    /// Horizontal wins only when |dx| > |dy| * 1.25: diagonals go vertical (§5).
    static let horizontalBias: CGFloat = 1.25
    /// A page starts playing the moment this much of it is visible (avfoundation-playback §3.1).
    static let handoffFraction: CGFloat = 0.25
    /// A second tap on the same side this soon after the first is a double tap.
    static let doubleTapWindow: Double = 0.28
    /// A page still moving on one axis gives way to a swipe this much more along the other.
    static let turnBias: CGFloat = 2
    /// Double-tap skip. ±5 s, not YouTube's 10: tyDB clips run 5–60 s, so 10 s would skip most of a meme.
    static let skipSeconds: Double = 5
}

enum Axis: Equatable, Sendable {
    case vertical, horizontal
    var other: Axis { self == .vertical ? .horizontal : .vertical }
}

enum PagerMath {
    /// WWDC18 "Designing Fluid Interfaces" projection: distance travelled from `velocity` (pt/s) until rest.
    static func project(_ velocity: CGFloat, rate: CGFloat = PagerPhysics.deceleration) -> CGFloat {
        (velocity / 1000) * rate / (1 - rate)
    }

    /// Which page a release lands on, relative to the settled page: -1, 0 or +1.
    /// `offset` is how far the content has moved toward the next page (pt), `velocity` the same axis in pt/s, `start`
    /// where the finger took hold: 0, or short of the settled page when it caught one still sliding in.
    /// A flick commits in its own direction, but only away from where the finger already is: dragging 60% toward the
    /// next page and flicking back snaps back rather than jumping to the previous page (§2, rule 4). From a page still
    /// sliding in, a flick onward always goes one further: that is what makes fast swipes add up.
    static func pageDelta(offset: CGFloat, velocity: CGFloat, pageLength: CGFloat, start: CGFloat = 0) -> Int {
        guard pageLength > 0 else { return 0 }
        if start > 0 { return -pageDelta(offset: -offset, velocity: -velocity, pageLength: pageLength, start: -start) }
        if velocity >= PagerPhysics.flickVelocity { return offset >= start ? 1 : 0 }
        if velocity <= -PagerPhysics.flickVelocity { return offset <= 0 ? -1 : 0 }
        // Slow: the nearest page, except that moving onward from a caught page counts from where it was caught.
        let onward = start < 0 && offset >= start
        let page = (((onward ? offset - start : offset) + project(velocity)) / pageLength).rounded()
        return Int(max(onward ? 0 : -1, min(1, page)))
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

    /// How much of a media rect (page coordinates) shows when its page is moved by `shift` in `viewport`.
    static func visibleFraction(of media: CGRect, shiftedBy shift: CGPoint, in viewport: CGSize) -> CGFloat {
        guard media.width > 0, media.height > 0 else { return 0 }
        let seen = media.offsetBy(dx: shift.x, dy: shift.y).intersection(CGRect(origin: .zero, size: viewport))
        return seen.isNull ? 0 : (seen.width * seen.height) / (media.width * media.height)
    }

    /// Which video plays, given how much of each candidate shows now and showed at the last evaluation.
    /// A video takes over the moment it rises through 25%, whichever way the finger is going; one already playing keeps
    /// playing until that happens or it drops under 25% itself. Edge-triggered rather than a fixed offset, so reversing
    /// a drag hands back at the same line, and catching a page mid-settle does not restart the one leaving.
    static func playing(active: String?, last: [String: CGFloat], now: [String: CGFloat]) -> String? {
        let line = PagerPhysics.handoffFraction - 1e-6
        func most(_ d: [String: CGFloat]) -> String? { d.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
        if let entered = most(now.filter { $0.key != active && $0.value >= line && (last[$0.key] ?? 0) < line }) { return entered }
        if let active, let v = now[active], v >= line { return active }
        return most(now.filter { $0.value > 0 }) ?? active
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

/// Immersive mode's zoom: how much larger the media is drawn, and how far its centre is from the page's.
struct Zoom: Equatable {
    var scale: CGFloat = 1
    var offset: CGPoint = .zero

    static let identity = Zoom()
    static let most: CGFloat = 4
    /// Let go below this and it goes back to 1.
    static let snap: CGFloat = 1.05
    /// How the scale gives past its limits: the exponent of a power curve, so it is easily undone.
    static let give: CGFloat = 0.35

    init(scale: CGFloat = 1, offset: CGPoint = .zero) { self.scale = scale; self.offset = offset }
    /// As a view was last drawn.
    init(_ t: CGAffineTransform) { scale = t.a; offset = CGPoint(x: t.tx, y: t.ty) }

    var transform: CGAffineTransform { CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: scale, y: scale) }

    /// The fingers' scale → the shown one: past 1x and 4x it follows less and less.
    static func banded(_ raw: CGFloat) -> CGFloat {
        raw > most ? most * pow(raw / most, give) : raw < 1 ? pow(max(raw, 0.01), give) : raw
    }
    static func unbanded(_ shown: CGFloat) -> CGFloat {
        shown > most ? most * pow(shown / most, 1 / give) : shown < 1 ? pow(shown, 1 / give) : shown
    }

    /// Pinched from here: what was under `start` (from the page's centre) is under `now`, at `factor` times the size.
    func pinched(by factor: CGFloat, from start: CGPoint, to now: CGPoint) -> Zoom {
        let z = Self.banded(Self.unbanded(scale) * factor), k = z / scale
        return Zoom(scale: z, offset: CGPoint(x: now.x - (start.x - offset.x) * k, y: now.y - (start.y - offset.y) * k))
    }

    /// How far the centre can go before an edge of the media comes inside the page's; 0 where it is smaller than the page.
    func reach(_ media: CGSize, in page: CGSize) -> CGPoint {
        CGPoint(x: max(0, (media.width * scale - page.width) / 2), y: max(0, (media.height * scale - page.height) / 2))
    }

    /// Dragged by `d`, giving like a scroll view's edge past the media's own.
    func panned(by d: CGPoint, media: CGSize, page: CGSize) -> Zoom {
        let r = reach(media, in: page)
        func give(_ v: CGFloat, _ most: CGFloat, _ length: CGFloat) -> CGFloat {
            abs(v) <= most ? v : (v < 0 ? -1 : 1) * (most + PagerMath.rubberBand(abs(v) - most, dimension: length))
        }
        return Zoom(scale: scale, offset: CGPoint(x: give(offset.x + d.x, r.x, page.width), y: give(offset.y + d.y, r.y, page.height)))
    }

    /// Where it comes to rest when let go: between 1x and 4x around `focus`, with no empty band the page need not show.
    func settled(around focus: CGPoint = .zero, media: CGSize, page: CGSize) -> Zoom {
        guard scale >= Self.snap else { return .identity }
        var z = self
        if scale > Self.most { z = Zoom(scale: Self.most, offset: CGPoint(x: focus.x - (focus.x - offset.x) * Self.most / scale, y: focus.y - (focus.y - offset.y) * Self.most / scale)) }
        let r = z.reach(media, in: page)
        return Zoom(scale: z.scale, offset: CGPoint(x: max(-r.x, min(r.x, z.offset.x)), y: max(-r.y, min(r.y, z.offset.y))))
    }
}
