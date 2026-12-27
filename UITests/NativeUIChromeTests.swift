import XCTest

/// Both chromes over the still preview harness (`-tydbChromePreview 1`): offline, no engine, actions only logged.
/// Screenshots go to $TYDB_SHOTS (default /tmp/tydb-chrome) as <style>/<state>.png.
final class NativeUIChromeTests: XCTestCase {
    private let dir = ProcessInfo.processInfo.environment["TYDB_SHOTS"] ?? "/tmp/tydb-chrome"
    /// Optional local stand-ins for the fixture stills: <dir>/portrait.png, square.png.
    private let mediaDir = ProcessInfo.processInfo.environment["TYDB_MEDIA"]

    override func setUp() { continueAfterFailure = false }

    @MainActor private func launch(_ style: String, _ args: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbChromePreview", "1", "-tydbChrome", style]
        var args = args
        if let mediaDir, args["-tydbPreviewMedia"] == nil {
            switch args["-tydbPreviewItem"] {
            case nil: args["-tydbPreviewMedia"] = mediaDir + "/portrait\(style == "native" ? "-n" : "").png"
            case "square": args["-tydbPreviewMedia"] = mediaDir + "/square\(style == "native" ? "-n" : "").png"
            default: break
            }
        }
        for (k, v) in args { app.launchArguments += [k, v] }
        app.launch()
        return app
    }

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func tap(_ app: XCUIApplication, _ id: String, line: UInt = #line) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(id) missing", line: line)
        e.tap()
    }

    @MainActor private func expectLog(_ app: XCUIApplication, _ text: String, line: UInt = #line) {
        let p = expectation(for: NSPredicate(format: "label == %@", text), evaluatedWith: el(app, "preview.log"))
        XCTAssertEqual(XCTWaiter().wait(for: [p], timeout: 5), .completed, "wanted \(text), got \(el(app, "preview.log").label)", line: line)
    }

