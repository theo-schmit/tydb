import AVFoundation
import SwiftUI

// MARK: - Palette & Shared Styling

private enum WrappedTheme {
    /// Ground color (`#000000`), matching `FEED_GROUND`.
    static let ground = Color.black
    /// Warm coral accent (`oklch(70% 0.15 30)`).
    static let accent = Color(red: 0.929, green: 0.461, blue: 0.394)
    static let barMuted = Color.white.opacity(0.35)
    static let pillBackground = Color.white.opacity(0.10)
    static let hairline = Color.white.opacity(0.20)
}

// MARK: - Audio Coordinator (one clip speaks at a time)

@Observable
@MainActor
private final class WrappedAudioCoordinator {
    var unmutedClipID: Int?

    func toggle(clipID: Int) {
        if unmutedClipID == clipID {
            unmutedClipID = nil
        } else {
            unmutedClipID = clipID
        }
    }

    func silenceAll() {
        unmutedClipID = nil
    }
}

// MARK: - Wrapped Screen

/// Native SwiftUI port of Marco's 2026 Wrapped (`components/wrapped/*`).
public struct WrappedScreen: View {
    public let onClose: () -> Void
    public let onOpenMeme: (String) -> Void
    public let initialData: WrappedData?

    @State private var data: WrappedData?
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var currentSlide: Int? = 0
    @State private var seenSlides: Set<Int> = [0]
    @State private var audio = WrappedAudioCoordinator()

    public init(
        onClose: @escaping () -> Void,
        onOpenMeme: @escaping (String) -> Void,
        initialData: WrappedData? = nil
    ) {
        self.onClose = onClose
        self.onOpenMeme = onOpenMeme
        self.initialData = initialData
    }

    public var body: some View {
        ZStack {
            WrappedTheme.ground.ignoresSafeArea()

            if let wrapped = data {
                WrappedDeck(
                    wrapped: wrapped,
                    currentSlide: $currentSlide,
                    seenSlides: $seenSlides,
                    audio: audio,
                    onClose: onClose,
                    onOpenMeme: onOpenMeme
                )
            } else if let error = loadError {
                errorView(message: error)
            } else {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            Inter.register()
            if data == nil, let initialData {
                data = initialData
            }
        }
        .task {
            guard data == nil, initialData == nil else { return }
            await load()
        }
        .onDisappear {
            audio.silenceAll()
        }
    }

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            data = try await WrappedAPI.fetch()
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 16) {
            Text("Couldn’t load Wrapped")
                .font(Inter.bold(24))
                .foregroundStyle(.white)
            Text(message)
                .font(Inter.regular(15))
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            HStack(spacing: 12) {
                Button("Try again") {
                    Task { await load() }
                }
                .font(Inter.medium(15))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.white, in: Capsule())

                Button("Close", action: onClose)
                    .font(Inter.medium(15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(WrappedTheme.pillBackground, in: Capsule())
                    .accessibilityIdentifier("chrome.wrappedClose")
            }
        }
    }
}

// MARK: - 11-Slide Vertical Pager

private struct WrappedDeck: View {
    let wrapped: WrappedData
    @Binding var currentSlide: Int?
    @Binding var seenSlides: Set<Int>
    let audio: WrappedAudioCoordinator
    let onClose: () -> Void
    let onOpenMeme: (String) -> Void

    private static let slideCount = 11

