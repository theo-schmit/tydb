import XCTest

/// Faithful chrome over the still preview harness (`-tydbChromePreview 1`): offline, no engine, actions only logged.
/// Screenshots go to $TYDB_SHOTS (default /tmp/tydb-chrome) as faithful/<state>.png.
final class NativeUIChromeTests: XCTestCase {
    private let dir = ProcessInfo.processInfo.environment["TYDB_SHOTS"] ?? "/tmp/tydb-chrome"
    /// Optional local stand-ins for the fixture stills: <dir>/portrait.png, square.png.
    private let mediaDir = ProcessInfo.processInfo.environment["TYDB_MEDIA"]

    override func setUp() { continueAfterFailure = false }

    @MainActor private func launch(_ args: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbChromePreview", "1"]
        var args = args
        if let mediaDir, args["-tydbPreviewMedia"] == nil {
            switch args["-tydbPreviewItem"] {
            case nil: args["-tydbPreviewMedia"] = mediaDir + "/portrait.png"
            case "square": args["-tydbPreviewMedia"] = mediaDir + "/square.png"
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

    @MainActor private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 1.0)   // let springs and sheets settle
        try? FileManager.default.createDirectory(atPath: "\(dir)/faithful", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/faithful/\(name).png"))
    }

    @MainActor func testStillStates() {
        for (name, args) in [
            ("feed-video", [:]), ("feed-image", ["-tydbPreviewItem": "image"]), ("feed-landscape", ["-tydbPreviewItem": "landscape"]),
            ("feed-long", ["-tydbPreviewItem": "long"]), ("feed-bare", ["-tydbPreviewItem": "bare"]),
            ("topic-selected", ["-tydbPreviewItem": "square", "-tydbPreviewAnchor": "topic"]),
            ("search-results", ["-tydbPreviewItem": "square", "-tydbPreviewAnchor": "search"]),
            ("side-lane", ["-tydbPreviewItem": "square", "-tydbPreviewAnchor": "lane"]),
        ] as [(String, [String: String])] {
            let app = launch(args)
            XCTAssertTrue(el(app, "chrome.title").waitForExistence(timeout: 8), "faithful \(name)")
            shot(name)
        }
        for (name, args) in [("immersive", ["-tydbPreviewImmersive": "1"]), ("status-error", ["-tydbPreviewStatus": "error"]),
                             ("status-empty", ["-tydbPreviewStatus": "empty"])] {
            _ = launch(args)
            shot(name)
        }
    }

    /// Every button works through the passthrough hosting, and a tap on bare media reaches the page.
    @MainActor func testFaithfulInteractions() {
        let app = launch()
        XCTAssertTrue(el(app, "chrome.title").waitForExistence(timeout: 8))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        expectLog(app, "page")
        tap(app, "chrome.share"); expectLog(app, "share:8075")
        tap(app, "chrome.save"); expectLog(app, "save:8075")
        tap(app, "chrome.flag"); expectLog(app, "flag:8075")
        tap(app, "chrome.copyLink")
        Thread.sleep(forTimeInterval: 1.8)
        el(app, "chrome.title").tap()
        shot("transcript-expanded")
        tap(app, "chrome.topic"); expectLog(app, "sideLane")
        tap(app, "chrome.random"); expectLog(app, "anchor:random")
        tap(app, "chrome.search")
        XCTAssertTrue(el(app, "chrome.searchField").waitForExistence(timeout: 3))
        shot("search-open")
        app.typeText("cat filming\n"); expectLog(app, "anchor:cat filming")
        tap(app, "chrome.topics")
        XCTAssertTrue(el(app, "chrome.wordmark").waitForExistence(timeout: 3))
        shot("topics-open")
        tap(app, "chrome.tag.Latest"); expectLog(app, "anchor:Latest")
        tap(app, "chrome.menu")
        XCTAssertTrue(el(app, "closeQueueButton").waitForExistence(timeout: 5))
        shot("menu")
    }
}
