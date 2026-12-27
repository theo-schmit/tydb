import XCTest
@testable import tyDB

final class NativeUICaptionTests: XCTestCase {
    private func item(_ t: String? = nil, original: String? = nil, song: String? = nil, artist: String? = nil, title: String? = nil) -> FeedItem {
        FeedItem(id: "1", mediaType: .video, fileName: "a.mp4", title: title, transcript: t, transcriptOriginal: original,
                 songTitle: song, songArtist: artist, url: URL(string: "https://x.test/a.mp4")!)
    }

    func testPlaceholderTranscriptsCountAsNone() {
        for s in ["No transcript available.", "none", "N/A", "(No spoken dialogue)", "Transcript not available", "  ", "", "No discernible speech."] {
            XCTAssertNil(Caption.spoken(s), s)
        }
        for s in ["[Music playing]", "No way he did that", "None of you are ready", "No, sit down."] {
            XCTAssertEqual(Caption.spoken(s), s)
        }
        let long = "No audio " + String(repeating: "x", count: 130)
        XCTAssertEqual(Caption.spoken(long), long)
    }

    func testOriginalNeedsAnEnglishTranscript() {
        XCTAssertNil(Caption.transcripts(item(nil, original: "hola")))
        XCTAssertNil(Caption.transcripts(item("hi", original: "none"))?.original)
        XCTAssertEqual(Caption.transcripts(item("hi", original: "hola"))?.original, "hola")
    }

    func testSongTitleAndLanguage() {
        XCTAssertNil(Caption.song(item(song: "A")))
        XCTAssertEqual(Caption.song(item(song: "A", artist: "B")), "A by B")
        XCTAssertEqual(Caption.title(item()), "Processing...")
        XCTAssertEqual(Caption.languageName("es"), "Spanish")
        XCTAssertEqual(Caption.languageName("Spanish"), "Spanish")
        XCTAssertNil(Caption.languageName(nil))
    }

    func testMarkdownKeepsLinesAndDropsAsterisks() {
        XCTAssertEqual(String(Caption.markdown("A **b**\n\nc").characters), "A b\n\nc")
        XCTAssertEqual(String(Caption.markdown("3 * 4 ** 5").characters), "3 * 4 ** 5")
    }

    @MainActor func testFaithfulGeometryMatchesTheSite() {
        // The web shots: 393x852 with no safe area. Media top 47, height 537; 77 with a topic line.
        let size = CGSize(width: 393, height: 852)
        let r = FaithfulLayout.mediaRect(in: size, safeTop: 0, anchored: false)
        XCTAssertEqual(r.minY, 47); XCTAssertEqual(r.height, 537, accuracy: 0.5); XCTAssertEqual(r.width, 373)
        XCTAssertEqual(FaithfulLayout.mediaRect(in: size, safeTop: 0, anchored: true).minY, 77)
        // iPhone SE: the text keeps its 210pt.
        let se = FaithfulLayout.mediaRect(in: CGSize(width: 375, height: 667), safeTop: 20, anchored: true)
        XCTAssertEqual(667 - se.maxY, 210, accuracy: 0.5)
    }

    @MainActor func testChromeStylePersistsAndLiveChromeFollows() {
        let settings = NativeSettings.shared, was = settings.chromeStyle
        defer { settings.chromeStyle = was }
        let live = ChromeFactory.live(), state = FeedHeaderState(), size = CGSize(width: 402, height: 874)
        for (style, inMedia) in [(ChromeStyle.native, false), (.faithful, true)] {
            let changed = expectation(description: "observable")
            changed.assertForOverFulfill = false
            settings.chromeStyle = style == .native ? .faithful : .native
            withObservationTracking { _ = settings.chromeStyle } onChange: { changed.fulfill() }
            settings.chromeStyle = style
            wait(for: [changed], timeout: 1)
            XCTAssertEqual(UserDefaults.standard.string(forKey: "tydbChromeStyle"), style.rawValue)
            XCTAssertEqual(live.placement(in: size, safeArea: .zero, state: state).controlsInMedia, inMedia)
        }
    }

    @MainActor func testFlagIsSentOncePerItem() {
        var sent = 0
        var actions = FeedActions(); actions.flag = { _ in sent += 1 }
        let store = FlagStore(), i = item()
        store.flag(i, actions); store.flag(i, actions)
        XCTAssertEqual(sent, 1); XCTAssertTrue(store.flagged.contains("1"))
    }
}