    private var activeIndex: Int { currentSlide ?? 0 }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    slideContainer(0) { CoverSlide(wrapped: wrapped) }
                    slideContainer(1) {
                        FirstAndLastSlide(
                            wrapped: wrapped,
                            isActive: activeIndex == 1,
                            audio: audio,
                            onOpenMeme: onOpenMeme
                        )
                    }
                    slideContainer(2) {
                        TimelineSlide(
                            months: wrapped.months,
                            year: wrapped.year,
                            hasEntered: seenSlides.contains(2)
                        )
                    }
                    slideContainer(3) {
                        BiggestDaySlide(
                            biggestDay: wrapped.biggestDay,
                            onOpenMeme: onOpenMeme
                        )
                    }
                    slideContainer(4) {
                        HoursSlide(
                            hours: wrapped.hours,
                            total: wrapped.total,
                            hasEntered: seenSlides.contains(4)
                        )
                    }
                    slideContainer(5) {
                        SubjectsSlide(
                            subjects: wrapped.subjects,
                            total: wrapped.total,
                            totalBefore: wrapped.totalBefore,
                            hasEntered: seenSlides.contains(5)
                        )
                    }
                    slideContainer(6) {
                        CharacterSlide(
                            year: wrapped.year,
                            character: wrapped.character,
                            isActive: activeIndex == 6,
                            audio: audio,
                            onOpenMeme: onOpenMeme
                        )
                    }
                    slideContainer(7) {
                        SongSlide(
                            songs: wrapped.songs,
                            isActive: activeIndex == 7,
                            audio: audio,
                            onOpenMeme: onOpenMeme
                        )
                    }
                    slideContainer(8) {
                        PostersSlide(
                            posters: wrapped.posters,
                            total: wrapped.total,
                            hasEntered: seenSlides.contains(8)
                        )
                    }
                    slideContainer(9) { FeaturesSlide() }
                    slideContainer(10) {
                        RecapSlide(wrapped: wrapped, onClose: onClose)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentSlide)
            .scrollIndicators(.hidden)
            .ignoresSafeArea()
            .onChange(of: currentSlide) { _, newValue in
                let idx = newValue ?? 0
                seenSlides.insert(idx)
                audio.silenceAll()
            }

            topChrome
        }
    }

    @ViewBuilder
    private func slideContainer<Content: View>(_ index: Int, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .containerRelativeFrame([.horizontal, .vertical])
            .clipped()
            .id(index)
    }

    private var topChrome: some View {
        VStack(alignment: .trailing, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(0..<Self.slideCount, id: \.self) { index in
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            currentSlide = index
                        }
                    } label: {
                        Capsule()
                            .fill(index <= activeIndex ? Color.white : Color.white.opacity(0.30))
                            .frame(height: 3)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Slide \(index + 1) of \(Self.slideCount)")
                    .accessibilityAddTraits(index == activeIndex ? .isSelected : [])
                }
            }

            Button(action: onClose) {
                SiteGlyph(d: SiteIcon.close, box: 25, weight: 2.0, size: 18)
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Wrapped")
            .accessibilityIdentifier("chrome.wrappedClose")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

// MARK: - Slide Typography Helpers

private struct SlideHeadline: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Inter.bold(34))
            .tracking(-1.0)
            .lineSpacing(1)
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SlideBody: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Inter.regular(17))
            .lineSpacing(4)
            .foregroundStyle(.white.opacity(0.70))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SlideLayout<Content: View>: View {
    var spacing: CGFloat = 22
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Spacer(minLength: 0)
            content()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 96)
        .padding(.bottom, 40)
    }
}

// MARK: - Slide 1: Cover

private struct CoverSlide: View {
    let wrapped: WrappedData
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 6)

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(wrapped.cover, id: \.self) { id in
                    WrappedThumb(id: id)
                }
            }
            .opacity(0.45)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
            .allowsHitTesting(false)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color.black.opacity(0.60), location: 0.55),
                    .init(color: .black, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 14) {
                Text("tyDB\nWrapped")
                    .font(Inter.bold(68))
                    .tracking(-3.0)
                    .lineSpacing(-6)
                    .foregroundStyle(.white)
                Text("\(String(wrapped.year)): \(WrappedFormat.number(wrapped.total)) memes, for better or worse.")
                    .font(Inter.regular(20))
                    .lineSpacing(4)
                    .foregroundStyle(.white.opacity(0.80))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 54)
        }
    }
}

// MARK: - Slide 2: First and Last

private struct FirstAndLastSlide: View {
    let wrapped: WrappedData
    let isActive: Bool
    let audio: WrappedAudioCoordinator
    let onOpenMeme: (String) -> Void