    @MainActor private func shot(_ style: String, _ name: String) {
        Thread.sleep(forTimeInterval: 1.0)   // let springs and sheets settle
        try? FileManager.default.createDirectory(atPath: "\(dir)/\(style)", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(style)/\(name).png"))
    }

    @MainActor func testStillStates() {
        for style in ["faithful", "native"] {
            for (name, args) in [
                ("feed-video", [:]), ("feed-image", ["-tydbPreviewItem": "image"]), ("feed-landscape", ["-tydbPreviewItem": "landscape"]),
                ("feed-long", ["-tydbPreviewItem": "long"]), ("feed-bare", ["-tydbPreviewItem": "bare"]),
                ("topic-selected", ["-tydbPreviewItem": "square", "-tydbPreviewAnchor": "topic"]),
                ("search-results", ["-tydbPreviewItem": "square", "-tydbPreviewAnchor": "search"]),
                ("side-lane", ["-tydbPreviewItem": "square", "-tydbPreviewAnchor": "lane"]),
            ] as [(String, [String: String])] {
                let app = launch(style, args)
                XCTAssertTrue(el(app, "chrome.title").waitForExistence(timeout: 8), "\(style) \(name)")
                shot(style, name)
            }
            for (name, args) in [("immersive", ["-tydbPreviewImmersive": "1"]), ("status-error", ["-tydbPreviewStatus": "error"]),
                                 ("status-empty", ["-tydbPreviewStatus": "empty"])] {
                _ = launch(style, args)
                shot(style, name)
            }
        }
    }

    /// Every button works through the passthrough hosting, and a tap on bare media reaches the page.
    @MainActor func testFaithfulInteractions() {
        let app = launch("faithful")
        XCTAssertTrue(el(app, "chrome.title").waitForExistence(timeout: 8))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        expectLog(app, "page")
        tap(app, "chrome.share"); expectLog(app, "share:8075")
        tap(app, "chrome.save"); expectLog(app, "save:8075")
        tap(app, "chrome.flag"); expectLog(app, "flag:8075")
        tap(app, "chrome.copyLink")
        Thread.sleep(forTimeInterval: 1.8)
        el(app, "chrome.title").tap()
        shot("faithful", "transcript-expanded")
        tap(app, "chrome.topic"); expectLog(app, "sideLane")
        tap(app, "chrome.random"); expectLog(app, "anchor:random")
        tap(app, "chrome.search")
        XCTAssertTrue(el(app, "chrome.searchField").waitForExistence(timeout: 3))
        shot("faithful", "search-open")
        app.typeText("cat filming\n"); expectLog(app, "anchor:cat filming")
        tap(app, "chrome.topics")
        XCTAssertTrue(el(app, "chrome.wordmark").waitForExistence(timeout: 3))
        shot("faithful", "topics-open")
        tap(app, "chrome.tag.Latest"); expectLog(app, "anchor:Latest")
        tap(app, "chrome.menu")
        XCTAssertTrue(el(app, "chromeStylePicker").waitForExistence(timeout: 5))
        shot("faithful", "menu")
    }

    @MainActor func testNativeInteractions() {
        let app = launch("native", ["-tydbPreviewItem": "long"])
        XCTAssertTrue(el(app, "chrome.title").waitForExistence(timeout: 8))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        expectLog(app, "page")
        tap(app, "chrome.share"); expectLog(app, "share:4312")
        tap(app, "chrome.save"); expectLog(app, "save:4312")
        tap(app, "chrome.more")
        XCTAssertTrue(app.buttons["Flag for Review"].waitForExistence(timeout: 3))
        shot("native", "more-menu")
        app.buttons["Flag for Review"].tap(); expectLog(app, "flag:4312")
        tap(app, "chrome.caption")
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 3))
        shot("native", "caption-sheet")
        app.navigationBars["Details"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where !(el(app, "chrome.transcript").exists && el(app, "chrome.transcript").isHittable) {
            list.swipeUp(velocity: .slow)
        }
        shot("native", "transcript-expanded")
        app.buttons["Spanish"].firstMatch.tap()
        XCTAssertTrue(el(app, "chrome.transcript").waitForExistence(timeout: 3))
        XCTAssertTrue(el(app, "chrome.transcript").label.contains("Siéntate"))
        shot("native", "transcript-original")
        tap(app, "chrome.closeDetails")
        tap(app, "chrome.topics")
        XCTAssertTrue(app.navigationBars["Browse"].waitForExistence(timeout: 3))
        shot("native", "topics-open")
        tap(app, "chrome.tag.Among Us"); expectLog(app, "anchor:Among Us")
        tap(app, "chrome.random"); expectLog(app, "anchor:random")
        tap(app, "chrome.search")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        shot("native", "search-open")
        if !app.keyboards.firstMatch.exists { field.tap() }
        field.typeText("cat")
        shot("native", "search-typing")
        field.typeText("\n"); expectLog(app, "anchor:cat")
        tap(app, "chrome.menu")
        XCTAssertTrue(el(app, "chromeStylePicker").waitForExistence(timeout: 5))
        shot("native", "menu")
    }

    /// The Design picker swaps the chrome in place, and the choice survives a relaunch.
    @MainActor func testDesignPickerSwapsLiveAndPersists() {
        var app = launch("faithful")
        tap(app, "chrome.menu")
        XCTAssertTrue(app.buttons["Native"].waitForExistence(timeout: 5))
        app.buttons["Native"].tap()
        tap(app, "closeQueueButton")
        XCTAssertTrue(el(app, "chrome.more").waitForExistence(timeout: 5), "native rail did not appear")
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-tydbChromePreview", "1"]
        app.launch()
        XCTAssertTrue(el(app, "chrome.more").waitForExistence(timeout: 8), "choice did not persist")
        tap(app, "chrome.menu")
        app.buttons["Faithful"].tap()
        tap(app, "closeQueueButton")
        XCTAssertTrue(el(app, "chrome.flag").waitForExistence(timeout: 5))
    }
}
