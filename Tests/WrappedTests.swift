import XCTest
@testable import tyDB

final class WrappedTests: XCTestCase {
    func testDecodesFullWrappedPayload() throws {
        let json = """
        {
          "year": 2026,
          "total": 1428,
          "totalBefore": 980,
          "first": {
            "id": 10001,
            "title": "First meme",
            "mediaType": "video",
            "fileName": "first.mp4",
            "at": "2026-01-04 19:12"
          },
          "last": {
            "id": 11428,
            "title": "Last meme",
            "mediaType": "image",
            "fileName": "last.jpg",
            "at": "2026-12-31 23:41"
          },
          "cover": [10001, 10002, 10003],
          "months": [
            { "month": "2025-12", "count": 92 },
            { "month": "2026-01", "count": 68 },
            { "month": "2026-09", "count": 214 }
          ],
          "biggestDay": {
            "date": "2026-09-19",
            "from": "00:14",
            "to": "23:52",
            "ids": [10700, 10701, 10702]
          },
          "hours": [84, 72, 58, 41, 29, 22, 18, 19, 28, 36, 48, 56, 64, 71, 68, 75, 82, 88, 91, 96, 104, 109, 98, 69],
          "streak": {
            "days": 29,
            "from": "2026-09-02",
            "to": "2026-09-30"
          },
          "subjects": [
            { "label": "Cats", "count": 164, "before": 88 },
            { "label": "Fortnite", "count": 12, "before": 47 }
          ],
          "character": {
            "name": "Jensen Huang",
            "count": 14,
            "before": 1,
            "clips": [
              { "id": 10941, "title": "Oven", "mediaType": "video", "fileName": "oven.mp4" }
            ]
          },
          "songs": {
            "recognised": 184,
            "title": "Baka Mitai",
            "artist": "Takaya Kuroda",
            "clips": [
              { "id": 10749, "title": "Take 1", "mediaType": "video", "fileName": "t1.mp4" }
            ]
          },
          "posters": [
            { "name": "Instagram DMs + the iOS app", "count": 612 },
            { "name": "Marco", "count": 384 }
          ],
          "shipped": 18
        }
        """

        let decoded = try JSONDecoder().decode(WrappedData.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.year, 2026)
        XCTAssertEqual(decoded.total, 1428)
        XCTAssertEqual(decoded.totalBefore, 980)
        XCTAssertEqual(decoded.first.id, 10001)
        XCTAssertEqual(decoded.first.at, "2026-01-04 19:12")
        XCTAssertEqual(decoded.first.clip.mediaURL, MediaCDN.media(id: "10001", fileName: "first.mp4"))
        XCTAssertEqual(decoded.first.clip.thumbnailURL, MediaCDN.thumbnail(id: "10001"))
        XCTAssertEqual(decoded.last.mediaType, .image)
        XCTAssertEqual(decoded.cover, [10001, 10002, 10003])
        XCTAssertEqual(decoded.months.count, 3)
        XCTAssertEqual(decoded.biggestDay.date, "2026-09-19")
        XCTAssertEqual(decoded.biggestDay.ids, [10700, 10701, 10702])
        XCTAssertEqual(decoded.hours.count, 24)
        XCTAssertEqual(decoded.streak.days, 29)
        XCTAssertEqual(decoded.subjects.first?.label, "Cats")
        XCTAssertEqual(decoded.character.name, "Jensen Huang")
        XCTAssertEqual(decoded.character.clips.count, 1)
        XCTAssertEqual(decoded.songs.recognised, 184)
        XCTAssertEqual(decoded.songs.title, "Baka Mitai")
        XCTAssertEqual(decoded.songs.artist, "Takaya Kuroda")
        XCTAssertEqual(decoded.posters.first?.name, "Instagram DMs + the iOS app")
        XCTAssertEqual(decoded.shipped, 18)
    }

    func testFormatHelpersMatchWebBehavior() {
        // monthName
        XCTAssertEqual(WrappedFormat.monthName("2026-09"), "September 2026")
        XCTAssertEqual(WrappedFormat.monthName("2026-09-19"), "September 2026")
        XCTAssertEqual(WrappedFormat.monthName("2026-01", withYear: false), "January")
        XCTAssertEqual(WrappedFormat.monthName("2026-12-31", withYear: false), "December")

        // dayName
        XCTAssertEqual(WrappedFormat.dayName("2026-09-19"), "September 19")
        XCTAssertEqual(WrappedFormat.dayName("2026-01-04 19:12"), "January 4")

        // hourName
        XCTAssertEqual(WrappedFormat.hourName(0), "12am")
        XCTAssertEqual(WrappedFormat.hourName(1), "1am")
        XCTAssertEqual(WrappedFormat.hourName(11), "11am")
        XCTAssertEqual(WrappedFormat.hourName(12), "12pm")
        XCTAssertEqual(WrappedFormat.hourName(15), "3pm")
        XCTAssertEqual(WrappedFormat.hourName(23), "11pm")

        // timeName
        XCTAssertEqual(WrappedFormat.timeName("00:14"), "12:14am")
        XCTAssertEqual(WrappedFormat.timeName("03:28"), "3:28am")
        XCTAssertEqual(WrappedFormat.timeName("12:00"), "12:00pm")
        XCTAssertEqual(WrappedFormat.timeName("15:42"), "3:42pm")
        XCTAssertEqual(WrappedFormat.timeName("23:52"), "11:52pm")

        // percent
        XCTAssertEqual(WrappedFormat.percent(25, 100), "25%")
        XCTAssertEqual(WrappedFormat.percent(1, 3), "33%")
        XCTAssertEqual(WrappedFormat.percent(2, 3), "67%")
        XCTAssertEqual(WrappedFormat.percent(306, 1428), "21%")
        XCTAssertEqual(WrappedFormat.percent(0, 0), "0%")

        // number
        XCTAssertEqual(WrappedFormat.number(1428), "1,428")
    }

    func testFixtureInvariants() {
        let fixture = WrappedData.fixture
        XCTAssertEqual(fixture.year, 2026)
        XCTAssertEqual(fixture.cover.count, 60)
        XCTAssertEqual(fixture.hours.count, 24)
        XCTAssertEqual(fixture.hours.reduce(0, +), fixture.total)

        let yearMonths = fixture.months.filter { $0.month.hasPrefix("\(fixture.year)-") }
        XCTAssertEqual(yearMonths.count, 12)
        XCTAssertEqual(yearMonths.reduce(0) { $0 + $1.count }, fixture.total)

        XCTAssertFalse(fixture.biggestDay.ids.isEmpty)
        XCTAssertGreaterThanOrEqual(fixture.subjects.count, 7)
        XCTAssertEqual(fixture.subjects, fixture.subjects.sorted { $0.count > $1.count })
        XCTAssertEqual(fixture.character.clips.count, 3)
        XCTAssertEqual(fixture.songs.clips.count, 3)
        XCTAssertFalse(fixture.posters.isEmpty)
        XCTAssertEqual(fixture.posters.reduce(0) { $0 + $1.count }, fixture.total)
        XCTAssertEqual(WrappedFeatureMonth.all2026.count, 6)
    }
}
