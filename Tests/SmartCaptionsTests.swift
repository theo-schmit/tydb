import XCTest
@testable import tyDB

final class SmartCaptionsTests: XCTestCase {
    private func makeItem(
        id: String = "42",
        mediaType: FeedItem.MediaType = .video,
        hasCaptions: Bool? = false,
        hasSubtitles: Bool? = true
    ) -> FeedItem {
        FeedItem(
            id: id,
            mediaType: mediaType,
            fileName: mediaType == .video ? "clip.mp4" : "pic.jpg",
            hasCaptions: hasCaptions,
            hasSubtitles: hasSubtitles,
            url: URL(string: "https://media.marcomiralles.com/\(id)/clip.mp4")!
        )
    }

    @MainActor
    func testSmartCaptionsSettingPersistsInUserDefaults() {
        let defaults = UserDefaults.standard
        let original = NativeSettings.shared.smartCaptions
        defer { NativeSettings.shared.smartCaptions = original }

        NativeSettings.shared.smartCaptions = false
        XCTAssertFalse(defaults.bool(forKey: NativeSettings.smartCaptionsKey))

        NativeSettings.shared.smartCaptions = true
        XCTAssertTrue(defaults.bool(forKey: NativeSettings.smartCaptionsKey))

        NativeSettings.shared.smartCaptions = false
        XCTAssertFalse(defaults.bool(forKey: NativeSettings.smartCaptionsKey))
    }

    func testFeedItemDecodesHasCaptionsAndHasSubtitles() throws {
        let jsonFalse = """
        {
          "id": "101",
          "mediaType": "video",
          "fileName": "a.mp4",
          "hasCaptions": false,
          "hasSubtitles": true,
          "url": "https://media.marcomiralles.com/101/a.mp4"
        }
        """.data(using: .utf8)!
        let itemFalse = try JSONDecoder().decode(FeedItem.self, from: jsonFalse)
        XCTAssertEqual(itemFalse.hasCaptions, false)
        XCTAssertEqual(itemFalse.hasSubtitles, true)
        XCTAssertTrue(itemFalse.isEligibleForSmartCaptions)

        let jsonTrue = """
        {
          "id": "102",
          "mediaType": "video",
          "fileName": "b.mp4",
          "hasCaptions": true,
          "hasSubtitles": true,
          "url": "https://media.marcomiralles.com/102/b.mp4"
        }
        """.data(using: .utf8)!
        let itemTrue = try JSONDecoder().decode(FeedItem.self, from: jsonTrue)
        XCTAssertEqual(itemTrue.hasCaptions, true)
        XCTAssertFalse(itemTrue.isEligibleForSmartCaptions)

        // Older server omitting the new fields decodes cleanly with nil.
        let jsonLegacy = """
        {
          "id": "103",
          "mediaType": "video",
          "fileName": "c.mp4",
          "url": "https://media.marcomiralles.com/103/c.mp4"
        }
        """.data(using: .utf8)!
        let itemLegacy = try JSONDecoder().decode(FeedItem.self, from: jsonLegacy)
        XCTAssertNil(itemLegacy.hasCaptions)
        XCTAssertNil(itemLegacy.hasSubtitles)
        XCTAssertFalse(itemLegacy.isEligibleForSmartCaptions)
    }

    func testSuppressionWhenHasCaptionsTrueOrNilOrImageOrDisabled() {
        XCTAssertTrue(SubtitleLookup.shouldDisplay(enabled: true, item: makeItem(mediaType: .video, hasCaptions: false)))
        XCTAssertFalse(SubtitleLookup.shouldDisplay(enabled: false, item: makeItem(mediaType: .video, hasCaptions: false)))
        XCTAssertFalse(SubtitleLookup.shouldDisplay(enabled: true, item: makeItem(mediaType: .video, hasCaptions: true)))
        XCTAssertFalse(SubtitleLookup.shouldDisplay(enabled: true, item: makeItem(mediaType: .video, hasCaptions: nil)))
        XCTAssertFalse(SubtitleLookup.shouldDisplay(enabled: true, item: makeItem(mediaType: .image, hasCaptions: false)))
    }

    func testSubtitleCueLookupBinarySearch() {
        let raw = [
            SubtitleCue(start: 3.0, end: 5.0, text: "  Second line  "),
            SubtitleCue(start: 0.5, end: 2.0, text: "First line"),
            SubtitleCue(start: 2.0, end: 2.0, text: "Invalid zero-length"),
            SubtitleCue(start: 6.0, end: 7.5, text: "Third line"),
        ]
        let cues = SubtitleLookup.normalize(raw)
        XCTAssertEqual(cues.count, 3)
        XCTAssertEqual(cues[0].text, "First line")
        XCTAssertEqual(cues[1].text, "Second line")
        XCTAssertEqual(cues[2].text, "Third line")

        XCTAssertNil(SubtitleLookup.cue(at: -1.0, in: cues))
        XCTAssertNil(SubtitleLookup.cue(at: 0.2, in: cues))
        XCTAssertEqual(SubtitleLookup.cue(at: 0.5, in: cues)?.text, "First line")
        XCTAssertEqual(SubtitleLookup.cue(at: 1.999, in: cues)?.text, "First line")
        XCTAssertNil(SubtitleLookup.cue(at: 2.0, in: cues))
        XCTAssertNil(SubtitleLookup.cue(at: 2.5, in: cues))
        XCTAssertEqual(SubtitleLookup.cue(at: 3.0, in: cues)?.text, "Second line")
        XCTAssertEqual(SubtitleLookup.cue(at: 6.75, in: cues)?.text, "Third line")
        XCTAssertNil(SubtitleLookup.cue(at: 7.5, in: cues))
    }

    @MainActor
    func testSubtitleStoreLRUEvictionAndPrefetchGating() async {
        var fetchedIDs: [String] = []
        let store = SubtitleStore(capacity: 2) { id in
            await MainActor.run { fetchedIDs.append(id) }
            return [SubtitleCue(start: 0, end: 2, text: "Cue \(id)")]
        }

        // Prefetch skips items with hasCaptions == true, nil, images, or hasSubtitles == false.
        let eligible = makeItem(id: "1", mediaType: .video, hasCaptions: false, hasSubtitles: true)
        let burnedIn = makeItem(id: "2", mediaType: .video, hasCaptions: true, hasSubtitles: true)
        let unscanned = makeItem(id: "3", mediaType: .video, hasCaptions: nil, hasSubtitles: true)
        let noSubs = makeItem(id: "4", mediaType: .video, hasCaptions: false, hasSubtitles: false)
        let image = makeItem(id: "5", mediaType: .image, hasCaptions: false, hasSubtitles: true)

        store.prefetch([eligible, burnedIn, unscanned, noSubs, image], enabled: true)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(fetchedIDs, ["1"])
        XCTAssertEqual(store.cues(for: "1")?.first?.text, "Cue 1")

        // LRU eviction at capacity 2.
        store.store([SubtitleCue(start: 0, end: 1, text: "A")], for: "10")
        store.store([SubtitleCue(start: 0, end: 1, text: "B")], for: "20")
        // Touch "10" so "20" becomes oldest, then insert "30".
        _ = store.cues(for: "10")
        store.store([SubtitleCue(start: 0, end: 1, text: "C")], for: "30")

        XCTAssertNotNil(store.cues(for: "10"))
        XCTAssertNil(store.cues(for: "20"))
        XCTAssertNotNil(store.cues(for: "30"))
    }
}