    var body: some View {
        SlideLayout {
            SlideHeadline(text: "It took until \(WrappedFormat.dayName(wrapped.first.at)) to post a single one")

            GeometryReader { geo in
                HStack(spacing: 14) {
                    WrappedClipCard(
                        clip: wrapped.first.clip,
                        caption: "First: \(WrappedFormat.dayName(wrapped.first.at))",
                        isSlideActive: isActive,
                        audio: audio,
                        onOpenMeme: onOpenMeme
                    )
                    WrappedClipCard(
                        clip: wrapped.last.clip,
                        caption: "Last: \(WrappedFormat.dayName(wrapped.last.at))",
                        isSlideActive: isActive,
                        audio: audio,
                        onOpenMeme: onOpenMeme
                    )
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: 360)
        }
    }
}

// MARK: - Slide 3: Timeline

private struct TimelineSlide: View {
    let months: [WrappedData.MonthCount]
    let year: Int
    let hasEntered: Bool

    @State private var allTime = false

    private struct CumulativeMonth: Identifiable {
        let month: String
        let count: Int
        let total: Int
        var id: String { month }
    }

    private var everything: [CumulativeMonth] {
        var running = 0
        return months.map { entry in
            running += entry.count
            return CumulativeMonth(month: entry.month, count: entry.count, total: running)
        }
    }

    private var shown: [CumulativeMonth] {
        if allTime {
            return everything
        }
        let prefix = "\(year)-"
        let filtered = everything.filter { $0.month.hasPrefix(prefix) }
        return filtered.isEmpty ? everything : filtered
    }

    private var headlineText: String {
        if allTime {
            let total = everything.last?.total ?? 0
            let firstMonth = months.first.map { WrappedFormat.monthName($0.month) } ?? "\(year)"
            return "\(WrappedFormat.number(total)) memes since \(firstMonth)"
        } else {
            let peak = shown.max { $0.count < $1.count }
            let name = peak.map { WrappedFormat.monthName($0.month, withYear: false) } ?? "\(year)"
            return "\(name) did the heavy lifting"
        }
    }

    var body: some View {
        SlideLayout {
            SlideHeadline(text: headlineText)

            HStack(spacing: 8) {
                togglePill(title: "\(year)", selected: !allTime) { allTime = false }
                togglePill(title: "All time", selected: allTime) { allTime = true }
            }

            WrappedColumnsChart(
                title: "Memes added per month",
                columns: shown.map { entry in
                    WrappedChartColumn(
                        id: entry.month,
                        name: WrappedFormat.monthName(entry.month),
                        value: entry.count,
                        note: "\(WrappedFormat.number(entry.total)) in the library by then",
                        tick: allTime
                            ? (entry.month.hasSuffix("-01") ? String(entry.month.prefix(4)) : nil)
                            : String(WrappedFormat.monthName(entry.month, withYear: false).prefix(3))
                    )
                },
                hasEntered: hasEntered
            )
            .id(allTime)
        }
    }

    private func togglePill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Inter.medium(14))
                .foregroundStyle(selected ? .black : .white.opacity(0.70))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(selected ? Color.white : WrappedTheme.pillBackground, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Slide 4: Biggest Day

private struct BiggestDaySlide: View {
    let biggestDay: WrappedData.BiggestDay
    let onOpenMeme: (String) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 8)

    var body: some View {
        SlideLayout(spacing: 18) {
            SlideHeadline(text: "\(biggestDay.ids.count) memes on \(WrappedFormat.dayName(biggestDay.date))")
            SlideBody(text: "The first went up at \(WrappedFormat.timeName(biggestDay.from)) and the last at \(WrappedFormat.timeName(biggestDay.to)). This is all of them.")

            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(biggestDay.ids, id: \.self) { id in
                        Button {
                            onOpenMeme(String(id))
                        } label: {
                            WrappedThumb(id: id)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Meme \(id)")
                    }
                }
            }
            .frame(maxHeight: 360)
        }
    }
}

