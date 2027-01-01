import Foundation

// MARK: - Data Model

/// Full payload returned by `GET /api/wrapped` (mirrors `getWrapped()` in `lib/wrapped.ts`).
public struct WrappedData: Codable, Hashable, Sendable {
    public var year: Int
    public var total: Int
    public var totalBefore: Int
    public var first: DatedClip
    public var last: DatedClip
    public var cover: [Int]
    public var months: [MonthCount]
    public var biggestDay: BiggestDay
    public var hours: [Int]
    public var streak: Streak
    public var subjects: [Subject]
    public var character: CharacterSpotlight
    public var songs: Songs
    public var posters: [Poster]
    public var shipped: Int

    public init(
        year: Int,
        total: Int,
        totalBefore: Int,
        first: DatedClip,
        last: DatedClip,
        cover: [Int],
        months: [MonthCount],
        biggestDay: BiggestDay,
        hours: [Int],
        streak: Streak,
        subjects: [Subject],
        character: CharacterSpotlight,
        songs: Songs,
        posters: [Poster],
        shipped: Int
    ) {
        self.year = year
        self.total = total
        self.totalBefore = totalBefore
        self.first = first
        self.last = last
        self.cover = cover
        self.months = months
        self.biggestDay = biggestDay
        self.hours = hours
        self.streak = streak
        self.subjects = subjects
        self.character = character
        self.songs = songs
        self.posters = posters
        self.shipped = shipped
    }

    public struct DatedClip: Codable, Hashable, Sendable, Identifiable {
        public var id: Int
        public var title: String
        public var mediaType: WrappedClip.MediaType
        public var fileName: String
        /// Local Eastern timestamp formatted `YYYY-MM-DD HH:MM`.
        public var at: String

        public var clip: WrappedClip {
            WrappedClip(id: id, title: title, mediaType: mediaType, fileName: fileName)
        }

        public init(
            id: Int,
            title: String,
            mediaType: WrappedClip.MediaType,
            fileName: String,
            at: String
        ) {
            self.id = id
            self.title = title
            self.mediaType = mediaType
            self.fileName = fileName
            self.at = at
        }
    }

    public struct MonthCount: Codable, Hashable, Sendable, Identifiable {
        /// `YYYY-MM`
        public var month: String
        public var count: Int

        public var id: String { month }

        public init(month: String, count: Int) {
            self.month = month
            self.count = count
        }
    }

    public struct BiggestDay: Codable, Hashable, Sendable {
        /// `YYYY-MM-DD`
        public var date: String
        /// `HH:MM` (24-hour, Eastern time)
        public var from: String
        /// `HH:MM` (24-hour, Eastern time)
        public var to: String
        public var ids: [Int]

        public init(date: String, from: String, to: String, ids: [Int]) {
            self.date = date
            self.from = from
            self.to = to
            self.ids = ids
        }
    }

    public struct Streak: Codable, Hashable, Sendable {
        public var days: Int
        /// `YYYY-MM-DD`
        public var from: String
        /// `YYYY-MM-DD`
        public var to: String

        public init(days: Int, from: String, to: String) {
            self.days = days
            self.from = from
            self.to = to
        }
    }

    public struct Subject: Codable, Hashable, Sendable, Identifiable {
        public var label: String
        public var count: Int
        public var before: Int

        public var id: String { label }

        public init(label: String, count: Int, before: Int) {
            self.label = label
            self.count = count
            self.before = before
        }
    }

    public struct CharacterSpotlight: Codable, Hashable, Sendable {
        public var name: String
        public var count: Int
        public var before: Int
        public var clips: [WrappedClip]

        public init(name: String, count: Int, before: Int, clips: [WrappedClip]) {
            self.name = name
            self.count = count
            self.before = before
            self.clips = clips
        }
    }

    public struct Songs: Codable, Hashable, Sendable {
        public var recognised: Int
        public var title: String?
        public var artist: String?
        public var clips: [WrappedClip]

        public init(recognised: Int, title: String?, artist: String?, clips: [WrappedClip]) {
            self.recognised = recognised
            self.title = title
            self.artist = artist
            self.clips = clips
        }
    }

    public struct Poster: Codable, Hashable, Sendable, Identifiable {
        public var name: String
        public var count: Int

        public var id: String { name }

        public init(name: String, count: Int) {
            self.name = name
            self.count = count
        }
    }
}

/// One clip referenced in Wrapped slides (`WrappedClip` in `lib/wrapped.ts`).
public struct WrappedClip: Codable, Hashable, Sendable, Identifiable {
    public enum MediaType: String, Codable, Hashable, Sendable {
        case image
        case video
    }

    public var id: Int
    public var title: String
    public var mediaType: MediaType
    public var fileName: String

    public var isVideo: Bool { mediaType == .video }
    public var mediaURL: URL { MediaCDN.media(id: String(id), fileName: fileName) }
    public var thumbnailURL: URL { MediaCDN.thumbnail(id: String(id)) }

