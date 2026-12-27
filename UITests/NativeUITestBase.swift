import XCTest

/// Shared base class and real-touch helpers for native feed UI tests (fixture mode, no network).
@MainActor
class NativeUITestCase: XCTestCase {
    var app: XCUIApplication!
    var shotsDir: String { ProcessInfo.processInfo.environment["TYDB_SHOTS"] ?? "/tmp/tydb-audit" }

    override func setUp() async throws {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
    }

    func launchNative(_ extra: [String] = [], waitForFirst: Bool = true, line: UInt = #line) {
        app = XCUIApplication()
        var args = ["-tydbFixtures", "1", "-tydbFeed", "native", "-tydbSharerNameAsked", "1"]
        if !extra.contains("-tydbAutoplay") { args += ["-tydbAutoplay", "0"] }
        args += extra
        app.launchArguments = args
        app.launch()
        if waitForFirst {
            wait("first video plays, with sound", line: line) { $0["active"] == "fmain-0" && $0["playing"] == "1" && $0["muted"] == "0" }
        }
    }

    var state: [String: String] {
        let s = app.staticTexts["engineDebug"].firstMatch.label
        return Dictionary(s.split(separator: " ").compactMap { p in
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }, uniquingKeysWith: { $1 })
    }

    func wait(_ what: String, timeout: Double = 15, line: UInt = #line, _ ok: ([String: String]) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        var s = [String: String]()
        repeat {
            s = state
            if ok(s) {
                XCTAssertLessThanOrEqual(Int(s["max"] ?? "9") ?? 9, 1, "two videos played at once: \(what)", line: line)
                return
            }
            usleep(50_000)
        } while Date() < end
        shot("FAIL-\(name.filter { $0.isLetter })-\(line)")
        XCTFail("\(what): \(s)", line: line)
    }

    func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: shotsDir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shotsDir)/\(name).png"))
    }

    /// Up to five pages exist at once; the one meant is the one on screen.
    func find(_ id: String, timeout: Double = 8, line: UInt = #line) -> XCUIElement {
        let q = app.descendants(matching: .any).matching(identifier: id)
        let end = Date().addingTimeInterval(timeout)
        repeat {
            let window = app.windows.firstMatch.frame
            if let e = q.allElementsBoundByIndex.first(where: { $0.exists && !$0.frame.isEmpty && window.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) { return e }
            usleep(100_000)
        } while Date() < end
        shot("MISSING-\(id)")
        XCTFail("\(id) is not on screen", line: line)
        return q.firstMatch
    }

    func onScreen(_ id: String) -> Bool {
        let window = app.windows.firstMatch.frame
        return app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
            .contains { $0.exists && !$0.frame.isEmpty && window.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }

    func isControlVisible(_ id: String) -> Bool {
        let window = app.windows.firstMatch.frame
        return app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
            .contains { $0.exists && $0.isHittable && !$0.frame.isEmpty && window.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }

    func gone(_ id: String, timeout: Double = 6, line: UInt = #line) {
        let end = Date().addingTimeInterval(timeout)
        while onScreen(id) {
            if Date() > end { shot("STILL-\(id)"); XCTFail("\(id) is still there", line: line); return }
            usleep(100_000)
        }
    }

    /// A touch at a spot of the element, by coordinate: XCUIElement.tap() may activate through accessibility instead.
    func tap(_ id: String, _ dx: CGFloat = 0.5, _ dy: CGFloat = 0.5, line: UInt = #line) {
        find(id, line: line).coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap()
    }

    func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func swipe(_ dx: CGFloat, _ dy: CGFloat, from: CGPoint = CGPoint(x: 0.5, y: 0.4), velocity: XCUIGestureVelocity = .fast) {
        at(from.x, from.y).press(forDuration: 0.01, thenDragTo: at(from.x + dx, from.y + dy), withVelocity: velocity, thenHoldForDuration: 0)
    }

    /// Center of the active media rect (works for portrait, square, and 16:9 landscape videos alike).
    func mediaCenter(immersive: Bool? = nil, line: UInt = #line) -> XCUICoordinate {
        let isImm = immersive ?? (state["immersive"] == "1")
        if isImm { return at(0.5, 0.4) }
        let window = app.windows.firstMatch
        let w = window.frame
        let headerBottom = find("chrome.topics", line: line).frame.maxY + 12
        let mediaBottom = find("chrome.caption", line: line).frame.minY - 10
        let midY = (headerBottom + mediaBottom) / 2
        return window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.midX, dy: midY))
    }

    /// Tap the bottom 54 pt strip of the media (normal) or screen (immersive) to reveal player controls without pausing.
    func revealControls(immersive: Bool? = nil, line: UInt = #line) {
        let isImm = immersive ?? (state["immersive"] == "1")
        let window = app.windows.firstMatch
        let w = window.frame
        let y: CGFloat
        if isImm {
            y = w.maxY - 48
        } else {
            // Caption starts 10 pt below media.maxY (FaithfulLayout.gutter); 22 pt above media.maxY is inside the 54 pt strip.
            let captionTop = find("chrome.caption", line: line).frame.minY
            y = captionTop - 32
        }
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.midX, dy: y)).tap()
        wait("strip tap reveals controls", timeout: 4, line: line) { $0["controls"] == "1" }
    }

    /// Open the native header menu and tap one of its items ("Autoplay", "Grid View", "Settings").
    func openMenuItem(_ title: String, line: UInt = #line) {
        tap("chrome.menu", line: line)
        let item = app.buttons[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "menu item '\(title)' did not appear", line: line)
        item.tap()
    }
}