// MARK: - Slide 5: Hours

private struct HoursSlide: View {
    let hours: [Int]
    let total: Int
    let hasEntered: Bool

    private var nightCount: Int {
        hours.prefix(6).reduce(0, +)
    }

    var body: some View {
        SlideLayout {
            SlideHeadline(text: "\(WrappedFormat.percent(nightCount, total)) went up between midnight and 6am")

            WrappedColumnsChart(
                title: "Memes by hour of the day, Eastern time",
                columns: Array(hours.enumerated()).map { hour, value in
                    WrappedChartColumn(
                        id: "\(hour)",
                        name: "at \(WrappedFormat.hourName(hour))",
                        value: value,
                        note: nil,
                        tick: hour % 6 == 0 ? WrappedFormat.hourName(hour) : nil
                    )
                },
                hasEntered: hasEntered
            )
        }
    }
}

// MARK: - Slide 6: Subjects

private struct SubjectsSlide: View {
    let subjects: [WrappedData.Subject]
    let total: Int
    let totalBefore: Int
    let hasEntered: Bool

    private var topSubject: WrappedData.Subject? { subjects.first }
    private var faller: WrappedData.Subject? {
        subjects.max { ($0.before - $0.count) < ($1.before - $1.count) }
    }

    var body: some View {
        SlideLayout {
            if let top = topSubject {
                SlideHeadline(text: "\(top.label) won the year")

                if let drop = faller {
                    SlideBody(
                        text: "They turn up in \(WrappedFormat.percent(top.count, total)) of the year’s memes, against \(WrappedFormat.percent(top.before, totalBefore)) the year before. \(drop.label) went from \(drop.before) memes to \(drop.count)."
                    )
                }

                WrappedRankingChart(
                    rows: subjects.prefix(7).map { .init(label: $0.label, count: $0.count) },
                    hasEntered: hasEntered
                )
            }
        }
    }
}

// MARK: - Slide 7: Character of the Year

private struct CharacterSlide: View {
    let year: Int
    let character: WrappedData.CharacterSpotlight
    let isActive: Bool
    let audio: WrappedAudioCoordinator
    let onOpenMeme: (String) -> Void

    var body: some View {
        SlideLayout {
            SlideHeadline(
                text: "\(character.name): \(character.before) meme in \(year - 1), \(character.count) in \(year)"
            )

            WrappedClipRow(
                clips: character.clips,
                isSlideActive: isActive,
                audio: audio,
                onOpenMeme: onOpenMeme
            )
        }
    }
}

// MARK: - Slide 8: Song

private struct SongSlide: View {
    let songs: WrappedData.Songs
    let isActive: Bool
    let audio: WrappedAudioCoordinator
    let onOpenMeme: (String) -> Void

    var body: some View {
        SlideLayout {
            SlideHeadline(text: "Same song, same studio, three deepfakes")

            SlideBody(
                text: "Shazam recognised a song in \(songs.recognised) memes. \(songs.title ?? "This song") by \(songs.artist ?? "Unknown") tied for the most used, thanks entirely to these. Tap one for sound."
            )

            WrappedClipRow(
                clips: songs.clips,
                isSlideActive: isActive,
                audio: audio,
                onOpenMeme: onOpenMeme
            )
        }
    }
}

// MARK: - Slide 9: Posters

private struct PostersSlide: View {
    let posters: [WrappedData.Poster]
    let total: Int
    let hasEntered: Bool

    var body: some View {
        SlideLayout {
            if let top = posters.first {
                SlideHeadline(text: "\(top.name) posted \(WrappedFormat.percent(top.count, total)) of it")

                WrappedRankingChart(
                    rows: posters.map { .init(label: $0.name, count: $0.count) },
                    hasEntered: hasEntered
                )
            }
        }
    }
}

// MARK: - Slide 10: Features

