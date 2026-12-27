import XCTest

/// Real-touch tests for the Swift v1 feel & polish items:
/// spam scroll, auto-hiding player controls, zero-wait pause/play lag, double-tap skip + hint,
/// start screen above the feed, native menu / grid / autoplay, and 0 pt header shift on lane change.
@MainActor
final class NativeFeelUITests: NativeUITestCase {
    override var shotsDir: String { ProcessInfo.processInfo.environment["TYDB_SHOTS"] ?? "/tmp/tydb-neon" }

    // MARK: 1. Spam scroll

    func testSpamScrollNormalImmersiveAndSideLane() {
        launchNative()
        let burst = 7
        let fast = XCUIGestureVelocity(2800)

        // Normal mode: 7 rapid swipes land exactly +7 on, with mid-settle catches >= 1 and max = 1.
        let catches0 = Int(state["catches"] ?? "0") ?? 0
        for _ in 0..<burst {
            swipe(0, -0.25, velocity: fast)
        }
        wait("normal spam scroll lands exactly +\(burst) on") {
            $0["depth"] == "0" && $0["index"] == "\(burst)" && $0["playing"] == "1"
        }
        let catches1 = Int(state["catches"] ?? "0") ?? 0
        XCTAssertGreaterThanOrEqual(catches1 - catches0, 1, "expected at least one mid-settle catch in normal mode (catches=\(catches1))")

        // Immersive mode: 6 rapid swipes land exactly +6 on (index 13 is a video: 13 % 5 == 3).
        at(0.5, 0.4).press(forDuration: 0.6)
        wait("entered immersive") { $0["immersive"] == "1" && $0["paused"] == "0" }
        let immBurst = 6
        for _ in 0..<immBurst {
            swipe(0, -0.25, velocity: fast)
        }
        wait("immersive spam scroll lands exactly +\(immBurst) on") {
            $0["immersive"] == "1" && $0["depth"] == "0" && $0["index"] == "\(burst + immBurst)" && $0["playing"] == "1"
        }
        let catches2 = Int(state["catches"] ?? "0") ?? 0
        XCTAssertGreaterThanOrEqual(catches2 - catches1, 1, "expected at least one mid-settle catch in immersive mode (catches=\(catches2))")

        // Side lane: exit immersive, open topic lane, 6 rapid swipes land exactly +6 on (index 6 is a video).
        at(0.5, 0.4).press(forDuration: 0.6)
        wait("exited immersive") { $0["immersive"] == "0" }
        tap("chrome.topic")
        wait("entered side lane") { $0["depth"] == "1" && $0["index"] == "0" && $0["playing"] == "1" }
        let catchesBeforeSide = Int(state["catches"] ?? "0") ?? 0
        let sideBurst = 6
        for _ in 0..<sideBurst {
            swipe(0, -0.25, velocity: fast)
        }
        wait("side lane spam scroll lands exactly +\(sideBurst) on") {
            $0["depth"] == "1" && $0["index"] == "\(sideBurst)" && $0["playing"] == "1"
        }
        let catches3 = Int(state["catches"] ?? "0") ?? 0
        XCTAssertGreaterThanOrEqual(catches3 - catchesBeforeSide, 1, "expected at least one mid-settle catch in side lane (catches=\(catches3))")
    }

    // MARK: 2. Auto-hiding player controls

