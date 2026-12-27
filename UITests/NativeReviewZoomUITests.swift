import XCTest

/// Review mode and the immersive zoom, with real touches on the fixtures.
@MainActor
final class NativeReviewZoomUITests: NativeUITestCase {
    private var zoom: Double { Double(state["zoom"] ?? "") ?? 0 }
    private func label(_ id: String) -> String { find(id).label }

    func testReviewModeFromTheHeader() {
        launchNative()
        shot("review-0-before")
        find("chrome.random").press(forDuration: 2.4)
        wait("review mode") { $0["library"] == "review" && $0["active"] == "freview-0" && $0["playing"] == "1" }
        shot("review-1-first")
        XCTAssertEqual(label("chrome.flagReason"), "flagged by Theo")
        XCTAssertEqual(label("chrome.reviewCount"), "count: 12")
        XCTAssertFalse(onScreen("chrome.flag"))

        tap("chrome.delete")
        XCTAssertEqual(find("chrome.undoVote").label, "deleted · undo")
        shot("review-2-deleted")
        XCTAssertEqual(state["active"], "freview-0", "stays put without Autoplay")
        XCTAssertTrue(app.staticTexts["count: 11"].firstMatch.waitForExistence(timeout: 4))
        tap("chrome.undoVote")
        XCTAssertTrue(app.staticTexts["count: 12"].firstMatch.waitForExistence(timeout: 4))
        tap("chrome.keep")
        XCTAssertEqual(find("chrome.undoVote").label, "kept · undo")

        swipe(0, -0.5)
        wait("the next one") { $0["active"] == "freview-1" }
        XCTAssertEqual(label("chrome.flagReason"), "flagged by user")
        swipe(0, -0.5)
        wait("the third") { $0["active"] == "freview-2" }
        shot("review-3-names-and-check")

        // Immersive: small, in the flag's place.
        mediaCenter().press(forDuration: 0.6)
        wait("immersive") { $0["immersive"] == "1" }
        shot("review-4-immersive")
        at(0.31, 0.67).tap()        // where "keep" is in normal mode: only the picture is there now
        wait("a tap on the picture") { $0["paused"] == "1" }
        tap("chrome.immersiveKeep")
        XCTAssertEqual(find("chrome.immersiveUndoVote").label, "kept · undo")
        mediaCenter().press(forDuration: 0.6)
        wait("normal again") { $0["immersive"] == "0" }

        tap("chrome.exitReview")
        wait("the feed as it was") { $0["library"] == "main" && $0["active"] == "fmain-0" && $0["playing"] == "1" }
        shot("review-5-after")
        tap("chrome.random")
        XCTAssertEqual(state["library"], "main", "a tap is a tap")
    }

    func testReviewModeFromTheTitleAndTheWordmark() {
        launchNative()
        tap("chrome.topic")
        wait("side lane") { $0["depth"] == "1" }
        find("chrome.anchorLabel").press(forDuration: 2.4)
        wait("review mode from the title") { $0["library"] == "review" }
        tap("chrome.exitReview")
        wait("back in the lane") { $0["library"] == "main" && $0["depth"] == "1" }

        tap("chrome.topics")
        find("chrome.wordmark").press(forDuration: 1.2)
        XCTAssertEqual(state["library"], "main", "too short a hold")
        find("chrome.wordmark").press(forDuration: 2.4)
        wait("review mode from the wordmark") { $0["library"] == "review" && $0["active"] == "freview-0" }
        // A decision with Autoplay on moves on by itself.
        openMenuItem("Autoplay")
        tap("chrome.keep")
        wait("moved on") { $0["active"] == "freview-1" }
    }

    func testZoomVideoAndImage() {
        launchNative()
        let window = app.windows.firstMatch
        window.pinch(withScale: 2, velocity: 2)
        XCTAssertEqual(zoom, 1, "only in immersive mode")

        mediaCenter().press(forDuration: 0.6)
        wait("immersive") { $0["immersive"] == "1" }
        sleep(1)
        window.pinch(withScale: 2.5, velocity: 2.5)
        wait("zoomed, still playing") { (Double($0["zoom"] ?? "") ?? 0) > 1.5 && $0["playing"] == "1" && $0["immersive"] == "1" }
        shot("zoom-1-video")
        swipe(0, -0.5)
        swipe(-0.5, 0)
        sleep(1)
        XCTAssertEqual(state["active"], "fmain-0", "one finger moves the video, not the feed")
        XCTAssertGreaterThan(zoom, 1.5)
        shot("zoom-2-panned")
        at(0.5, 0.4).tap()
        wait("a tap still pauses") { $0["paused"] == "1" }
        at(0.5, 0.4).tap()
        wait("and plays") { $0["paused"] == "0" }

        window.pinch(withScale: 0.2, velocity: -3)
        wait("back at 1x") { $0["zoom"] == "1.00" }
        sleep(1)
        shot("zoom-3-back")
        for n in 1...4 {
            swipe(0, -0.5)
            wait("swiping works again, to \(n)") { $0["index"] == "\(n)" }
        }
        // The fifth is a picture.
        sleep(1)
        window.pinch(withScale: 3, velocity: 3)
        wait("picture zoomed", timeout: 6) { (Double($0["zoom"] ?? "") ?? 0) > 1.5 }
        shot("zoom-4-image")
        at(0.5, 0.4).press(forDuration: 0.6)
        wait("a hold leaves, at 1x") { $0["immersive"] == "0" && $0["zoom"] == "1.00" }
        sleep(1)
        shot("zoom-5-left")
        swipe(0, 0.5)
        wait("and up again") { $0["index"] == "3" }
    }

    func testLikesAndTheTopTopic() {
        launchNative(["-tydbLikedIDs", "()"])     // nothing liked yet
        shot("like-0")
        XCTAssertEqual(find("chrome.like").value as? String, "0 likes")
        tap("chrome.like")
        XCTAssertEqual(find("chrome.like").value as? String, "1 like")
        XCTAssertTrue(find("chrome.like").isSelected)
        shot("like-1")
        swipe(0, -0.5)
        wait("next") { $0["active"] == "fmain-1" }
        swipe(0, 0.5)
        wait("and back") { $0["active"] == "fmain-0" }
        XCTAssertEqual(find("chrome.like").value as? String, "1 like")
        mediaCenter().press(forDuration: 0.6)
        wait("immersive") { $0["immersive"] == "1" }
        sleep(1)
        shot("like-2-immersive")
        mediaCenter().press(forDuration: 0.6)
        wait("normal") { $0["immersive"] == "0" }

        tap("chrome.topics")
        sleep(1)
        let random = find("chrome.tag.Random").frame, top = find("chrome.tag.Top").frame
        XCTAssertGreaterThan(top.minX, random.maxX)
        XCTAssertLessThan(top.minX - random.maxX, 30, "right beside Random")
        shot("like-3-start")
        tap("chrome.tag.Top")
        wait("the top feed") { $0["anchor"] == "Top" && $0["active"] == "ftopictop-0" }
        sleep(1)
        XCTAssertEqual(find("chrome.like").value as? String, "5 likes")
        shot("like-4-top")
        swipe(0.6, 0)
        wait("Random is to the left") { $0["anchor"] == "-" }
    }
}