    public init(id: Int, title: String, mediaType: MediaType, fileName: String) {
        self.id = id
        self.title = title
        self.mediaType = mediaType
        self.fileName = fileName
    }
}

// MARK: - API Client

public enum WrappedAPI {
    public enum APIError: Error, LocalizedError, Sendable {
        case badStatus(Int)
        case emptyPayload

        public var errorDescription: String? {
            switch self {
            case .badStatus(let code): "Server returned HTTP \(code)."
            case .emptyPayload: "No Wrapped data is available yet."
            }
        }
    }

    /// Fetches `GET /api/wrapped` from tyDB.
    public static func fetch(
        base: URL = TyDBSite.origin,
        session: URLSession = TyDBSite.session
    ) async throws -> WrappedData {
        var request = URLRequest(
            url: URL(string: "/api/wrapped", relativeTo: base)!.absoluteURL,
            timeoutInterval: 15
        )
        request.setValue("tyDB-iOS/2", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError.badStatus(code)
        }
        if data.isEmpty || String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "null" {
            throw APIError.emptyPayload
        }
        return try JSONDecoder().decode(WrappedData.self, from: data)
    }
}

// MARK: - Formatting Helpers (components/wrapped/format.ts)

public enum WrappedFormat {
    private static let months = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]

    /// `"2026-09"` or `"2026-09-19"` -> `"September 2026"` (or `"September"` when `withYear == false`).
    public static func monthName(_ date: String, withYear: Bool = true) -> String {
        guard date.count >= 7 else { return date }
        let year = String(date.prefix(4))
        let monthStart = date.index(date.startIndex, offsetBy: 5)
        let monthEnd = date.index(date.startIndex, offsetBy: 7)
        guard let monthIndex = Int(date[monthStart..<monthEnd]), (1...12).contains(monthIndex) else {
            return date
        }
        let name = months[monthIndex - 1]
        return withYear ? "\(name) \(year)" : name
    }

    /// `"2026-09-19 …"` -> `"September 19"`.
    public static func dayName(_ date: String) -> String {
        guard date.count >= 10 else { return date }
        let dayStart = date.index(date.startIndex, offsetBy: 8)
        let dayEnd = date.index(date.startIndex, offsetBy: 10)
        guard let day = Int(date[dayStart..<dayEnd]) else { return date }
        return "\(monthName(date, withYear: false)) \(day)"
    }

    /// `15` -> `"3pm"`, `0` -> `"12am"`, `12` -> `"12pm"`.
    public static func hourName(_ hour: Int) -> String {
        let normalized = ((hour % 24) + 24) % 24
        let display = normalized % 12 == 0 ? 12 : normalized % 12
        return "\(display)\(normalized < 12 ? "am" : "pm")"
    }

    /// `"03:28"` -> `"3:28am"`, `"15:05"` -> `"3:05pm"`.
    public static func timeName(_ time: String) -> String {
        guard time.count >= 2, let hour = Int(time.prefix(2)) else { return time }
        let normalized = ((hour % 24) + 24) % 24
        let display = normalized % 12 == 0 ? 12 : normalized % 12
        let rest = String(time.dropFirst(2))
        return "\(display)\(rest)\(normalized < 12 ? "am" : "pm")"
    }

    /// `Math.round((100 * part) / whole) + "%"`
    public static func percent(_ part: Int, _ whole: Int) -> String {
        guard whole > 0 else { return "0%" }
        let value = Int((Double(100 * part) / Double(whole)).rounded(.toNearestOrAwayFromZero))
        return "\(value)%"
    }

    /// Formats an integer with US grouping separators (`1,428`), matching `toLocaleString('en-US')`.
    public static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }
}

// MARK: - Features Shipped (components/wrapped/features.tsx)

public struct WrappedFeatureMonth: Hashable, Sendable, Identifiable {
    public struct Drop: Hashable, Sendable, Identifiable {
        public let day: Int
        public let name: String
        public var id: String { "\(day)-\(name)" }

        public init(day: Int, name: String) {
            self.day = day
            self.name = name
        }
    }

    public let month: String
    public let drops: [Drop]
    public var id: String { month }

    public init(month: String, drops: [Drop]) {
        self.month = month
        self.drops = drops
    }

    /// When each feature landed on `main`, from Marco's git history.
    public static let all2026: [WrappedFeatureMonth] = [
        .init(month: "July", drops: [
            .init(day: 22, name: "Backend rewritten in TypeScript"),
            .init(day: 31, name: "Media served from Cloudflare"),
        ]),
        .init(month: "August", drops: [
            .init(day: 5, name: "Search by how it looks"),
            .init(day: 17, name: "The homepage becomes a feed"),
        ]),
        .init(month: "September", drops: [
            .init(day: 11, name: "Auto-scroll"),
            .init(day: 22, name: "Instagram DMs go straight in"),
            .init(day: 24, name: "/request, built by Claude"),
        ]),
        .init(month: "October", drops: [
            .init(day: 4, name: "Splash page"),
            .init(day: 7, name: "Swipe for similar memes"),
            .init(day: 7, name: "The analysis lab"),
            .init(day: 17, name: "Flagging and review mode"),
            .init(day: 28, name: "The walkable 3D gallery"),
        ]),
        .init(month: "November", drops: [
            .init(day: 14, name: "Video scrubbing"),
        ]),
        .init(month: "December", drops: [
            .init(day: 13, name: "Immersive view"),
            .init(day: 22, name: "iOS widget"),
            .init(day: 27, name: "Likes"),
            .init(day: 27, name: "Smart captions"),
        ]),
    ]
}

