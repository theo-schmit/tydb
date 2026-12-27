import XCTest

/// Real touches on the native feed, with the bundled fixture videos (no network). State comes from the engine's hidden
/// debug label, so these check what actually plays rather than what the controls claim.
@MainActor
final class NativeEngineUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-tydbFixtures", "1", "-tydbFeed", "native", "-tydbChrome", ProcessInfo.processInfo.environment["TYDB_CHROME"] ?? "native", "-tydbSharerNameAsked", "1"]
        app.launch()
        wait("the first video plays by itself, with sound") { $0["active"] == "fmain-0" && $0["playing"] == "1" && $0["muted"] == "0" }
    }

    private var state: [String: String] {
        let s = app.staticTexts["engineDebug"].firstMatch.label
        return Dictionary(s.split(separator: " ").compactMap { p in
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }, uniquingKeysWith: { $1 })
    }

    private func wait(_ what: String, timeout: Double = 20, _ ok: ([String: String]) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        var s = [String: String]()
        repeat { s = state; if ok(s) { XCTAssertEqual(s["max"], "1", "two videos played at once: \(what)"); return }; usleep(50_000) } while Date() < end
        XCTFail("\(what): \(s)")
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
    private func swipe(_ dx: CGFloat, _ dy: CGFloat) {
        at(0.5, 0.4).press(forDuration: 0.01, thenDragTo: at(0.5 + dx, 0.4 + dy), withVelocity: .fast, thenHoldForDuration: 0)
    }

    func testSwipesInAllDirectionsNormalAndImmersive() {
        for immersive in ["0", "1"] {
            if immersive == "1" { at(0.5, 0.4).press(forDuration: 0.7) }
            wait("hold opens immersive, and does not pause") { $0["immersive"] == immersive && $0["paused"] == "0" }
            let i = Int(state["index"]!)!
            swipe(0, -0.3)
            wait("up swipe → next") { $0["index"] == "\(i + 1)" && $0["playing"] == "1" }
            let branchStart = immersive == "0" ? 0 : 1
            swipe(-0.4, 0)
            wait("left swipe → related") { $0["depth"] == "1" && $0["index"] == "\(branchStart)" && $0["playing"] == "1" }
            swipe(0, -0.3)
            wait("next in the side lane") { $0["depth"] == "1" && $0["index"] == "\(branchStart + 1)" && $0["playing"] == "1" }
            swipe(0.4, 0)
            wait("right swipe → back where we were") { $0["depth"] == "0" && $0["index"] == "\(i + 1)" && $0["playing"] == "1" }
            swipe(0, 0.3)
            wait("down swipe → previous") { $0["index"] == "\(i)" && $0["playing"] == "1" }
            XCTAssertEqual(state["immersive"], immersive)
        }
        app.buttons["engineFullscreen"].firstMatch.tap()
        wait("the button leaves immersive") { $0["immersive"] == "0" }
    }

    func testTapPausesAndDoubleTapSkips() {
        at(0.5, 0.4).tap()
        wait("tap pauses") { $0["paused"] == "1" && $0["playing"] == "0" }
        XCTAssertTrue(app.images["enginePauseIcon"].firstMatch.exists)
        let t = Double(state["t"]!)!
        at(0.85, 0.4).doubleTap()
        wait("double-tap right skips 5 s and stays paused") { abs(Double($0["t"]!)! - (t + 5)) < 0.3 && $0["paused"] == "1" }
        at(0.15, 0.4).doubleTap()
        wait("double-tap left goes back 5 s") { abs(Double($0["t"]!)! - t) < 0.3 && $0["paused"] == "1" }
        at(0.5, 0.4).tap()
        wait("tap plays") { $0["paused"] == "0" && $0["playing"] == "1" }
    }

    func testMuteCarriesToEveryVideo() {
        app.buttons["engineMute"].firstMatch.tap()
        wait("muted") { $0["muted"] == "1" && $0["mutedPlayers"] == "6/6" }
        swipe(0, -0.3)
        wait("next one is muted too") { $0["index"] == "1" && $0["mutedPlayers"] == "6/6" && $0["playing"] == "1" }
        swipe(-0.4, 0)
        wait("and the side one") { $0["depth"] == "1" && $0["mutedPlayers"] == "6/6" && $0["playing"] == "1" }
        let mute = app.buttons.matching(identifier: "engineMute").allElementsBoundByIndex.first { $0.isHittable }
        mute?.tap()
        wait("unmuting one unmutes all") { $0["muted"] == "0" && $0["mutedPlayers"] == "0/6" }
    }

    func testProgressBarTapAndScrub() {
        for immersive in ["0", "1"] {
            if immersive == "1" { at(0.5, 0.4).press(forDuration: 0.7); wait("immersive") { $0["immersive"] == "1" } }
            if state["paused"] == "0" { at(0.5, 0.4).tap() }
            wait("paused") { $0["paused"] == "1" }
            let bar = app.descendants(matching: .any).matching(identifier: "engineProgress").allElementsBoundByIndex.first { $0.isHittable }!
            func p(_ x: CGFloat) -> XCUICoordinate { bar.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)) }
            p(0.5).tap()
            wait("tap seeks to the middle") { abs(Double($0["t"]!)! / Double($0["d"]!)! - 0.5) < 0.06 }
            p(0.5).press(forDuration: 0.05, thenDragTo: p(0.8))
            wait("scrub ends at 80%, exactly, without turning the page") {
                abs(Double($0["t"]!)! / Double($0["d"]!)! - 0.8) < 0.08 && $0["tol"] == "0" && $0["index"] == "0" && $0["depth"] == "0"
            }
        }
    }
}