    func testPlayerControlsAutoHideAndReveal() {
        launchNative()
        let controlIDs = ["engineMute", "engineFullscreen", "engineProgress", "engineRemaining"]

        // Hidden at launch.
        XCTAssertEqual(state["controls"], "0", "controls must be hidden at launch")
        for id in controlIDs {
            XCTAssertFalse(isControlVisible(id), "\(id) should be hidden at launch")
        }

        // Hidden on arrival at next page.
        swipe(0, -0.3)
        wait("arrived at page 1 with controls hidden") { $0["index"] == "1" && $0["playing"] == "1" && $0["controls"] == "0" }
        for id in controlIDs {
            XCTAssertFalse(isControlVisible(id), "\(id) should be hidden on arrival")
        }

        // Bottom 54 pt strip tap reveals without pausing, then fades within 2 s.
        revealControls(immersive: false)
        XCTAssertEqual(state["paused"], "0", "strip tap must not pause")
        XCTAssertEqual(state["playing"], "1", "strip tap must keep playing")
        XCTAssertTrue(isControlVisible("engineMute"), "engineMute should be visible after strip tap")
        XCTAssertTrue(isControlVisible("engineFullscreen"), "engineFullscreen should be visible after strip tap")
        wait("controls auto-hide within 2 s", timeout: 2.2) { $0["controls"] == "0" }

        // Pausing shows controls and they STAY while paused.
        mediaCenter(immersive: false).tap()
        wait("pause reveals controls") { $0["paused"] == "1" && $0["controls"] == "1" }
        usleep(2_000_000)
        XCTAssertEqual(state["controls"], "1", "controls must stay shown while paused")
        XCTAssertEqual(state["paused"], "1")

        // Resuming clears them after ~0.5 s.
        mediaCenter(immersive: false).tap()
        wait("resumed") { $0["paused"] == "0" && $0["playing"] == "1" }
        wait("controls clear after resume", timeout: 1.8) { $0["controls"] == "0" }

        // Immersive mode: hidden on entry, strip tap reveals without pausing, fades within 2 s, hidden on arrival.
        mediaCenter(immersive: false).press(forDuration: 0.6)
        wait("immersive with controls hidden") { $0["immersive"] == "1" && $0["controls"] == "0" && $0["playing"] == "1" }
        usleep(300_000)
        shot("immersive-clean")
        revealControls(immersive: true)
        XCTAssertEqual(state["paused"], "0", "immersive strip tap must not pause")
        wait("immersive controls auto-hide within 2 s", timeout: 2.2) { $0["controls"] == "0" }

        swipe(0, -0.3)
        wait("immersive arrival has controls hidden") { $0["index"] == "2" && $0["immersive"] == "1" && $0["controls"] == "0" }

        // Exit immersive and advance to image page (index 4): any tap reveals ONLY fullscreen.
        at(0.5, 0.4).press(forDuration: 0.6)
        wait("exited immersive") { $0["immersive"] == "0" }
        for i in 3...4 {
            swipe(0, -0.3)
            wait("to page \(i)") { $0["index"] == "\(i)" }
        }
        wait("image page arrived with controls hidden") { $0["active"] == "fmain-4" && $0["playing"] == "0" && $0["controls"] == "0" }
        XCTAssertFalse(isControlVisible("engineFullscreen"), "fullscreen button should be hidden on image arrival")
        mediaCenter(immersive: false).tap()
        _ = find("engineFullscreen", timeout: 4)     // seen is enough: it is already on its way out again
        XCTAssertFalse(isControlVisible("engineMute"), "mute must stay hidden on image")
        XCTAssertFalse(isControlVisible("engineProgress"), "progress must stay hidden on image")
        XCTAssertFalse(isControlVisible("engineRemaining"), "remaining must stay hidden on image")
        // Wait for fullscreen button to auto-hide within 2 s (note: engineDebug `controls=` does not tick on images).
        let fadeDeadline = Date().addingTimeInterval(2.5)
        while isControlVisible("engineFullscreen") && Date() < fadeDeadline { usleep(100_000) }
        XCTAssertFalse(isControlVisible("engineFullscreen"), "image fullscreen button should fade within 2 s")
    }

    // MARK: 3. Pause and play lag < 50 ms across all thirds

