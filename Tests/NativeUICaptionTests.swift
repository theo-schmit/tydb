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
        // 393x852 with no safe area: 0pt top gap + 30pt header + 12pt gap -> media top 42, height 537; 72 with a topic line.
        let size = CGSize(width: 393, height: 852)
        let r = FaithfulLayout.mediaRect(in: size, safeTop: 0, anchored: false)
        XCTAssertEqual(r.minY, 42); XCTAssertEqual(r.height, 537, accuracy: 0.5); XCTAssertEqual(r.width, 373)
        XCTAssertEqual(FaithfulLayout.mediaRect(in: size, safeTop: 0, anchored: true).minY, 72)
        // iPhone SE: the text keeps its 210pt, less the title line when there is one (the media never resizes for it).
        for (anchored, text) in [(false, 210.0), (true, 180)] {
            let se = FaithfulLayout.mediaRect(in: CGSize(width: 375, height: 667), safeTop: 20, anchored: anchored)
            XCTAssertEqual(667 - se.maxY, text, accuracy: 0.5)
        }
    }

    @MainActor func testFlagIsSentOncePerItem() {
        var sent = 0
        var actions = FeedActions(); actions.flag = { _ in sent += 1 }
        let store = FlagStore(), i = item()
        store.flag(i, actions); store.flag(i, actions)
        XCTAssertEqual(sent, 1); XCTAssertTrue(store.flagged.contains("1"))
    }

    func testLinksArePlainWordsAndDatesAreShort() {
        let s = Caption.markdown("See https://a.test and [this](https://b.test), **bold**")
        XCTAssertTrue(s.runs.allSatisfy { $0.link == nil })
        XCTAssertEqual(String(s.characters), "See https://a.test and this, bold")
        XCTAssertNotNil(Caption.date("2026-08-04T12:00:00.000Z"))
        XCTAssertNotNil(Caption.date("2026-08-04T12:00:00Z"))
        XCTAssertNil(Caption.date("yesterday")); XCTAssertNil(Caption.date(nil))
    }

    @MainActor func testAFlagThatFailedGoesOutAndCanBeTriedAgain() {
        var sent = 0
        var actions = FeedActions(); actions.flag = { _ in sent += 1 }
        let store = FlagStore.shared, i = item()
        store.flag(i, actions); store.flag(i, actions)
        XCTAssertEqual(sent, 1); XCTAssertTrue(store.flagged.contains("1"))
        store.unflag("1"); XCTAssertFalse(store.flagged.contains("1"))
        store.flag(i, actions); XCTAssertEqual(sent, 2)
        store.unflag("1")
    }
}
