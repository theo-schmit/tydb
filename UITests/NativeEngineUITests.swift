import XCTest

/// Real touches on the native feed, with the bundled fixture videos (no network). State comes from the engine's hidden
/// debug label, so these check what actually plays rather than what the controls claim.
@MainActor
final class NativeEngineUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-tydbFixtures", "1", "-tydbFeed", "native", "-tydbSharerNameAsked", "1"]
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
        at(0.5, 0.4).tap(); wait("paused, so the controls stay") { $0["controls"] == "1" }
        app.buttons.matching(identifier: "engineFullscreen").allElementsBoundByIndex.first { $0.isHittable }!.tap()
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
        at(0.5, 0.4).tap(); wait("paused, so the controls stay") { $0["controls"] == "1" }
        app.buttons["engineMute"].firstMatch.tap()
        at(0.5, 0.4).tap()
        wait("muted") { $0["muted"] == "1" && $0["mutedPlayers"] == "6/6" }
        swipe(0, -0.3)
        wait("next one is muted too") { $0["index"] == "1" && $0["mutedPlayers"] == "6/6" && $0["playing"] == "1" }
        swipe(-0.4, 0)
        wait("and the side one") { $0["depth"] == "1" && $0["mutedPlayers"] == "6/6" && $0["playing"] == "1" }
        at(0.5, 0.4).tap(); wait("paused again") { $0["controls"] == "1" }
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

    /// Real coordinate taps on header and overlay controls on the integrated NativeRoot + PagerViewController
    /// (not the isolated preview harness) in the Faithful UI.
    func testHeaderAndOverlayTaps() {
        func tapReal(_ el: XCUIElement, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(el.waitForExistence(timeout: 8), "missing \(label)", file: file, line: line)
            el.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        func waitGone(_ el: XCUIElement, timeout: Double = 5) {
            let p = NSPredicate(format: "exists == false")
            expectation(for: p, evaluatedWith: el)
            waitForExpectations(timeout: timeout)
        }

        // 1. Header: topics/splash button -> opens start screen -> dismiss
        tapReal(app.buttons["chrome.topics"].firstMatch, "chrome.topics")
        XCTAssertTrue(app.staticTexts["chrome.wordmark"].firstMatch.waitForExistence(timeout: 5), "splash wordmark did not appear")
        tapReal(app.buttons["chrome.splashDown"].firstMatch, "chrome.splashDown")
        XCTAssertTrue(app.buttons["chrome.search"].firstMatch.waitForExistence(timeout: 5))

        // 2. Header: search button -> opens search field -> close
        tapReal(app.buttons["chrome.search"].firstMatch, "chrome.search")
        XCTAssertTrue(app.textFields["chrome.searchField"].firstMatch.waitForExistence(timeout: 5), "searchField did not open")
        tapReal(app.buttons["chrome.search"].firstMatch, "chrome.search close")

        // 3. Header: topic pill opens side lane; random pill clears anchor; swipe right returns to main
        tapReal(app.buttons["chrome.topic"].firstMatch, "chrome.topic")
        wait("topic pill opened side lane") { $0["depth"] == "1" }
        XCTAssertTrue(app.staticTexts["chrome.anchorLabel"].firstMatch.waitForExistence(timeout: 5), "anchorLabel did not appear in side lane")
        tapReal(app.buttons["chrome.random"].firstMatch, "chrome.random")
        waitGone(app.staticTexts["chrome.anchorLabel"].firstMatch)
        swipe(0.4, 0)
        wait("swiped back to main") { $0["depth"] == "0" }

        // 4. Header: menu button -> opens MenuSheet (without removed Design picker) -> Done
        tapReal(app.buttons["chrome.menu"].firstMatch, "chrome.menu")
        tapReal(app.buttons["Settings"].firstMatch, "Settings")
        let doneBtn = app.buttons["closeQueueButton"].firstMatch
        XCTAssertTrue(doneBtn.waitForExistence(timeout: 5), "MenuSheet did not open from header menu button")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "chromeStylePicker").firstMatch.exists, "Design picker should be removed")
        doneBtn.tap()
        waitGone(doneBtn)

        // 5. Item overlay: copy link + title tap work through PassthroughView
        tapReal(app.buttons["chrome.copyLink"].firstMatch, "chrome.copyLink")
        tapReal(app.staticTexts["chrome.title"].firstMatch, "chrome.title")
    }
}