    func testPauseAndPlayLagAcrossThirds() {
        launchNative()
        for x in [0.5, 0.15, 0.85] as [CGFloat] {
            at(x, 0.4).tap()
            wait("tap at x=\(x) pauses") { $0["paused"] == "1" && $0["playing"] == "0" }
            let pauseLag = Int(state["lag"] ?? "999") ?? 999
            XCTAssertLessThan(pauseLag, 50, "pause lag at x=\(x) was \(pauseLag) ms (>= 50 ms)")

            usleep(400_000) // past doubleTapWindow (0.28 s) so the play tap is not a double-tap skip

            at(x, 0.4).tap()
            wait("tap at x=\(x) plays") { $0["paused"] == "0" && $0["playing"] == "1" }
            let playLag = Int(state["lag"] ?? "999") ?? 999
            XCTAssertLessThan(playLag, 50, "play lag at x=\(x) was \(playLag) ms (>= 50 ms)")

            usleep(400_000)
        }
    }

    // MARK: 4. Double-tap skip 5 s + hint + controls stay hidden

    func testDoubleTapSkipDeltaHintAndControlsStayHidden() {
        launchNative()
        // Wait briefly so t > 0.3 and controls are confirmed hidden.
        wait("playing cleanly") { (Double($0["t"] ?? "0") ?? 0) >= 0.3 && $0["controls"] == "0" && $0["playing"] == "1" }

        let d = Double(state["d"] ?? "10") ?? 10
        let t0 = Double(state["t"] ?? "0") ?? 0
        let startFwd = Date()
        at(0.85, 0.4).doubleTap()
        let hint = app.staticTexts["engineSkipHint"].firstMatch
        let sawFwd = hint.exists
        let hintLabelFwd = sawFwd ? hint.label : ""
        if sawFwd { shot("skip-hint") }
        let s1 = state
        XCTAssertTrue(sawFwd, "expected +5s skip hint after right double-tap (elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startFwd)))s)")
        XCTAssertEqual(hintLabelFwd, "+5s")
        XCTAssertEqual(s1["controls"], "0", "controls must stay hidden on double-tap skip")
        XCTAssertEqual(s1["paused"], "0", "play state must be preserved on double-tap skip")
        XCTAssertEqual(s1["playing"], "1")

        let t1 = Double(s1["t"] ?? "0") ?? 0
        let elapsedFwd = Date().timeIntervalSince(startFwd)
        let expectedFwd = min(d, t0 + 5.0 + elapsedFwd)
        XCTAssertEqual(t1, expectedFwd, accuracy: 1.2, "forward skip delta wrong: t0=\(t0) t1=\(t1) elapsed=\(elapsedFwd) d=\(d)")

        // Hint fades away within ~0.8 s.
        XCTAssertTrue(hint.waitForNonExistence(timeout: 1.5), "skip hint should fade out")

        // Double-tap left third skips back 5 s.
        let t2 = Double(state["t"] ?? "0") ?? 0
        let startBack = Date()
        at(0.15, 0.4).doubleTap()
        let sawBack = hint.exists
        let hintLabelBack = sawBack ? hint.label : ""
        let s3 = state
        XCTAssertTrue(sawBack, "expected -5s skip hint after left double-tap (elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startBack)))s)")
        XCTAssertEqual(hintLabelBack, "-5s")
        XCTAssertEqual(s3["controls"], "0", "controls must stay hidden on backward skip")
        XCTAssertEqual(s3["paused"], "0")
        XCTAssertEqual(s3["playing"], "1")

        let t3 = Double(s3["t"] ?? "0") ?? 0
        let elapsedBack = Date().timeIntervalSince(startBack)
        let expectedBack = max(0, t2 - 5.0) + elapsedBack
        XCTAssertEqual(t3, expectedBack, accuracy: 1.2, "backward skip delta wrong: t2=\(t2) t3=\(t3) elapsed=\(elapsedBack)")
        XCTAssertTrue(hint.waitForNonExistence(timeout: 1.5), "-5s skip hint should fade out")
    }

    // MARK: 5. Start screen both ways + search

