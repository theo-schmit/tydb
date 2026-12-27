import XCTest

/// The usability audit: every control, gesture, sheet and menu item of the real integrated app (native feed, fixture
/// videos, no network), pressed with real touches at the place a finger would land.
@MainActor
final class NativeAuditUITests: XCTestCase {
    private var app: XCUIApplication!
    private let shots = ProcessInfo.processInfo.environment["TYDB_SHOTS"] ?? "/tmp/tydb-audit"

    override func setUp() async throws {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-tydbFixtures", "1", "-tydbFeed", "native", "-tydbSharerNameAsked", "1"] + extra
        app.launch()
        wait("first video plays, with sound") { $0["active"] == "fmain-0" && $0["playing"] == "1" && $0["muted"] == "0" }
    }

    // MARK: helpers

    private var state: [String: String] {
        let s = app.staticTexts["engineDebug"].firstMatch.label
        return Dictionary(s.split(separator: " ").compactMap { p in
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }, uniquingKeysWith: { $1 })
    }

    private func wait(_ what: String, timeout: Double = 15, line: UInt = #line, _ ok: ([String: String]) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        var s = [String: String]()
        repeat {
            s = state
            if ok(s) { XCTAssertLessThanOrEqual(Int(s["max"] ?? "9") ?? 9, 1, "two videos played at once: \(what)", line: line); return }
            usleep(50_000)
        } while Date() < end
        shot("FAIL-\(name.filter { $0.isLetter })-\(line)")
        XCTFail("\(what): \(s)", line: line)
    }

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/\(name).png"))
    }

    /// Up to five pages exist at once; the one meant is the one on screen.
    private func find(_ id: String, timeout: Double = 8, line: UInt = #line) -> XCUIElement {
        let q = app.descendants(matching: .any).matching(identifier: id)
        let end = Date().addingTimeInterval(timeout)
        repeat {
            let window = app.windows.firstMatch.frame       // each time: it moves while the app comes back from the Home Screen
            if let e = q.allElementsBoundByIndex.first(where: { $0.exists && !$0.frame.isEmpty && window.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) { return e }
            usleep(100_000)
        } while Date() < end
        shot("MISSING-\(id)")
        XCTFail("\(id) is not on screen", line: line)
        return q.firstMatch
    }

    private func onScreen(_ id: String) -> Bool {
        let window = app.windows.firstMatch.frame
        return app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
            .contains { $0.exists && !$0.frame.isEmpty && window.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }

    private func gone(_ id: String, line: UInt = #line) {
        let end = Date().addingTimeInterval(6)
        while onScreen(id) { if Date() > end { shot("STILL-\(id)"); XCTFail("\(id) is still there", line: line); return }; usleep(100_000) }
    }

    /// A touch at a spot of the element, by coordinate: XCUIElement.tap() may activate through accessibility instead.
    private func tap(_ id: String, _ dx: CGFloat = 0.5, _ dy: CGFloat = 0.5, line: UInt = #line) {
        find(id, line: line).coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap()
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
    private func swipe(_ dx: CGFloat, _ dy: CGFloat, from: CGPoint = CGPoint(x: 0.5, y: 0.4)) {
        at(from.x, from.y).press(forDuration: 0.01, thenDragTo: at(from.x + dx, from.y + dy), withVelocity: .fast, thenHoldForDuration: 0)
    }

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
        wait("the results slide in and play") { $0["depth"] == "1" && $0["active"]!.hasPrefix("fsearch") && $0["anchor"] == "cat_filming" && $0["playing"] == "1" }
        XCTAssertEqual(find("chrome.anchorLabel").label, "cat filming")
        shot("search-results")
        swipe(0, -0.3)
        wait("results go on downwards") { $0["index"] == "1" && $0["active"]!.hasPrefix("fsearch") && $0["playing"] == "1" }
        tap("chrome.random")
        wait("random goes home, to where the search was made") { $0["depth"] == "0" && $0["active"] == "fmain-0" && $0["playing"] == "1" }
        gone("chrome.anchorLabel")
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

        tap("chrome.topics"); tap("chrome.tag.Latest")
        wait("the topic opens on its first meme") { $0["active"] == "ftopiclatest-0" && $0["playing"] == "1" && $0["depth"] == "0" }
        XCTAssertEqual(find("chrome.anchorLabel").label, "Latest")
        shot("topic")
        tap("chrome.random")
        wait("random leaves a topic") { $0["active"]!.hasPrefix("fmain-") && $0["playing"] == "1" && $0["depth"] == "0" && $0["anchor"] == "-" }

        // The tags run off to the right.
        tap("chrome.topics"); _ = find("chrome.wordmark")
        let latest = find("chrome.tag.Latest").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        latest.press(forDuration: 0.05, thenDragTo: latest.withOffset(CGVector(dx: -230, dy: 0)))
        tap("chrome.tag.Family Guy")
        wait("a tag further along") { $0["active"] == "ftopicfamilyguy-0" && $0["playing"] == "1" }
        tap("chrome.topics"); tap("chrome.tag.Random")
        wait("Random tag") { $0["active"]!.hasPrefix("fmain-") && $0["playing"] == "1" && $0["anchor"] == "-" }

        tap("chrome.topics"); tap("chrome.splashSearch"); app.typeText("dogs\n")
        wait("search from the start screen") { $0["active"]!.hasPrefix("fsearch") && $0["playing"] == "1" && $0["anchor"] == "dogs" }
    }

    // MARK: caption

    func testCaptionActions() {
        launch()
        tap("chrome.flag")
        XCTAssertTrue(app.buttons["Flagged for review"].firstMatch.waitForExistence(timeout: 4), "the flag stays lit")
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
            if immersive { tap("engineFullscreen"); wait("the button opens immersive") { $0["immersive"] == "1" && $0["playing"] == "1" } }
            tap("engineMute"); wait("mute") { $0["muted"] == "1" && $0["paused"] == "0" }
            tap("engineMute"); wait("unmute") { $0["muted"] == "0" && $0["mutedPlayers"] == "0/6" }
            at(0.5, 0.4).tap(); wait("tap pauses") { $0["paused"] == "1" && $0["playing"] == "0" }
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
            at(0.5, 0.4).tap(); wait("plays") { $0["playing"] == "1" }
            // A long still press on the bar's thumb scrubs, never pages.
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
            wait("plays on after a scrub") { $0["playing"] == "1" && $0["index"] == "0" && $0["depth"] == "0" && $0["tol"] == "0" }
        }
        tap("engineFullscreen"); wait("and closes it") { $0["immersive"] == "0" && $0["playing"] == "1" }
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
        XCTAssertTrue(app.buttons["Flagged for review"].firstMatch.waitForExistence(timeout: 4))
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
        tap("engineFullscreen"); wait("fullscreen image") { $0["immersive"] == "1" }
        shot("image-immersive")
        swipe(0, -0.3)
        wait("then a video plays") { $0["index"] == "5" && $0["playing"] == "1" && $0["immersive"] == "1" }
    }

    // MARK: menu

    func testMenuEveryItem() {
        launch(["-tydbSeedShareQueueMixed"])
        tap("chrome.menu")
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
        reach("widgetRefreshRatePicker"); tap("widgetRefreshRatePicker", 0.9)
        shot("menu-picker")
        let option = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'min' OR label CONTAINS[c] 'hour'")).allElementsBoundByIndex.last { $0.isHittable }
        XCTAssertNotNil(option); option?.tap()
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
        wait("live search", timeout: 20) { $0["anchor"] == "cat" }
        usleep(500_000); watch("search"); shot("live-search")
        tap("chrome.random"); wait("live home") { $0["depth"] == "0" }
        tap("chrome.topics"); _ = find("chrome.tag.Latest", timeout: 15); shot("live-splash")
        tap("chrome.tag.Latest"); wait("live latest", timeout: 20) { $0["anchor"] == "Latest" }
        usleep(500_000); watch("latest"); shot("live-latest")
    }
}
