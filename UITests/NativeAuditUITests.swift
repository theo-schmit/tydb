import XCTest

/// The usability audit: every control, gesture, sheet and menu item of the real integrated app (native feed, fixture
/// videos, no network), pressed with real touches at the place a finger would land.
@MainActor
final class NativeAuditUITests: NativeUITestCase {
    private func launch(_ extra: [String] = []) { launchNative(extra) }

    private func closeShareSheet(_ sheet: XCUIElement, line: UInt = #line) {
        at(0.5, 0.3).tap()      // the dimmed feed above it
        if sheet.waitForNonExistence(timeout: 6) { return }
        shot("STILL-share-sheet")
        XCTFail("the share sheet does not close", line: line)
    }

    // MARK: header

    func testHeaderPositionAndTouchTargets() {
        launch()
        let safeTop = app.windows.firstMatch.frame.minY + 62   // iPhone 17
        for (id, visual) in [("chrome.topics", 30.0), ("chrome.random", 30), ("chrome.topic", 30), ("chrome.search", 30), ("chrome.menu", 30)] {
            let f = find(id).frame
            XCTAssertEqual(f.midY, safeTop + visual / 2, accuracy: 1.5, "\(id) sits flush under the safe area: \(f)")
            print("HEADER \(id) \(f)")
        }
        // The very edge of the enlarged target still works, 6 pt above and below the drawn row.
        for off in [-21.0, 21.0] {
            find("chrome.topics").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: off)).tap()
            _ = find("chrome.wordmark")
            tap("chrome.splashDown"); gone("chrome.wordmark")
        }
        find("chrome.menu").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 14, dy: 15)).tap()
        tap("Settings")
        tap("closeQueueButton"); gone("closeQueueButton")
    }

    func testSearchFromTheHeader() {
        launch()
        tap("chrome.search")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard comes up with the field")
        let caption = find("chrome.title").frame
        shot("search-open")
        // A touch on the video puts the keyboard away and does not pause.
        at(0.5, 0.35).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        wait("still playing") { $0["paused"] == "0" && $0["playing"] == "1" }
        XCTAssertEqual(find("chrome.title").frame.minY, caption.minY, accuracy: 1, "the caption did not jump for the keyboard")

        tap("chrome.search"); app.typeText("zzz")
        tap("chrome.search")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "✕ clears first")
        tap("chrome.search")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "✕ closes when empty")

        tap("chrome.search"); app.typeText("cat filming\n")
        wait("the results default to grid view") { $0["depth"] == "1" && $0["active"]!.hasPrefix("fsearch") && $0["anchor"] == "cat_filming" && $0["grid"] == "1" && $0["playing"] == "0" }
        XCTAssertEqual(find("chrome.anchorLabel").label, "cat filming")
        XCTAssertTrue(find("feedGrid").exists)
        shot("search-results")
        let firstTile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.fsearch'")).firstMatch
        XCTAssertTrue(firstTile.waitForExistence(timeout: 5), "search grid tile appears")
        firstTile.tap()
        wait("tapping a grid tile opens it in feed view and plays") { $0["depth"] == "1" && $0["active"]!.hasPrefix("fsearch") && $0["grid"] == "0" && $0["playing"] == "1" }
        swipe(0, -0.3)
        wait("results go on downwards") { $0["index"] == "1" && $0["active"]!.hasPrefix("fsearch") && $0["playing"] == "1" }
        tap("chrome.random")
        wait("random goes home, to where the search was made") { $0["depth"] == "0" && $0["active"] == "fmain-0" && $0["grid"] == "0" && $0["playing"] == "1" }
        gone("chrome.anchorLabel")

        // Searching again and tapping Random directly from the grid restores normal feed playback.
        tap("chrome.search"); app.typeText("cat filming\n")
        wait("search defaults to grid again") { $0["depth"] == "1" && $0["anchor"] == "cat_filming" && $0["grid"] == "1" && $0["playing"] == "0" }
        tap("chrome.random")
        wait("random exits search grid cleanly") { $0["depth"] == "0" && $0["active"] == "fmain-0" && $0["grid"] == "0" && $0["playing"] == "1" }
    }

    func testTopicPillAndRandomFromDeep() {
        launch()
        swipe(0, -0.3)
        wait("on the second") { $0["index"] == "1" }
        for d in 1...4 {
            tap("chrome.topic")
            wait("branch \(d)") { $0["depth"] == "\(min(d, 3))" && $0["playing"] == "1" && $0["index"] == "0" }
        }
        tap("chrome.random")
        wait("home in one slide") { $0["depth"] == "0" && $0["active"] == "fmain-1" && $0["playing"] == "1" }
        tap("chrome.random")
        usleep(600_000)
        wait("random at home stays put") { $0["active"] == "fmain-1" && $0["playing"] == "1" }
    }

    func testStartScreen() {
        launch()
        tap("chrome.topics")
        _ = find("chrome.wordmark")
        wait("nothing plays behind the start screen") { $0["playing"] == "0" && $0["paused"] == "0" }
        shot("splash")
        // Leaving and returning to the app must not start it either.
        XCUIDevice.shared.press(.home); usleep(800_000); app.activate()
        _ = find("chrome.wordmark")
        usleep(800_000)
        wait("still quiet") { $0["playing"] == "0" }
        tap("chrome.splashDown")
        wait("plays again") { $0["playing"] == "1" && $0["active"] == "fmain-0" }

        tap("chrome.topics"); tap("chrome.tag.Top")
        wait("the topic opens on its first meme") { $0["active"] == "ftopictop-0" && $0["playing"] == "1" && $0["depth"] == "0" }
        XCTAssertEqual(find("chrome.anchorLabel").label, "Top")
        shot("topic")
        tap("chrome.random")
        wait("random leaves a topic") { $0["active"]!.hasPrefix("fmain-") && $0["playing"] == "1" && $0["depth"] == "0" && $0["anchor"] == "-" }

        // The tags run off to the right.
        tap("chrome.topics"); _ = find("chrome.wordmark")
        let latest = find("chrome.tag.Top").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        latest.press(forDuration: 0.05, thenDragTo: latest.withOffset(CGVector(dx: -230, dy: 0)))
        tap("chrome.tag.Family Guy")
        wait("a tag further along") { $0["active"] == "ftopicfamilyguy-0" && $0["playing"] == "1" }
        tap("chrome.topics")        // the tags are where they were left
        let far = find("chrome.tag.Family Guy").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for _ in 0..<3 where !onScreen("chrome.tag.Random") {     // how far the first drag coasted varies
            far.press(forDuration: 0.05, thenDragTo: far.withOffset(CGVector(dx: 260, dy: 0)))
        }
        tap("chrome.tag.Random")
        wait("Random tag") { $0["active"]!.hasPrefix("fmain-") && $0["playing"] == "1" && $0["anchor"] == "-" }

        tap("chrome.topics"); tap("chrome.splashSearch"); app.typeText("dogs\n")
        wait("search from the start screen") { $0["active"]!.hasPrefix("fsearch") && $0["playing"] == "1" && $0["anchor"] == "dogs" }
    }

    // MARK: caption

    func testFlagThenUnflagDoesNotExpandCaption() {
        launch()
        let caption = find("chrome.caption")
        let flag = find("chrome.flag")
        // Ensure we start unflagged even if a previous test run left UserDefaults dirty.
        if flag.label == "Remove flag" {
            tap("chrome.flag")
            XCTAssertTrue(app.buttons["Flag for review"].firstMatch.waitForExistence(timeout: 4))
        }
        XCTAssertEqual(caption.value as? String, "collapsed", "caption starts collapsed")

        // 1. Flag the item — must NOT expand the caption text.
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Remove flag"].firstMatch.waitForExistence(timeout: 4), "first tap flags")
        usleep(250_000)
        XCTAssertEqual(caption.value as? String, "collapsed", "flagging must not expand caption")

        // 2. Tap the flag again — must unflag AND must NOT expand the caption text.
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Flag for review"].firstMatch.waitForExistence(timeout: 4), "second tap unflags")
        usleep(250_000)
        XCTAssertEqual(caption.value as? String, "collapsed", "unflagging must not expand caption")

        // 3. Tapping the caption text itself still expands it.
        tap("chrome.title")
        usleep(350_000)
        XCTAssertEqual(caption.value as? String, "expanded", "tapping caption still expands text")
    }

    func testWrappedOpensAndCapturesScreenshots() {
        launch()
        tap("chrome.topics")
        _ = find("chrome.wrapped")
        tap("chrome.wrapped")
        _ = find("chrome.wrappedClose")
        usleep(500_000)

        let outDir = "/Users/theo/tydb-shots-export/ios-wrapped"
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        func saveShot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
        }

        saveShot("01-cover")
        for (idx, name) in [(1, "02-first-last"), (2, "03-timeline"), (3, "04-biggest-day"), (4, "05-hours"), (5, "06-subjects"), (6, "07-character"), (7, "08-song"), (8, "09-posters"), (9, "10-features"), (10, "11-recap")] {
            _ = idx
            at(0.5, 0.72).press(forDuration: 0.01, thenDragTo: at(0.5, 0.22), withVelocity: .fast, thenHoldForDuration: 0)
            usleep(450_000)
            saveShot(name)
        }

        tap("chrome.wrappedClose")
        gone("chrome.wrappedClose")
    }

    func testCaptionActions() {
        launch()
        if find("chrome.flag").label == "Remove flag" {
            tap("chrome.flag")
            XCTAssertTrue(app.buttons["Flag for review"].firstMatch.waitForExistence(timeout: 4))
        }
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Remove flag"].firstMatch.waitForExistence(timeout: 4), "the flag stays lit and can be removed")
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Flag for review"].firstMatch.waitForExistence(timeout: 4), "tapping again unflags")
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Remove flag"].firstMatch.waitForExistence(timeout: 4), "can flag again cleanly")
        // Leave unflagged so subsequent tests start clean.
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Flag for review"].firstMatch.waitForExistence(timeout: 4))
        tap("chrome.copyLink")
        tap("chrome.save")
        shot("actions")
        tap("chrome.share")
        let sheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 12), "share sheet")
        shot("share-sheet")
        closeShareSheet(sheet)
        wait("none of that paused or paged") { $0["active"] == "fmain-0" && $0["paused"] == "0" && $0["playing"] == "1" }

        // Transcript, from the quiet caption and back.
        tap("chrome.title")                                             // open
        usleep(500_000)
        XCTAssertEqual(find("chrome.transcript").label, "Hello there")
        tap("chrome.transcriptToggle")
        XCTAssertEqual(find("chrome.transcript").label, "Hola")
        shot("caption-open")
        // Open, a long caption scrolls instead of paging…
        let y = find("chrome.title").frame.minY
        at(0.5, 0.85).press(forDuration: 0.05, thenDragTo: at(0.5, 0.74))
        usleep(500_000)
        XCTAssertLessThan(find("chrome.caption").frame.minY, 900)
        wait("scrolled, not paged") { $0["index"] == "0" }
        XCTAssertFalse(onScreen("chrome.title") && find("chrome.title").frame.minY >= y - 5, "the caption scrolled")
        // …and a tap (on the words, link or not) closes it.
        at(0.5, 0.85).tap()
        usleep(600_000)
        XCTAssertEqual(app.state, .runningForeground, "a URL in the caption is not a link out")
        XCTAssertEqual(find("chrome.title").frame.minY, y, accuracy: 12, "closed at its first line")
        // Quiet, a swipe on the words pages the feed.
        swipe(0, -0.25, from: CGPoint(x: 0.5, y: 0.88))
        wait("paged from the caption") { $0["index"] == "1" && $0["playing"] == "1" }
        // Swiping from on top of a button pages too and does not press it.
        let flag = find("chrome.flag").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        flag.press(forDuration: 0.01, thenDragTo: flag.withOffset(CGVector(dx: 0, dy: -260)), withVelocity: .fast, thenHoldForDuration: 0)
        wait("paged from a button") { $0["index"] == "2" }
        swipe(0, 0.3)
        wait("back") { $0["index"] == "1" }
        XCTAssertEqual(find("chrome.flag").label, "Flag for review", "the swipe did not press the flag")
    }

    // MARK: player

    func testPlayerControlsInNormalAndImmersive() {
        launch()
        for immersive in [false, true] {
            if immersive { at(0.5, 0.4).tap(); tap("engineFullscreen"); at(0.5, 0.4).tap(); wait("the button opens immersive") { $0["immersive"] == "1" && $0["playing"] == "1" } }
            at(0.5, 0.4).tap(); wait("tap pauses") { $0["paused"] == "1" && $0["playing"] == "0" && $0["controls"] == "1" }
            tap("engineMute"); wait("mute") { $0["muted"] == "1" && $0["paused"] == "1" }
            tap("engineMute"); wait("unmute") { $0["muted"] == "0" && $0["mutedPlayers"] == "0/6" }
            XCTAssertTrue(app.images["enginePauseIcon"].firstMatch.exists)
            let label = find("engineRemaining").label
            XCTAssertNotNil(label.wholeMatch(of: /-\d+:\d\d/), "remaining time reads \(label)")
            shot(immersive ? "immersive-paused" : "paused")
            let bar = find("engineProgress")
            for x in [0.25, 0.75] {
                bar.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
                wait("progress tap \(x)") { abs(Double($0["t"]!)! / Double($0["d"]!)! - x) < 0.05 && $0["paused"] == "1" }
            }
            at(0.15, 0.4).doubleTap(); wait("skip back") { Double($0["t"]!)! < Double($0["d"]!)! * 0.75 - 4 }
            // A long still press on the bar's thumb scrubs, never pages.
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
            at(0.5, 0.4).tap()
            wait("plays on after a scrub") { $0["playing"] == "1" && $0["index"] == "0" && $0["depth"] == "0" && $0["tol"] == "0" }
        }
        at(0.5, 0.4).tap(); tap("engineFullscreen"); at(0.5, 0.4).tap(); wait("and closes it") { $0["immersive"] == "0" && $0["playing"] == "1" }
        _ = find("chrome.random")
    }

    func testImmersiveFooterAndChromeHiding() {
        launch()
        at(0.5, 0.4).press(forDuration: 0.6)
        wait("hold opens") { $0["immersive"] == "1" && $0["paused"] == "0" && $0["playing"] == "1" }
        usleep(500_000)
        XCTAssertFalse(onScreen("chrome.copyLink"), "the caption is gone")
        XCTAssertEqual(find("chrome.immersiveTitle").label, "Fixture main #0")
        shot("immersive")
        // Where the header was is video now: nothing invisible takes the tap.
        at(0.2, 0.09).tap(); wait("tap over the hidden header reaches the video") { $0["paused"] == "1" }
        at(0.5, 0.4).tap(); wait("plays") { $0["playing"] == "1" }
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Remove flag"].firstMatch.waitForExistence(timeout: 4))
        tap("chrome.save")
        tap("chrome.share")
        let sheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 12))
        closeShareSheet(sheet)
        swipe(0, -0.3)
        wait("still immersive on the next") { $0["index"] == "1" && $0["immersive"] == "1" && $0["playing"] == "1" }
        XCTAssertEqual(find("chrome.immersiveTitle").label, "Fixture main #1")
        at(0.5, 0.4).press(forDuration: 0.6)
        wait("hold closes") { $0["immersive"] == "0" && $0["paused"] == "0" && $0["playing"] == "1" }
        _ = find("chrome.copyLink")
    }

    func testImagePage() {
        launch()
        for i in 1...4 { swipe(0, -0.3); wait("to \(i)") { $0["index"] == "\(i)" } }
        wait("an image: nothing plays") { $0["active"] == "fmain-4" && $0["playing"] == "0" }
        XCTAssertFalse(onScreen("engineMute") || onScreen("engineProgress"), "no video controls on an image")
        shot("image")
        at(0.5, 0.35).tap(); at(0.85, 0.35).doubleTap()
        wait("taps do nothing") { $0["paused"] == "0" && $0["index"] == "4" }
        at(0.5, 0.35).tap(); tap("engineFullscreen"); wait("fullscreen image") { $0["immersive"] == "1" }
        shot("image-immersive")
        swipe(0, -0.3)
        wait("then a video plays") { $0["index"] == "5" && $0["playing"] == "1" && $0["immersive"] == "1" }
    }

    // MARK: menu

    func testMenuEveryItem() {
        launch(["-tydbSeedShareQueueMixed"])
        tap("chrome.menu"); tap("Settings")
        _ = find("closeQueueButton")
        shot("menu")
        let grab = find("closeQueueButton").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -120, dy: 0))
        grab.press(forDuration: 0.05, thenDragTo: at(0.5, 0.05))       // medium → large, without scrolling the list
        tap("completedDisclosureButton")
        tap("clearCompletedButton"); gone("clearCompletedButton")
        let list = app.collectionViews.firstMatch
        func reach(_ id: String) { for _ in 0..<6 where !(app.descendants(matching: .any)[id].firstMatch.exists && app.descendants(matching: .any)[id].firstMatch.isHittable) { list.swipeUp(velocity: .slow) } }
        reach("resolverURLField"); tap("resolverURLField"); app.typeText("x")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        app.typeText(XCUIKeyboardKey.delete.rawValue + "\n")
        reach("saveDestinationButton"); XCTAssertTrue(find("saveDestinationButton").isHittable)
        reach("sharerNameMenuField"); tap("sharerNameMenuField"); app.typeText("A"); app.typeText(XCUIKeyboardKey.delete.rawValue + "\n")
        XCTAssertFalse(app.descendants(matching: .any)["widgetRefreshRatePicker"].exists)   // everyone is on the hour now
        reach("memeLiveActivityToggle"); XCTAssertTrue(find("memeLiveActivityToggle").exists)
        reach("sendFeedbackButton"); shot("menu-bottom"); tap("sendFeedbackButton")
        _ = find("feedbackCommentField", timeout: 10)
        shot("feedback")
        tap("feedbackCancelButton"); gone("feedbackCommentField")   // never sent
        wait("the feed carries on") { $0["playing"] == "1" && $0["active"] == "fmain-0" }
    }

    // MARK: the live feed (read-only; TEST_RUNNER_TYDB_LIVE=1)

    /// Real endpoints and CDN. Presses nothing that writes: no flag, no feedback, no share.
    func testLiveFeed() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TYDB_LIVE"] == "1")
        app = XCUIApplication()
        app.launchArguments = ["-tydbFixtures", "0", "-tydbFeed", "native", "-tydbSharerNameAsked", "1", "-tydbMuted", "1", "-tydbSaveLinger", "10"]
        app.launch()
        func watch(_ what: String) {
            let s = state
            guard s["playing"] == "1", let t0 = Double(s["t"] ?? ""), let d = Double(s["d"] ?? "") else { print("LIVE \(what) not a playing video: \(s)"); return }
            let start = Date(); sleep(4)
            let e = state, moved = ((Double(e["t"] ?? "") ?? 0) - t0 + d).truncatingRemainder(dividingBy: max(d, 0.1))
            print("LIVE \(what) id=\(e["active"] ?? "") played \(moved)s of \(Date().timeIntervalSince(start))s, clip \(d)s, max=\(e["max"] ?? "") clock \(s["clock"] ?? "") -> \(e["clock"] ?? "")")
        }
        wait("live: something is on screen", timeout: 25) { ($0["active"] ?? "-") != "-" }
        watch("first"); shot("live-first")
        for i in 1...8 {
            swipe(0, -0.3)
            wait("live page \(i)") { $0["index"] == "\(i)" }
            usleep(300_000); watch("page\(i)")
        }
        shot("live-page8")
        tap("chrome.save")      // into this simulator's own Photos
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let saved = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH ': Saved'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 30), "a native save ends in Photos"); shot("live-saved")
        tap("chrome.topic"); wait("live topic", timeout: 20) { $0["depth"] == "1" }
        usleep(500_000); watch("related"); shot("live-related")
        tap("chrome.search"); app.typeText("cat\n")
        wait("live search", timeout: 20) { $0["anchor"] == "cat" && $0["grid"] == "1" }
        shot("live-search-grid")
        let firstTile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.'")).firstMatch
        XCTAssertTrue(firstTile.waitForExistence(timeout: 5), "live search grid tiles appear")
        firstTile.tap()
        wait("live search item plays", timeout: 10) { $0["anchor"] == "cat" && $0["grid"] == "0" }
        usleep(500_000); watch("search"); shot("live-search")
        tap("chrome.random"); wait("live home") { $0["depth"] == "0" && $0["grid"] == "0" }
        tap("chrome.topics"); _ = find("chrome.tag.Latest", timeout: 15); shot("live-splash")
        tap("chrome.tag.Latest"); wait("live latest", timeout: 20) { $0["anchor"] == "Latest" }
        usleep(500_000); watch("latest"); shot("live-latest")
    }
}
