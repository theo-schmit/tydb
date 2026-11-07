import XCTest

/// Drives the wrapper against the live site. Screenshots go to /tmp/tydb-shots for review.
final class tyDBUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "/tmp/tydb-shots/\(name).png"))
    }

    func testFeedNavigation() {
        let app = XCUIApplication(); app.launch()
        let latest = app.webViews.switches["Latest"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 30), "splash never rendered")
        shot("2-splash")
        latest.tap()
        sleep(6)
        shot("3-latest-feed")
        XCTAssertEqual(app.state, .runningForeground)
        try? app.debugDescription.write(toFile: "/tmp/tydb-shots/feed-tree.txt", atomically: true, encoding: .utf8)
    }

    /// The native refresh control, on a plain page. The tyDB site claims vertical drags itself
    /// (the feed swipes between items), so over the site the pull never reaches the scroll view.
    func testPullToRefresh() {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbHome", "https://example.com/"]
        app.launch()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 30)); sleep(5)
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            .press(forDuration: 0.2, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertEqual(app.staticTexts["reloads"].label, "1", "pull-to-refresh did not reload")
        sleep(4)
        shot("6-gallery-after-refresh")
    }

    func testOfflineScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbHome", "https://offline.invalid/"]
        app.launch()
        sleep(8)
        try? app.debugDescription.write(toFile: "/tmp/tydb-shots/offline-tree.txt", atomically: true, encoding: .utf8)
        XCTAssertTrue(app.staticTexts["Can't reach tyDB"].waitForExistence(timeout: 20))
        shot("4-offline")
        app.buttons["Try Again"].tap()
        XCTAssertTrue(app.staticTexts["Can't reach tyDB"].waitForExistence(timeout: 20))
    }

    /// The feed's download link is `target=_blank` to the media CDN, a host the app doesn't keep.
    func testExternalLinkOpensSafari() {
        let app = XCUIApplication(); app.launch()
        let latest = app.webViews.switches["Latest"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 30))
        latest.tap()
        let download = app.webViews.links.matching(NSPredicate(format: "label CONTAINS[c] 'download'")).firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 20), "no download link in the feed")
        download.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), "external link stayed in the app")
        sleep(3)
        shot("5-external-safari")
    }
}