    func testStartScreenBothWaysAndSearch() {
        launchNative()
        // Move to second meme so we verify returning to the same meme via swipe up.
        swipe(0, -0.3)
        wait("on second meme") { $0["active"] == "fmain-1" && $0["playing"] == "1" }

        // Way 1: header logo button (chrome.topics) scrolls up to start screen.
        tap("chrome.topics")
        wait("start screen via button") { $0["active"] == "start" && $0["playing"] == "0" }
        _ = find("chrome.wordmark")
        usleep(300_000)
        shot("start-screen")

        // Swipe up (finger moving up) returns to the SAME meme (fmain-1).
        swipe(0, -0.35)
        wait("swipe up returns to same meme") { $0["active"] == "fmain-1" && $0["playing"] == "1" }
        XCTAssertFalse(onScreen("chrome.wordmark"), "wordmark should be off-screen after leaving start")

        // Go back to first meme (fmain-0), then swipe down (finger moving down) to reach start screen.
        swipe(0, 0.3)
        wait("back to first meme") { $0["active"] == "fmain-0" && $0["playing"] == "1" }
        swipe(0, 0.35)
        wait("swipe down from first meme reaches start screen") { $0["active"] == "start" && $0["playing"] == "0" }
        _ = find("chrome.wordmark")

        // chrome.splashDown also returns to fmain-0.
        tap("chrome.splashDown")
        wait("splashDown returns to first meme") { $0["active"] == "fmain-0" && $0["playing"] == "1" }
        XCTAssertFalse(onScreen("chrome.wordmark"))

        // Searching from start screen opens a new feed.
        swipe(0, 0.35)
        wait("back on start screen") { $0["active"] == "start" && $0["playing"] == "0" }
        tap("chrome.splashSearch")
        app.typeText("cats\n")
        wait("search from start opens new feed") {
            ($0["active"] ?? "").hasPrefix("fsearch") && $0["anchor"] == "cats" && $0["playing"] == "1"
        }
    }

    // MARK: 6. Native Menu, Grid View, and Autoplay

    func testMenuGridAndAutoplay() {
        launchNative()

        // Open native menu and verify all three items.
        tap("chrome.menu")
        let autoplayBtn = app.buttons["Autoplay"].firstMatch
        let gridBtn = app.buttons["Grid View"].firstMatch
        let settingsBtn = app.buttons["Settings"].firstMatch
        XCTAssertTrue(autoplayBtn.waitForExistence(timeout: 5), "Autoplay menu item missing")
        XCTAssertTrue(gridBtn.exists, "Grid View menu item missing")
        XCTAssertTrue(settingsBtn.exists, "Settings menu item missing")
        usleep(300_000)
        shot("menu-open")

        // Open Grid View.
        gridBtn.tap()
        wait("grid view opened") { $0["grid"] == "1" && $0["playing"] == "0" }
        _ = find("feedGrid")
        _ = find("grid.tile.fmain-0")
        let tile2 = find("grid.tile.fmain-2")
        usleep(400_000)
        shot("grid")

        // Pick a tile -> closes grid and jumps to that item.
        tile2.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        wait("grid pick jumped to fmain-2") { $0["grid"] == "0" && $0["active"] == "fmain-2" && $0["playing"] == "1" }

        // Settings opens the MenuSheet.
        openMenuItem("Settings")
        let closeBtn = find("closeQueueButton")
        closeBtn.tap()
        gone("closeQueueButton")

        // Autoplay: enable via menu, verify it advances to fmain-3, then turn it back off.
        var autoplayEnabled = false
        defer {
            if autoplayEnabled {
                openMenuItem("Autoplay")
                usleep(300_000)
            }
        }
        openMenuItem("Autoplay")
        autoplayEnabled = true
        wait("autoplay advances to next fixture", timeout: 25) { $0["active"] == "fmain-3" && $0["index"] == "3" && $0["playing"] == "1" }
        openMenuItem("Autoplay")
        autoplayEnabled = false
    }

    // MARK: 7. Header 0 pt minY shift entering and leaving a lane