private struct FeaturesSlide: View {
    var body: some View {
        SlideLayout(spacing: 18) {
            SlideHeadline(text: "Meanwhile, the site grew up")

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(WrappedFeatureMonth.all2026) { month in
                        VStack(alignment: .leading, spacing: 0) {
                            Rectangle()
                                .fill(WrappedTheme.hairline)
                                .frame(height: 1)
                                .padding(.bottom, 8)

                            HStack(alignment: .top, spacing: 12) {
                                Text(month.month)
                                    .font(Inter.semibold(14))
                                    .foregroundStyle(.white)
                                    .frame(width: 86, alignment: .leading)

                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(month.drops) { drop in
                                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                                            Text("\(drop.day)")
                                                .font(Inter.regular(14))
                                                .monospacedDigit()
                                                .foregroundStyle(.white.opacity(0.60))
                                                .frame(width: 20, alignment: .leading)
                                            Text(drop.name)
                                                .font(Inter.regular(14))
                                                .foregroundStyle(.white.opacity(0.80))
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Slide 11: Recap

private struct RecapSlide: View {
    let wrapped: WrappedData
    let onClose: () -> Void

    private let statColumns = [
        GridItem(.flexible(), spacing: 20, alignment: .topLeading),
        GridItem(.flexible(), spacing: 20, alignment: .topLeading),
    ]

    var body: some View {
        SlideLayout(spacing: 24) {
            SlideHeadline(text: "That was \(wrapped.year)")

            LazyVGrid(columns: statColumns, alignment: .leading, spacing: 22) {
                statTile(value: wrapped.total, label: "memes added")
                statTile(
                    value: wrapped.biggestDay.ids.count,
                    label: "on \(WrappedFormat.dayName(wrapped.biggestDay.date)) alone"
                )
                if let top = wrapped.subjects.first {
                    statTile(
                        value: top.count,
                        label: "with \(top.label.lowercased())"
                    )
                }
                statTile(
                    value: wrapped.streak.days,
                    label: "days in a row, \(WrappedFormat.dayName(wrapped.streak.from)) to \(WrappedFormat.dayName(wrapped.streak.to))"
                )
                statTile(value: wrapped.songs.recognised, label: "with a song Shazam knew")
                statTile(value: wrapped.shipped, label: "of your feature requests shipped")
            }

            HStack(spacing: 12) {
                ShareLink(
                    item: TyDBSite.url("/wrapped"),
                    subject: Text("tyDB Wrapped \(String(wrapped.year))")
                ) {
                    Text("Share")
                        .font(Inter.medium(15))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.white, in: Capsule())
                }

                Button(action: onClose) {
                    Text("Back to the feed")
                        .font(Inter.medium(15))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(WrappedTheme.pillBackground, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
        }
    }

    private func statTile(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(WrappedFormat.number(value))
                .font(Inter.bold(40))
                .tracking(-1.2)
                .foregroundStyle(.white)
                .monospacedDigit()
            Text(label)
                .font(Inter.regular(14))
                .lineSpacing(2)
                .foregroundStyle(.white.opacity(0.60))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Column Chart (components/wrapped/columns.tsx)

private struct WrappedChartColumn: Identifiable {
    let id: String
    let name: String
    let value: Int
    let note: String?
    let tick: String?
}

private struct WrappedColumnsChart: View {
    let title: String
    let columns: [WrappedChartColumn]
    let hasEntered: Bool

    @State private var activeIndex: Int?
    @State private var barScale: CGFloat = 0

    private var maxValue: Int {
        max(columns.map(\.value).max() ?? 1, 1)
    }

    private var peakIndex: Int {
        columns.firstIndex { $0.value == maxValue } ?? 0
    }

    private var readout: WrappedChartColumn? {
        guard !columns.isEmpty else { return nil }
        let idx = activeIndex ?? peakIndex
        return columns.indices.contains(idx) ? columns[idx] : columns.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Inter.regular(15))
                    .foregroundStyle(.white.opacity(0.60))

                if let read = readout {
                    (
                        Text(WrappedFormat.number(read.value))
                            .font(Inter.semibold(15))
                            .foregroundStyle(.white)
                        + Text(" \(read.name)\(read.note.map { ", \($0)" } ?? "")")
                            .font(Inter.regular(15))
                            .foregroundStyle(.white.opacity(0.60))
                    )
                    .monospacedDigit()
                    .lineLimit(2)
                    .frame(minHeight: 20, alignment: .leading)
                }
            }

            GeometryReader { geo in
                let count = max(columns.count, 1)
                HStack(alignment: .bottom, spacing: count > 18 ? 2 : 4) {
                    ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                        let ratio = CGFloat(column.value) / CGFloat(maxValue)
                        let barHeight = max(ratio * (geo.size.height - 2), column.value > 0 ? 2 : 0)
                        let isPeak = index == peakIndex
                        let isDimmed = activeIndex != nil && activeIndex != index

                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            UnevenRoundedRectangle(
                                topLeadingRadius: 4,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 0,
                                topTrailingRadius: 4
                            )
                            .fill(isPeak ? WrappedTheme.accent : WrappedTheme.barMuted)
                            .opacity(isDimmed ? 0.45 : 1.0)
                            .frame(maxWidth: 24)
                            .frame(height: barHeight)
                            .scaleEffect(y: barScale, anchor: .bottom)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(WrappedTheme.hairline)
                        .frame(height: 1)
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard !columns.isEmpty, geo.size.width > 0 else { return }
                    let fraction = min(max(location.x / geo.size.width, 0), 0.9999)
                    let idx = Int(fraction * CGFloat(columns.count))
                    activeIndex = idx
                }
            }
            .frame(height: 220)

            HStack(spacing: 0) {
                ForEach(columns) { column in
                    Text(column.tick ?? "")
                        .font(Inter.regular(11))
                        .foregroundStyle(.white.opacity(0.60))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 16)
        }
        .onAppear {
            if hasEntered {
                animateIn()
            }
        }
        .onChange(of: hasEntered) { _, entered in
            if entered {
                animateIn()
            }
        }
    }

    private func animateIn() {
        guard barScale < 1 else { return }
        withAnimation(.easeOut(duration: 0.65)) {
            barScale = 1
        }
    }
}

// MARK: - Horizontal Ranking Chart (wrapped-client.tsx Ranking)

private struct WrappedRankingRow: Identifiable {
    let label: String
    let count: Int
    var id: String { "\(label)-\(count)" }
}

private struct WrappedRankingChart: View {
    let rows: [WrappedRankingRow]
    let hasEntered: Bool

    @State private var barScale: CGFloat = 0

    private var maxCount: Int {
        max(rows.first?.count ?? 1, 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.label)
                        .font(Inter.regular(16))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    GeometryReader { geo in
                        let maxBarWidth = max(geo.size.width - 56, 24)
                        let width = max(3, maxBarWidth * CGFloat(row.count) / CGFloat(maxCount))

                        HStack(spacing: 10) {
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: 4,
                                topTrailingRadius: 4
                            )
                            .fill(index == 0 ? WrappedTheme.accent : WrappedTheme.barMuted)
                            .frame(width: width, height: 12)
                            .scaleEffect(x: barScale, anchor: .leading)

                            Text(WrappedFormat.number(row.count))
                                .font(Inter.semibold(15))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 18)
                }
            }
        }
        .onAppear {
            if hasEntered {
                animateIn()
            }
        }
        .onChange(of: hasEntered) { _, entered in
            if entered {
                animateIn()
            }
        }
    }

    private func animateIn() {
        guard barScale < 1 else { return }
        withAnimation(.easeOut(duration: 0.65)) {
            barScale = 1
        }
    }
}

// MARK: - Interactive Clips & Thumbnails (components/wrapped/clip.tsx)

private struct WrappedClipRow: View {
    let clips: [WrappedClip]
    let isSlideActive: Bool
    let audio: WrappedAudioCoordinator
    let onOpenMeme: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 14) {
                ForEach(clips) { clip in
                    WrappedClipCard(
                        clip: clip,
                        caption: nil,
                        isSlideActive: isSlideActive,
                        audio: audio,
                        onOpenMeme: onOpenMeme
                    )
                    .containerRelativeFrame(.horizontal) { width, _ in
                        width * 0.72
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 20)
        }
        .scrollTargetBehavior(.viewAligned)
        .padding(.horizontal, -20)
        .frame(height: 360)
    }
}

private struct WrappedClipCard: View {
    let clip: WrappedClip
    let caption: String?
    let isSlideActive: Bool
    let audio: WrappedAudioCoordinator
    let onOpenMeme: (String) -> Void

    private var isMuted: Bool {
        audio.unmutedClipID != clip.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if clip.isVideo {
                        WrappedLoopingVideo(
                            url: clip.mediaURL,
                            posterURL: clip.thumbnailURL,
                            isPlaying: isSlideActive,
                            isMuted: isMuted
                        )
                    } else {
                        AsyncImage(url: clip.mediaURL) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFill()
                            default:
                                WrappedThumb(id: clip.id)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onTapGesture {
                    onOpenMeme(String(clip.id))
                }

                if clip.isVideo {
                    Button {
                        audio.toggle(clipID: clip.id)
                    } label: {
                        Text(isMuted ? "Sound off" : "Sound on")
                            .font(Inter.medium(12))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.70), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .accessibilityLabel("\(isMuted ? "Unmute" : "Mute") \(clip.title)")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button {
                onOpenMeme(String(clip.id))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    if let caption {
                        Text(caption)
                            .font(Inter.medium(13))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    Text(clip.title)
                        .font(Inter.regular(13))
                        .foregroundStyle(.white.opacity(0.60))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, minHeight: caption != nil ? 52 : 36, alignment: .topLeading)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct WrappedThumb: View {
    let id: Int

    var body: some View {
        Color.white.opacity(0.10)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: MediaCDN.thumbnail(id: String(id))) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFill()
                    }
                }
            }
            .clipped()
    }
}

// MARK: - Lightweight Looping AVPlayer Surface

private struct WrappedLoopingVideo: View {
    let url: URL
    let posterURL: URL
    let isPlaying: Bool
    let isMuted: Bool

    var body: some View {
        ZStack {
            AsyncImage(url: posterURL) { phase in
                if case .success(let image) = phase {
                    image
                        .resizable()
                        .scaledToFill()
                }
            }

            if isPlaying {
                WrappedAVPlayerLayerView(url: url, isPlaying: isPlaying, isMuted: isMuted)
            }
        }
    }
}

private struct WrappedAVPlayerLayerView: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    let isMuted: Bool

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var queuePlayer: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var loadedURL: URL?

        func configure(url: URL, isPlaying: Bool, isMuted: Bool) {
            playerLayer.videoGravity = .resizeAspectFill
            if loadedURL != url {
                loadedURL = url
                looper?.disableLooping()
                queuePlayer?.pause()

                let item = AVPlayerItem(url: url)
                let player = AVQueuePlayer(playerItem: item)
                player.actionAtItemEnd = .none
                player.isMuted = isMuted
                let looper = AVPlayerLooper(player: player, templateItem: item)

                self.queuePlayer = player
                self.looper = looper
                self.playerLayer.player = player
            }

            queuePlayer?.isMuted = isMuted
            if isPlaying {
                queuePlayer?.play()
            } else {
                queuePlayer?.pause()
            }
        }

        func teardown() {
            queuePlayer?.pause()
            looper?.disableLooping()
            looper = nil
            queuePlayer = nil
            playerLayer.player = nil
            loadedURL = nil
        }

        deinit {
            MainActor.assumeIsolated {
                teardown()
            }
        }
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.configure(url: url, isPlaying: isPlaying, isMuted: isMuted)
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: ()) {
        uiView.teardown()
    }
}