// MARK: - Offline Fixture

public extension WrappedData {
    /// Realistic offline sample covering all 11 slides for previews, fixture mode, and unit tests.
    static let fixture = WrappedData(
        year: 2026,
        total: 1428,
        totalBefore: 980,
        first: DatedClip(
            id: 10001,
            title: "Orange cat stares directly into the camera for twelve seconds",
            mediaType: .video,
            fileName: "first-cat.mp4",
            at: "2026-01-04 19:12"
        ),
        last: DatedClip(
            id: 11428,
            title: "New Year countdown interrupted by SpongeBob foghorn",
            mediaType: .video,
            fileName: "nye-spongebob.mp4",
            at: "2026-12-31 23:41"
        ),
        cover: Array(10001...10060),
        months: [
            // 2025
            .init(month: "2025-01", count: 54),
            .init(month: "2025-02", count: 62),
            .init(month: "2025-03", count: 78),
            .init(month: "2025-04", count: 71),
            .init(month: "2025-05", count: 84),
            .init(month: "2025-06", count: 68),
            .init(month: "2025-07", count: 90),
            .init(month: "2025-08", count: 95),
            .init(month: "2025-09", count: 102),
            .init(month: "2025-10", count: 98),
            .init(month: "2025-11", count: 86),
            .init(month: "2025-12", count: 92),
            // 2026 (sums to 1428; September is peak at 214)
            .init(month: "2026-01", count: 68),
            .init(month: "2026-02", count: 74),
            .init(month: "2026-03", count: 92),
            .init(month: "2026-04", count: 88),
            .init(month: "2026-05", count: 105),
            .init(month: "2026-06", count: 96),
            .init(month: "2026-07", count: 118),
            .init(month: "2026-08", count: 144),
            .init(month: "2026-09", count: 214),
            .init(month: "2026-10", count: 176),
            .init(month: "2026-11", count: 121),
            .init(month: "2026-12", count: 132),
        ],
        biggestDay: BiggestDay(
            date: "2026-09-19",
            from: "00:14",
            to: "23:52",
            ids: Array(10700..<10734)
        ),
        hours: [
            84, 72, 58, 41, 29, 22,  // 12am - 5am (306 => 21%)
            18, 19, 28, 36, 48, 56,  // 6am - 11am
            64, 71, 68, 75, 82, 88,  // 12pm - 5pm
            75, 80, 88, 93, 82, 51   // 6pm - 11pm (sums to 1428)
        ],
        streak: Streak(days: 29, from: "2026-09-02", to: "2026-09-30"),
        subjects: [
            .init(label: "Cats", count: 164, before: 88),
            .init(label: "Dogs", count: 98, before: 74),
            .init(label: "Anime", count: 82, before: 65),
            .init(label: "SpongeBob", count: 67, before: 52),
            .init(label: "Minecraft", count: 59, before: 49),
            .init(label: "Family Guy", count: 51, before: 44),
            .init(label: "Rap", count: 43, before: 39),
            .init(label: "Fortnite", count: 12, before: 47),
        ],
        character: CharacterSpotlight(
            name: "Jensen Huang",
            count: 14,
            before: 1,
            clips: [
                WrappedClip(id: 10941, title: "Jensen Huang pulls a GPU out of the oven", mediaType: .video, fileName: "jensen-oven.mp4"),
                WrappedClip(id: 10976, title: "Jensen leather jacket keynote remix", mediaType: .video, fileName: "jensen-jacket.mp4"),
                WrappedClip(id: 10752, title: "Jensen Huang sings karaoke at the studio", mediaType: .video, fileName: "jensen-karaoke.mp4"),
            ]
        ),
        songs: Songs(
            recognised: 184,
            title: "Baka Mitai",
            artist: "Takaya Kuroda",
            clips: [
                WrappedClip(id: 10749, title: "Deepfake studio take one", mediaType: .video, fileName: "studio-1.mp4"),
                WrappedClip(id: 10748, title: "Deepfake studio take two", mediaType: .video, fileName: "studio-2.mp4"),
                WrappedClip(id: 10752, title: "Jensen Huang sings karaoke at the studio", mediaType: .video, fileName: "jensen-karaoke.mp4"),
            ]
        ),
        posters: [
            .init(name: "Instagram DMs + the iOS app", count: 612),
            .init(name: "Marco", count: 384),
            .init(name: "Theo", count: 219),
            .init(name: "Alex", count: 138),
            .init(name: "Somebody", count: 75),
        ],
        shipped: 18
    )
}
