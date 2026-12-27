import Photos
import XCTest

private final class MockDestination: IngestDestination, @unchecked Sendable {
    var ingestedIDs: [UUID] = []
    func ingest(item: ShareItem, localFileURL: URL?) async throws {
        ingestedIDs.append(item.id)
    }
}

/// Drives the wrapper against the live site. Screenshots go to /tmp/tydb-shots for review.
final class tyDBUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(atPath: "/tmp/tydb-shots", withIntermediateDirectories: true)
    }

    func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "/tmp/tydb-shots/\(name).png"))
    }

    @MainActor
    func testShareQueueAndDestinationLogic() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tydb-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let queue = ShareQueue(containerURL: tempDir)
        // Always point tests at a local mock webhook so nothing ever posts to the real Discord channel.
        queue.saveConfig(IngestConfig(discordWebhookURL: "http://127.0.0.1:1/mock-webhook", resolverEndpointURL: "none"))

        _ = try queue.enqueueData(Data("fake-mp4".utf8), fileName: "clip.mp4", mimeType: "video/mp4")
        XCTAssertNotNil(IngestConfig().validWebhookURL, "webhook not baked in")

        // 2. Enqueue social page link -> classified as socialLink; fails cleanly when local mock webhook is unreachable
        let socialItem = queue.enqueueURL(URL(string: "https://www.instagram.com/reel/ABC123/")!)
        XCTAssertEqual(socialItem.kind, .socialLink)
        await queue.processItem(id: socialItem.id)
        XCTAssertEqual(queue.items.first(where: { $0.id == socialItem.id })?.status, .failed)

        // 3. Direct media URL classification + multipart body check
        XCTAssertTrue(ShareQueue.looksLikeDirectMediaURL(URL(string: "https://cdn.discordapp.com/attachments/1/2/funny.mp4")!))
        let body = DiscordWebhookDestination.buildMultipartBody(
            boundary: "testB",
            content: "Shared via tyDB iOS",
            fileName: "clip.mp4",
            mimeType: "video/mp4",
            fileData: Data("abc".utf8)
        )
        let bodyString = String(data: body, encoding: .utf8) ?? ""
        XCTAssertTrue(bodyString.contains("name=\"files[0]\"; filename=\"clip.mp4\""))

        // 4. Pluggable destination uploads pending items
        let mock = MockDestination()
        queue.customDestination = mock
        await queue.processPending()
        XCTAssertEqual(mock.ingestedIDs.count, 2)
        XCTAssertTrue(queue.items.allSatisfy { $0.status == .uploaded })
    }

    private func pill(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "saveRow").firstMatch
    }

    func testSavePillCountsABatch() {
        let app = XCUIApplication()
        app.launchArguments += ["-tydbDemoSave", "stack"]
        app.launch()
        XCTAssertTrue(pill(app).waitForExistence(timeout: 10))
        XCTAssertEqual(pill(app).label, "Photo: Downloading 2 of 4")
        XCTAssertEqual(pill(app).value as? String, "64 percent")
    }

    func testShareQueueUI() {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://example.com/", "-tydbSeedShareQueue"]
        app.launch()

        let queueBtn = app.buttons["shareQueueButton"]
        XCTAssertTrue(queueBtn.waitForExistence(timeout: 15))
        queueBtn.tap()

        XCTAssertTrue(app.navigationBars["tyDB"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Failed"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["webhookURLField"].exists)
        XCTAssertTrue(app.textFields["resolverURLField"].exists)
        XCTAssertFalse(app.buttons["completedDisclosureButton"].exists, "Completed section should be hidden when empty")
        shot("7-share-queue")

        app.buttons["closeQueueButton"].tap()
    }

    func testShareQueueCollapsibleCompletedSection() {
        let exportDir = "/Users/theo/tydb-shots-export/widgets-v2"
        try? FileManager.default.createDirectory(atPath: exportDir, withIntermediateDirectories: true)

        // 1. Mixed active + completed: active visible, Completed (2) collapsed by default
        let app = XCUIApplication()
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://example.com/", "-tydbSeedShareQueueMixed"]
        app.launch()

        let queueBtn = app.buttons["shareQueueButton"]
        XCTAssertTrue(queueBtn.waitForExistence(timeout: 15))
        queueBtn.tap()

        XCTAssertTrue(app.navigationBars["tyDB"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Failed"].waitForExistence(timeout: 10))

        let completedBtn = app.buttons["completedDisclosureButton"]
        XCTAssertTrue(completedBtn.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Link only"].exists, "Completed items should be collapsed by default")
        XCTAssertFalse(app.buttons["clearCompletedButton"].exists, "Clear button should be inside Completed")
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(exportDir)/queue-collapsed.png"))

        // Expand Completed -> shows Uploaded, amber Link only + subtitle, and Clear Completed Items
        completedBtn.tap()
        XCTAssertTrue(app.staticTexts["Link only"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Posted link (no media imported)"].exists)
        XCTAssertTrue(app.staticTexts["Uploaded"].exists)
        XCTAssertTrue(app.buttons["clearCompletedButton"].exists)
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(exportDir)/queue-expanded.png"))

        // Clear Completed -> Completed subsection disappears, active Failed item remains
        app.buttons["clearCompletedButton"].tap()
        XCTAssertFalse(completedBtn.waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Failed"].exists)
        app.buttons["closeQueueButton"].tap()
        app.terminate()

        // 2. Only completed items: shows "No active uploads" + collapsed Completed (2)
        let app2 = XCUIApplication()
        app2.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://example.com/", "-tydbSeedShareQueueCompletedOnly"]
        app2.launch()

        let queueBtn2 = app2.buttons["shareQueueButton"]
        XCTAssertTrue(queueBtn2.waitForExistence(timeout: 15))
        queueBtn2.tap()

        XCTAssertTrue(app2.staticTexts["No active uploads"].waitForExistence(timeout: 10))
        let completedBtn2 = app2.buttons["completedDisclosureButton"]
        XCTAssertTrue(completedBtn2.waitForExistence(timeout: 10))
        XCTAssertFalse(app2.staticTexts["Link only"].exists)
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(exportDir)/queue-only-completed.png"))
    }

    /// The app opens on the feed, already playing, and the splash is behind the wordmark.
    func testOpensOnFeedWithSplashBehindWordmark() {
        let app = XCUIApplication(); app.launchArguments = ["-tydbFeed", "web"]; app.launch()
        let download = app.webViews.links["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 30), "feed never rendered")
        sleep(3)
        shot("2-opens-on-feed")
        app.webViews.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 38, dy: 85)).tap()   // the wordmark
        let latest = app.webViews.switches["Latest"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 10), "wordmark did not bring up the splash")
        sleep(1)
        shot("2-splash")
        latest.tap()
        XCTAssertTrue(download.waitForExistence(timeout: 20))
        sleep(3)
        shot("3-latest-feed")
    }

    /// The native refresh control, on a plain page. The tyDB site claims vertical drags itself
    /// (the feed swipes between items), so over the site the pull never reaches the scroll view.
    func testPullToRefresh() {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://example.com/"]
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
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://offline.invalid/"]
        app.launch()
        sleep(8)
        try? app.debugDescription.write(toFile: "/tmp/tydb-shots/offline-tree.txt", atomically: true, encoding: .utf8)
        XCTAssertTrue(app.staticTexts["Can't reach tyDB"].waitForExistence(timeout: 20))
        shot("4-offline")
        app.buttons["Try Again"].tap()
        XCTAssertTrue(app.staticTexts["Can't reach tyDB"].waitForExistence(timeout: 20))
    }

    @MainActor private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }
    /// Apple's process behind every in-app browser sheet.
    @MainActor private var browserSheet: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.SafariViewService") }

    /// The library's newest item, read by the test runner with its own full access: what Photos has, not what the app says.
    @MainActor private func newestAsset() async -> (count: Int, newest: PHAsset?) {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            async let answer = PHPhotoLibrary.requestAuthorization(for: .readWrite)
            let full = springboard.alerts.buttons["Allow Full Access"]
            try? await Task.sleep(for: .seconds(1))
            if full.waitForExistence(timeout: 5) { full.tap() }
            _ = await answer
        }
        XCTAssertEqual(PHPhotoLibrary.authorizationStatus(for: .readWrite), .authorized, "the test can't read Photos")
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let all = PHAsset.fetchAssets(with: o)
        return (all.count, all.firstObject)
    }

    @MainActor private func tapSaveAndCheckPhotos(_ app: XCUIApplication, _ button: XCUIElement, _ kind: String, shot name: String) async {
        let before = await newestAsset().count
        app.activate()
        let tapped = Date()
        button.tap()
        let allow = springboard.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { shot("5-prompt-\(kind)"); allow.tap() }
        let saved = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "\(kind): Saved")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 25), "no Saved pill")
        shot(name)
        XCTAssertNotEqual(browserSheet.state, .runningForeground, "an in-app browser opened")
        XCTAssertEqual(app.state, .runningForeground, "Save left the app")

        let after = await newestAsset()
        XCTAssertEqual(after.count, before + 1, "not exactly one new item in Photos")
        guard let asset = after.newest, let date = asset.creationDate else { return XCTFail("no asset") }
        let line = "PHASSET \(name): mediaType=\(asset.mediaType == .video ? "video" : "image") \(asset.pixelWidth)x\(asset.pixelHeight) duration=\(asset.duration) creationDate=\(date) tapped=\(tapped) file=\(PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "?") library \(before)->\(after.count)"
        print(line)
        let log = URL(fileURLWithPath: "/tmp/tydb-shots/phasset.txt")
        let old = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: log, atomically: true, encoding: .utf8)
        XCTAssertEqual(asset.mediaType, kind == "Video" ? .video : .image)
        XCTAssertLessThan(abs(date.timeIntervalSince(tapped)), 60, "dated \(date), not now")
    }

    /// The real thing: the live site's own Download button, under a finger, checked in the Photos library.
    @MainActor private func saveLive(_ id: Int, _ kind: String) async {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://memes.marcomiralles.com/v/\(id)", "-tydbSaveLinger", "20"]
        app.launch()
        let download = app.webViews.links["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 30), "no Save link")
        try? await Task.sleep(for: .seconds(2))
        await tapSaveAndCheckPhotos(app, download, kind, shot: "live-tap-\(kind == "Video" ? "video" : "image")-saved")
    }
    @MainActor func testLiveTapSavesVideoToPhotos() async { await saveLive(8330, "Video") }
    @MainActor func testLiveTapSavesImageToPhotos() async { await saveLive(10425, "Photo") }

    /// However else a page might reach a media file, it is saved and never shown.
    @MainActor private func saveForm(_ form: String, _ kind: String) async {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://memes.marcomiralles.com/v/8330", "-tydbSaveLinger", "20", "-tydbSaveForm", form]
        app.launch()
        let button = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == 'Reach media'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        try? await Task.sleep(for: .seconds(2))
        await tapSaveAndCheckPhotos(app, button, kind, shot: "form-\(form)")
        XCTAssertTrue(app.webViews.links["Download"].firstMatch.exists, "the feed was navigated away")
    }
    @MainActor func testWindowOpenSaves() async { await saveForm("window.open", "Video") }
    @MainActor func testLocationSaves() async { await saveForm("location", "Video") }
    @MainActor func testPlainBlankAnchorSaves() async { await saveForm("anchor", "Video") }
    @MainActor func testMediaKnownOnlyByItsTypeSaves() async { await saveForm("mime", "Photo") }

    /// Holding Save used to open the file in a browser through iOS's link preview.
    func testLongPressOnSaveStaysInApp() {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://memes.marcomiralles.com/v/8330", "-tydbSaveLinger", "20"]
        app.launch()
        let download = app.webViews.links["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 30)); sleep(2)
        download.press(forDuration: 1.2)
        sleep(2)
        shot("5-long-press")
        XCTAssertFalse(app.buttons["Open Link"].exists, "link preview menu came up")
        XCTAssertTrue(pill(app).exists, "a long press did not save")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Scrolling to a video starts playback at the beginning (< 1.5s) instead of jumping to a wall-clock offset,
    /// and scrubbing is not yanked back by the 2-second sync interval.
    func testVideoStartsFromBeginningAndScrubs() {
        let app = XCUIApplication()
        app.launchArguments = ["-tydbFeed", "web", "-tydbHome", "https://memes.marcomiralles.com/v/8330"]
        app.launch()
        let probe = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'videoStart='")).firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 25), "video probe did not appear")
        sleep(2)
        shot("8-video-start")
        let firstLabel = probe.label
        let firstVal = Double(firstLabel.components(separatedBy: "|").first?.replacingOccurrences(of: "videoStart=", with: "") ?? "99") ?? 99
        XCTAssertLessThan(firstVal, 1.5, "first video jumped ahead on start: \(firstLabel)")

        // Tap video to attach native controls, then drag the scrub bar horizontally.
        let web = app.webViews.firstMatch
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        sleep(1)
        shot("9a-controls-shown")
        // Drag the scrub bar (near bottom of video at y=535 -> dy=0.612) left to the start of the track (dx=0.55 -> dx=0.16)
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.612))
            .press(forDuration: 0.15, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.612)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(3)
        shot("9b-after-scrub-drag")
        let scrubLabel = probe.label
        try? scrubLabel.write(toFile: "/tmp/tydb-shots/scrub-probe.txt", atomically: true, encoding: .utf8)
        XCTAssertTrue(scrubLabel.contains("seeked@"), "scrub drag did not seek video: \(scrubLabel)")
        XCTAssertTrue(scrubLabel.contains("lane=none"), "scrub drag triggered lane branch: \(scrubLabel)")
        let tAfterScrub = Double(scrubLabel.components(separatedBy: "|").first(where: { $0.hasPrefix("t=") })?.replacingOccurrences(of: "t=", with: "") ?? "99") ?? 99
        XCTAssertLessThan(tAfterScrub, 4.0, "video was yanked back after scrub: \(scrubLabel)")

        // Swipe up to scroll to the next video in the feed and verify it also starts at the beginning.
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            .press(forDuration: 0.05, thenDragTo: web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        sleep(3)
        shot("10-second-video-start")
        let nextLabel = probe.label
        XCTAssertTrue(nextLabel.contains("idx=1"), "did not scroll to second video: \(nextLabel)")
        let nextVal = Double(nextLabel.components(separatedBy: "|").first?.replacingOccurrences(of: "videoStart=", with: "") ?? "99") ?? 99
        XCTAssertLessThan(nextVal, 1.5, "scrolled-to video jumped ahead on start: \(nextLabel)")
    }
}