    func testHeaderZeroShiftEnteringAndLeavingLane() {
        launchNative()
        let topicsY0 = find("chrome.topics").frame.minY
        let searchY0 = find("chrome.search").frame.minY
        let menuY0 = find("chrome.menu").frame.minY
        let captionY0 = find("chrome.caption").frame.minY

        // Enter topic lane.
        tap("chrome.topic")
        wait("entered topic lane") { $0["depth"] == "1" && $0["playing"] == "1" }
        let anchorFrame = find("chrome.anchorLabel").frame
        usleep(450_000) // allow 0.22 s placement animation to settle (and avoid whole-second white flash)
        shot("lane-title")

        let topicsY1 = find("chrome.topics").frame.minY
        let searchY1 = find("chrome.search").frame.minY
        let menuY1 = find("chrome.menu").frame.minY
        let captionY1 = find("chrome.caption").frame.minY

        XCTAssertEqual(topicsY1, topicsY0, accuracy: 0.5, "chrome.topics shifted on entering lane: \(topicsY0) -> \(topicsY1)")
        XCTAssertEqual(searchY1, searchY0, accuracy: 0.5, "chrome.search shifted on entering lane: \(searchY0) -> \(searchY1)")
        XCTAssertEqual(menuY1, menuY0, accuracy: 0.5, "chrome.menu shifted on entering lane: \(menuY0) -> \(menuY1)")
        XCTAssertGreaterThanOrEqual(anchorFrame.minY, find("chrome.topics").frame.maxY - 1, "anchorLabel should sit below header row")
        XCTAssertGreaterThan(captionY1, captionY0 + 8, "media/caption should move down for anchorLabel: \(captionY0) -> \(captionY1)")

        // Leave topic lane.
        tap("chrome.random")
        wait("left topic lane") { $0["depth"] == "0" && $0["playing"] == "1" }
        gone("chrome.anchorLabel")
        usleep(350_000)

        let topicsY2 = find("chrome.topics").frame.minY
        let searchY2 = find("chrome.search").frame.minY
        let menuY2 = find("chrome.menu").frame.minY
        let captionY2 = find("chrome.caption").frame.minY

        XCTAssertEqual(topicsY2, topicsY0, accuracy: 0.5, "chrome.topics shifted on leaving lane: \(topicsY0) -> \(topicsY2)")
        XCTAssertEqual(searchY2, searchY0, accuracy: 0.5, "chrome.search shifted on leaving lane: \(searchY0) -> \(searchY2)")
        XCTAssertEqual(menuY2, menuY0, accuracy: 0.5, "chrome.menu shifted on leaving lane: \(menuY0) -> \(menuY2)")
        XCTAssertEqual(captionY2, captionY0, accuracy: 2.0, "media/caption should return after leaving lane: \(captionY0) -> \(captionY2)")
    }

    // MARK: 8. Swiping left always leads back to Random

    func testSwipeBackToRandomFromATopicOpenedDirectly() {
        launchNative()
        tap("chrome.topics"); tap("chrome.tag.Latest")
        wait("the topic is the whole feed") { $0["active"] == "ftopiclatest-0" && $0["depth"] == "0" && $0["anchor"] == "Latest" && $0["playing"] == "1" }
        swipe(0, -0.3)
        wait("further down it") { $0["index"] == "1" && $0["playing"] == "1" }
        swipe(0.4, 0)
        wait("Random is to the left") { $0["active"]!.hasPrefix("fmain-") && $0["anchor"] == "-" && $0["depth"] == "0" && $0["playing"] == "1" }
        gone("chrome.anchorLabel")
        swipe(-0.4, 0)
        wait("and the topic where it was left") { $0["active"] == "ftopiclatest-1" && $0["depth"] == "1" && $0["anchor"] == "Latest" && $0["playing"] == "1" }
        XCTAssertEqual(find("chrome.anchorLabel").label, "Latest")
    }
}
