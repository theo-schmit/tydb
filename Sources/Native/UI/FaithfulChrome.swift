import CoreText
import SwiftUI

// OWNED BY THE UI WORKER. The faithful adaptation: the tyDB website's phone design (Figma "EpicDB" as built in
// components/feed/*), re-set in SwiftUI. Sizes, weights and opacities are the site's; comments name the source.

@MainActor
struct FaithfulChrome: FeedChrome {
    init() { Inter.register() }
    func itemOverlay(item: FeedItem, playback: ItemPlayback, actions: FeedActions) -> AnyView {
        AnyView(FaithfulItemOverlay(item: item, playback: playback, actions: actions))
    }
    func header(state: FeedHeaderState, actions: FeedActions) -> AnyView {
        AnyView(FaithfulHeader(state: state, actions: actions))
    }
    func start(state: FeedHeaderState, playback: ItemPlayback, actions: FeedActions) -> AnyView {
        AnyView(FaithfulSplash(state: state, playback: playback, actions: actions))
    }
    func placement(in size: CGSize, safeArea: UIEdgeInsets, state: FeedHeaderState) -> MediaPlacement {
        MediaPlacement(box: FaithfulLayout.mediaRect(in: size, safeTop: safeArea.top, anchored: state.anchor != nil, review: state.isReview),
                       alignTop: true, cornerRadius: FaithfulLayout.cornerRadius, controlsInMedia: true)
    }
    func status(_ status: FeedStatus, retry: @escaping () -> Void) -> AnyView {
        AnyView(FaithfulStatus(status: status, retry: retry))
    }
}

// MARK: - Type

/// The site sets everything in Inter (next/font), the wordmark in Helvetica Neue. Fixed sizes, like the site.
enum Inter {
    static func register() {
        guard !registered else { return }
        registered = true
        for face in ["Light", "Regular", "Medium", "SemiBold", "Bold"] {
            if let url = Bundle.main.url(forResource: "Inter-\(face)", withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
    nonisolated(unsafe) private static var registered = false
    static func light(_ s: CGFloat) -> Font { .custom("Inter-Light", fixedSize: s) }
    static func regular(_ s: CGFloat) -> Font { .custom("Inter-Regular", fixedSize: s) }
    static func medium(_ s: CGFloat) -> Font { .custom("Inter-Medium", fixedSize: s) }
    static func semibold(_ s: CGFloat) -> Font { .custom("Inter-SemiBold", fixedSize: s) }
    static func bold(_ s: CGFloat) -> Font { .custom("Inter-Bold", fixedSize: s) }
}

// MARK: - Icons (the site's own SVG geometry)

/// Absolute-command SVG path data (M L H V C Z, implicit repeats) in a square `box`, scaled into the frame.
struct SVGPath: Shape {
    let d: String
    var box: CGFloat = 16

    /// Each icon is parsed once; drawing it only scales it.
    nonisolated(unsafe) private static let parsed = NSCache<NSString, UIBezierPath>()

    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / box
        let place = CGAffineTransform(translationX: rect.midX - box * k / 2, y: rect.midY - box * k / 2).scaledBy(x: k, y: k)
        if let p = Self.parsed.object(forKey: d as NSString) { return Path(p.cgPath).applying(place) }
        let p = parse()
        Self.parsed.setObject(UIBezierPath(cgPath: p.cgPath), forKey: d as NSString)
        return p.applying(place)
    }

    private func parse() -> Path {
        var p = Path()
        var nums: [CGFloat] = [], cmd: Character = "M", cur = CGPoint.zero
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func flush() {
            var i = 0
            func take(_ n: Int) -> [CGFloat]? { guard i + n <= nums.count else { return nil }; defer { i += n }; return Array(nums[i..<i + n]) }
            repeat {
                switch cmd {
                case "M": guard let v = take(2) else { return }; cur = CGPoint(x: v[0], y: v[1]); p.move(to: pt(v[0], v[1])); cmd = "L"
                case "L": guard let v = take(2) else { return }; cur = CGPoint(x: v[0], y: v[1]); p.addLine(to: pt(v[0], v[1]))
                case "H": guard let v = take(1) else { return }; cur.x = v[0]; p.addLine(to: pt(cur.x, cur.y))
                case "V": guard let v = take(1) else { return }; cur.y = v[0]; p.addLine(to: pt(cur.x, cur.y))
                case "C": guard let v = take(6) else { return }; cur = CGPoint(x: v[4], y: v[5])
                    p.addCurve(to: pt(v[4], v[5]), control1: pt(v[0], v[1]), control2: pt(v[2], v[3]))
                case "Z": p.closeSubpath(); return
                default: return
                }
            } while i < nums.count
        }
        var token = ""
        func endNumber() { if let v = Double(token) { nums.append(v) }; token = "" }
        for ch in d {
            if ch.isLetter && ch != "e" {
                endNumber(); flush(); nums = []; cmd = ch
                if ch == "Z" { flush() }
            } else if ch == "-" && !token.isEmpty && token.last != "e" {
                endNumber(); token = "-"
            } else if ch == " " || ch == "," {
                endNumber()
            } else {
                token.append(ch)
            }
        }
        endNumber(); flush()
        return p
    }
}

/// The paths from media-actions.tsx, review-actions.tsx, search-input.tsx, view-toggle.tsx and topic-tag.tsx.
/// Transforms are baked in; the share glyph's arcs are rewritten as cubics.
enum SiteIcon {
    static let link = "M6.667 8.667C6.953 9.05 7.318 9.367 7.738 9.596C8.157 9.825 8.621 9.961 9.098 9.995C9.575 10.029 10.053 9.961 10.501 9.794C10.949 9.627 11.355 9.365 11.693 9.027L13.693 7.027C14.301 6.398 14.637 5.556 14.629 4.682C14.621 3.808 14.271 2.972 13.653 2.354C13.035 1.736 12.199 1.386 11.325 1.378C10.451 1.37 9.609 1.706 8.98 2.314L7.833 3.454M9.333 7.334C9.047 6.951 8.682 6.634 8.262 6.405C7.843 6.176 7.379 6.04 6.902 6.006C6.425 5.971 5.947 6.04 5.499 6.207C5.051 6.374 4.645 6.636 4.307 6.974L2.307 8.974C1.699 9.602 1.364 10.444 1.371 11.318C1.379 12.192 1.729 13.028 2.347 13.646C2.965 14.264 3.801 14.615 4.675 14.623C5.549 14.63 6.391 14.294 7.02 13.687L8.16 12.547"
    static let download = "M14 10V12.667C14 13.02 13.86 13.359 13.61 13.61C13.359 13.86 13.02 14 12.667 14H3.333C2.98 14 2.641 13.86 2.391 13.61C2.14 13.359 2 13.02 2 12.667V10M4.667 6.667L8 10L11.333 6.667M8 10V2"
    static let share = "M8 9.5V1.25M5.25 4L8 1.25L10.75 4M5.75 6.25H4.5C3.81 6.25 3.25 6.81 3.25 7.5V13.25C3.25 13.94 3.81 14.5 4.5 14.5H11.5C12.19 14.5 12.75 13.94 12.75 13.25V7.5C12.75 6.81 12.19 6.25 11.5 6.25H10.25"
    static let check = "M13.333 4L6 11.333L2.667 8"
    static let flag = "M3 14.5V2.5M3 2.5H11.5L9.5 5.5L11.5 8.5H3"
    static let flagFill = "M3 2.5H11.5L9.5 5.5L11.5 8.5H3Z"
    // 25pt canvas, Feather.
    static let search = "M21.875 21.875L17.344 17.344M19.792 11.458C19.792 16.061 16.061 19.792 11.458 19.792C6.856 19.792 3.125 16.061 3.125 11.458C3.125 6.856 6.856 3.125 11.458 3.125C16.061 3.125 19.792 6.856 19.792 11.458Z"
    static let close = "M18.75 6.25L6.25 18.75M6.25 6.25L18.75 18.75"
    static let chevronUp = "M6.25 15.625L12.5 9.375L18.75 15.625"
    static let more = "M12.5 13.5C13.05 13.5 13.5 13.05 13.5 12.5C13.5 11.95 13.05 11.5 12.5 11.5C11.95 11.5 11.5 11.95 11.5 12.5C11.5 13.05 11.95 13.5 12.5 13.5ZM19.5 13.5C20.05 13.5 20.5 13.05 20.5 12.5C20.5 11.95 20.05 11.5 19.5 11.5C18.95 11.5 18.5 11.95 18.5 12.5C18.5 13.05 18.95 13.5 19.5 13.5ZM5.5 13.5C6.05 13.5 6.5 13.05 6.5 12.5C6.5 11.95 6.05 11.5 5.5 11.5C4.95 11.5 4.5 11.95 4.5 12.5C4.5 13.05 4.95 13.5 5.5 13.5Z"
    // 20pt / 24pt canvases (topic-tag.tsx).
    static let clock = "M10 5V10L13.333 11.667M18.333 10C18.333 14.602 14.602 18.333 10 18.333C5.398 18.333 1.667 14.602 1.667 10C1.667 5.398 5.398 1.667 10 1.667C14.602 1.667 18.333 5.398 18.333 10Z"
    static let diceBox = "M18 3.75H6C4.757 3.75 3.75 4.757 3.75 6V18C3.75 19.243 4.757 20.25 6 20.25H18C19.243 20.25 20.25 19.243 20.25 18V6C20.25 4.757 19.243 3.75 18 3.75Z"
    static let chevronDown = "M6 9L12 15L18 9"
    // Feather's heart, as in media-actions.tsx.
    static let heart = "M20.84 4.61C20.33 4.1 19.72 3.69 19.06 3.42C18.39 3.14 17.67 3 16.95 3C16.23 3 15.51 3.14 14.84 3.42C14.18 3.69 13.57 4.1 13.06 4.61L12 5.67L10.94 4.61C9.91 3.58 8.51 3 7.05 3C5.59 3 4.19 3.58 3.16 4.61C2.13 5.64 1.55 7.04 1.55 8.5C1.55 9.96 2.13 11.36 3.16 12.39L4.22 13.45L12 21.23L19.78 13.45L20.84 12.39C21.35 11.88 21.76 11.27 22.03 10.61C22.31 9.94 22.45 9.22 22.45 8.5C22.45 7.78 22.31 7.06 22.03 6.39C21.76 5.73 21.35 5.12 20.84 4.61Z"
    // review-actions.tsx's robot, 24pt canvas.
    static let robot = "M6 8H18C19.1046 8 20 8.89543 20 10V18C20 19.1046 19.1046 20 18 20H6C4.89543 20 4 19.1046 4 18V10C4 8.89543 4.89543 8 6 8ZM8 4H12V8M2 14H4M20 14H22M9 13V15M15 13V15"
}

/// A stroked site icon. `weight` is the SVG stroke width in canvas units.
struct SiteGlyph: View {
    let d: String
    var box: CGFloat = 16
    var weight: CGFloat = 1.5
    var size: CGFloat = 22
    var body: some View {
        SVGPath(d: d, box: box)
            .stroke(style: StrokeStyle(lineWidth: weight * size / box, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

struct HeartGlyph: View {
    var filled = true
    var body: some View {
        ZStack {
            if filled { SVGPath(d: SiteIcon.heart, box: 24).fill().frame(width: 20.3, height: 20.3) }
            SiteGlyph(d: SiteIcon.heart, box: 24, weight: 1.8, size: 20.3)
        }
    }
}

/// Phosphor DiceFive: the box plus five pips.
struct DiceGlyph: View {
    var body: some View {
        ZStack {
            SiteGlyph(d: SiteIcon.diceBox, box: 24, weight: 1.5, size: 24)
            Canvas { ctx, size in
                let k = size.width / 24
                for (x, y) in [(8.625, 8.625), (15.375, 8.625), (8.625, 15.375), (12, 12), (15.375, 15.375)] {
                    ctx.fill(Path(ellipseIn: CGRect(x: (x - 1.125) * k, y: (y - 1.125) * k, width: 2.25 * k, height: 2.25 * k)), with: .foreground)
                }
            }
            .frame(width: 24, height: 24)
        }
    }
}

// MARK: - Header (feed-header.tsx, feed-anchor-chip.tsx, search-input.tsx, topic-marquee.tsx)

/// The title line. On its own, because it is redrawn on every frame of a side swipe and the rest of the header is not.
private struct LaneTitles: View {
    let state: FeedHeaderState
    let onHold: () -> Void
    var body: some View {
        let titles = state.titles ?? state.anchor.map { [.init(text: $0.label, x: 0)] } ?? []
        ZStack {
            ForEach(Array(titles.enumerated()), id: \.offset) { _, t in
                Text(t.text).font(Inter.bold(14)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                    .contentShape(Rectangle()).chromeTarget(!state.isReview)
                    .onLongPressGesture(minimumDuration: ReviewHold.seconds, maximumDistance: ReviewHold.slop, perform: onHold)
                    .accessibilityElement().accessibilityLabel(t.text).accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity).frame(height: 20).padding(.top, 10)
                    .accessibilityIdentifier("chrome.anchorLabel")
                    .offset(x: t.x)
            }
        }
    }
}

struct FaithfulHeader: View {
    let state: FeedHeaderState
    let actions: FeedActions
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Namespace private var thumb
    /// A hold has just been answered: lifting the finger off the button is not a tap.
    @State private var held = false
    private var review = ReviewStore.shared
    private var queue = ShareQueue.shared
    private var settings = NativeSettings.shared

    init(state: FeedHeaderState, actions: FeedActions) { self.state = state; self.actions = actions }

    private var label: String? { state.anchor?.label }
    /// "topic" is lit while the search is open or the feed follows anything (feed-anchor-chip.tsx).
    private var topicLit: Bool { searchFocused || state.anchor != nil || state.inSideLane }

    var body: some View {
        VStack(spacing: 0) {
            if state.isReview { reviewLine }
            HStack(spacing: 0) {
                Button { searchFocused = false; actions.openStart() } label: {
                    SiteGlyph(d: SiteIcon.chevronUp, box: 25, weight: 2.083, size: 25).foregroundStyle(.white.opacity(0.3))
                        .frame(width: 30, height: 30).reach(Self.reach(leading: 10, trailing: 2))
                }
                .accessibilityLabel("Back to the start screen").accessibilityIdentifier("chrome.topics")
                .padding(.trailing, 5)

                HStack(spacing: 5) {
                    pill("random", lit: !topicLit, id: "chrome.random") { actions.goHome() }
                    pill("topic", lit: topicLit, id: "chrome.topic") { actions.openSideLane() }
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

                ZStack(alignment: .bottom) {
                    TextField("", text: $query)
                        .font(Inter.medium(16)).foregroundStyle(.white).tint(.white)
                        .focused($searchFocused).submitLabel(.search)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(submit)
                        .padding(.leading, 10).padding(.trailing, 10).frame(height: 30)
                        .opacity(searchFocused ? 1 : 0).allowsHitTesting(searchFocused)
                        .accessibilityIdentifier("chrome.searchField")
                    Rectangle().fill(.white.opacity(0.5)).frame(height: 1).padding(.horizontal, 10)
                        .scaleEffect(x: searchFocused ? 1 : 0, anchor: .trailing).opacity(searchFocused ? 1 : 0)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                .layoutPriority(0)

                Button {
                    if !searchFocused { query = state.anchor?.kind == .search ? (label ?? "") : ""; searchFocused = true }
                    else if query.isEmpty { searchFocused = false } else { query = "" }
                } label: {
                    SiteGlyph(d: searchFocused ? SiteIcon.close : SiteIcon.search, box: 25, weight: 2.083, size: 25)
                        .foregroundStyle(.white.opacity(0.3)).rotationEffect(.degrees(searchFocused ? 90 : 0))
                        .frame(width: 30, height: 30).reach(Self.reach(leading: 7, trailing: 7))
                }
                .accessibilityLabel(!searchFocused ? "Search" : query.isEmpty ? "Close search" : "Clear search").accessibilityIdentifier("chrome.search")

                // Where the site has its auto-scroll and view switches: a small menu with both, at the same icon weight.
                Menu {
                    Toggle(isOn: Binding { settings.autoplay } set: { settings.autoplay = $0 }) {
                        Label("Autoplay", systemImage: "play.square.stack")
                    }
                    Toggle(isOn: Binding { settings.smartCaptions } set: { settings.smartCaptions = $0 }) {
                        Label("Smart Captions", systemImage: "captions.bubble")
                    }
                    Toggle(isOn: Binding { state.isGrid } set: { _ in actions.toggleGrid() }) {
                        Label("Grid View", systemImage: "square.grid.2x2")
                    }
                    Divider()
                    Button(action: actions.openMenu) {
                        Label("Settings", systemImage: "gearshape")
                        if queue.pendingCount > 0 { Text("\(queue.pendingCount) in the share queue") }
                    }
                } label: {
                    HStack(spacing: 2) {
                        SiteGlyph(d: SiteIcon.more, box: 25, weight: 1.4, size: 25)
                        if queue.pendingCount > 0 {
                            Text("\(queue.pendingCount)").font(Inter.light(11)).monospacedDigit()
                        }
                    }
                    .foregroundStyle(.white.opacity(0.3))
                    .overlay(alignment: .topTrailing) {
                        if queue.hasFailedItems { Circle().fill(.red).frame(width: 6, height: 6) }
                    }
                    .frame(minWidth: 25, minHeight: 30).padding(Self.reach(leading: 8, trailing: 10)).contentShape(Rectangle())
                }
                .chromeTarget(!searchFocused).padding(Self.reach(leading: -8, trailing: -10, vertical: -FaithfulLayout.headerReach))     // a Menu takes touches only within its own frame
                .accessibilityLabel("tyDB Menu").accessibilityIdentifier("chrome.menu")
                .padding(.leading, 15)
                // Folded away while searching, not taken out: making a menu again is a dropped frame.
                .frame(width: searchFocused ? 0 : nil, alignment: .trailing)
                .opacity(searchFocused ? 0 : 1).allowsHitTesting(!searchFocused).accessibilityHidden(searchFocused)
            }
            .frame(height: 30)

            LaneTitles(state: state, onHold: hold)
        }
        .padding(.top, FaithfulLayout.topGap)
        .padding(.horizontal, FaithfulLayout.gutter)
        .padding(.vertical, FaithfulLayout.headerReach)     // room for the touch targets; the pager offsets the top half
        // Always as tall as with the title line, from the top down: the host never resizes, so the row never moves.
        .frame(height: 2 * FaithfulLayout.headerReach + FaithfulLayout.headerRow + FaithfulLayout.anchorLine
            + (state.isReview ? FaithfulLayout.reviewLine : 0), alignment: .top)
        .onChange(of: searchFocused) { _, on in state.isSearching = on }
        .animation(.spring(duration: 0.2, bounce: 0), value: topicLit)
        .animation(.spring(duration: 0.2, bounce: 0), value: searchFocused)
    }

    /// "review mode · exit", and how many are left at the right.
    private var reviewLine: some View {
        ZStack {
            Button(action: actions.exitReview) {
                (Text("review mode · ") + Text("exit").underline()).font(Inter.light(11)).foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    .reach(EdgeInsets(top: 10, leading: 24, bottom: 6, trailing: 24))
            }
            .buttonStyle(.plain).accessibilityLabel("Review mode, exit").accessibilityIdentifier("chrome.exitReview")
            if let n = review.count {
                Text("count: \(n)").font(Inter.light(11)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .trailing).allowsHitTesting(false)
                    .accessibilityIdentifier("chrome.reviewCount")
            }
        }
        .frame(height: FaithfulLayout.reviewLine, alignment: .top)
    }

    private func hold() {
        guard !state.isReview else { return }
        held = true
        Task { try? await Task.sleep(for: .seconds(4)); held = false }      // let go off the button, there was no tap to swallow
        actions.enterReview()
    }

    private static func reach(leading: CGFloat, trailing: CGFloat, vertical: CGFloat = FaithfulLayout.headerReach) -> EdgeInsets {
        EdgeInsets(top: vertical, leading: leading, bottom: vertical, trailing: trailing)
    }

    private func submit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchFocused = false
        guard !q.isEmpty else { return }
        actions.search(q)
    }

    /// Lit: Figma's Topic Tag recipe, a 50% white thumb that slides between the pills, the word in black hard-light.
    private func pill(_ word: String, lit: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button {
            if held { held = false; return }
            searchFocused = false; action()
        } label: {
            Text(word).font(Inter.semibold(14))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(lit ? Color.black : .white.opacity(0.5))
                .padding(.horizontal, 10).frame(height: 30)
                .fixedSize(horizontal: true, vertical: false)
                .background {
                    if lit { RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.5)).matchedGeometryEffect(id: "thumb", in: thumb) }
                }
                .reach(Self.reach(leading: 2, trailing: 3))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .simultaneousGesture(LongPressGesture(minimumDuration: ReviewHold.seconds, maximumDistance: ReviewHold.slop).onEnded { _ in hold() })
        .accessibilityIdentifier(id)
        .accessibilityAction(named: "Review mode", hold)
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

// MARK: - Splash: where the site keeps its topics (splash.tsx, topic-tag.tsx)

struct FaithfulSplash: View {
    let state: FeedHeaderState
    let playback: ItemPlayback
    let actions: FeedActions
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var nudge = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.contentShape(Rectangle()).onTapGesture { searching = false }
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        SiteGlyph(d: SiteIcon.search, box: 25, weight: 2.083, size: 22).foregroundStyle(.white.opacity(0.5))
                        TextField("", text: $query, prompt: Text("Search memes or descriptions").foregroundStyle(.white.opacity(0.45)))
                            .font(Inter.regular(16)).foregroundStyle(.white).tint(.white)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("chrome.splashSearch")
                            .focused($searching).submitLabel(.search).onSubmit {
                                let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !q.isEmpty else { return }
                                actions.search(q)
                            }
                    }
                    .padding(.horizontal, 16).frame(height: 44)
                    .background(Capsule().fill(.white.opacity(0.07)))
                    .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 1))
                    .padding(.horizontal, 20).padding(.top, 12)

                    Spacer()
                    Text("tyDB").font(.custom("HelveticaNeue-Bold", fixedSize: 60)).foregroundStyle(.white.opacity(0.5))
                        .contentShape(Rectangle())
                        .onLongPressGesture(minimumDuration: ReviewHold.seconds, maximumDistance: ReviewHold.slop) {
                            if !state.isReview { searching = false; actions.enterReview() }
                        }
                        .accessibilityIdentifier("chrome.wordmark")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 20) {
                            tag("Random", icon: AnyView(DiceGlyph())) { actions.openFeed(nil) }
                            ForEach(state.topics) { t in
                                tag(t.label, icon: icon(t.id)) {
                                    actions.openFeed(FeedAnchor(kind: .topic, key: t.id, label: t.label))
                                }
                            }
                        }
                        // Random and the first topic (Top) centred, the rest running off to the right.
                        .padding(.horizontal, max(0, geo.size.width / 2 - 133))
                    }
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.23),
                                                 .init(color: .black, location: 0.745), .init(color: .clear, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
                    .padding(.top, 22)

                    if !state.isReview {
                        Button {
                            searching = false
                            actions.openWrapped()
                        } label: {
                            Text("2026 Wrapped")
                                .font(Inter.regular(14))
                                .foregroundStyle(.white.opacity(0.6))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 14)
                        .accessibilityIdentifier("chrome.wrapped")
                    }
                    Spacer()
                    Button(action: actions.leaveStart) {
                        SiteGlyph(d: SiteIcon.chevronDown, box: 24, weight: 2, size: 24).foregroundStyle(.white)
                            .offset(y: nudge ? 6 : 0).padding(10).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Into the feed").accessibilityIdentifier("chrome.splashDown")
                    .padding(.bottom, 24)
                }
                .padding(.top, WindowInsets.current.top).padding(.bottom, WindowInsets.current.bottom)
            }
        }
        .ignoresSafeArea()
        // Only while it is the page on screen: it is kept ready above the first meme.
        .onChange(of: playback.isActive, initial: true) { _, on in
            if on { withAnimation(.easeInOut(duration: 0.6).repeatForever().delay(1.4)) { nudge = true } }
            else { withAnimation(.linear(duration: 0)) { nudge = false }; searching = false }
        }
    }

    private func icon(_ topic: String) -> AnyView? {
        switch topic {
        case "top": AnyView(HeartGlyph())
        case "latest": AnyView(SiteGlyph(d: SiteIcon.clock, box: 20, weight: 1.75, size: 20))
        default: nil
        }
    }

    /// Splash size: 45pt tall, at least 123 wide, 10pt corners, a 30% white hairline; label 14 semibold at 50%.
    private func tag(_ label: String, icon: AnyView?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon { icon }
                Text(label)
                    .font(Inter.semibold(14))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(.white).opacity(0.5)
            .padding(.horizontal, 16)
            .frame(minWidth: 123, minHeight: 45)
            .fixedSize(horizontal: true, vertical: false)
            .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.01)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.3), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("chrome.tag.\(label)")
    }
}

// MARK: - Caption (feed-meta.tsx MetaColumn + FeedMeta, media-actions.tsx, review-actions.tsx)

struct FaithfulItemOverlay: View {
    let item: FeedItem
    let playback: ItemPlayback
    let actions: FeedActions
    /// The phone's two states: quiet (90%, half strength, faded, not scrollable) and open. A tap swaps them.
    @State private var open = false
    @State private var captionScroll = ScrollPosition(edge: .top)
    @State private var showOriginal = false
    @State private var confirmed: String?
    private var flags = FlagStore.shared
    private var likes = LikeStore.shared
    private var review = ReviewStore.shared

    init(item: FeedItem, playback: ItemPlayback, actions: FeedActions) { self.item = item; self.playback = playback; self.actions = actions }

    var body: some View {
        GeometryReader { geo in
            // Until the engine has measured the media, assume it fills its box.
            let media = playback.mediaRect.isEmpty
                ? FaithfulLayout.mediaRect(in: geo.size, safeTop: WindowInsets.current.top, anchored: false) : playback.mediaRect
            let top = media.maxY + FaithfulLayout.gutter
            let height = max(0, geo.size.height - top)
            ZStack(alignment: .bottom) {
                // The caption stays under the immersive footer, unseen: making it again would be a dropped frame.
                VStack(spacing: 0) {
                    if actions.vote != nil { voteRow(compact: false).frame(height: 44).padding(.top, -6) }
                    band
                }
                    .frame(width: geo.size.width - 2 * FaithfulLayout.gutter, height: height)
                    .position(x: geo.size.width / 2, y: top + height / 2)
                    .opacity(playback.isImmersive ? 0 : 1).allowsHitTesting(!playback.isImmersive).accessibilityHidden(playback.isImmersive)
                if playback.isImmersive {
                    footer.padding(.bottom, WindowInsets.current.bottom + PlayerControls.height)
                        .frame(maxHeight: .infinity, alignment: .bottom).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: playback.isImmersive)
        }
        .ignoresSafeArea()
        .opacity(playback.isScrubbing ? 0.4 : 1)
        .animation(.easeOut(duration: 0.2), value: open)
        .onChange(of: playback.isActive) { _, active in if !active { open = false } }
    }

    /// immersive.tsx's footer: the title, then flag, download and share, over a soft shade.
    private var footer: some View {
        HStack(spacing: 12) {
            Text(Caption.title(item)).font(Inter.semibold(14)).foregroundStyle(.white).lineLimit(1)
                .accessibilityIdentifier("chrome.immersiveTitle")
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if actions.vote != nil { voteRow(compact: true).padding(.trailing, 6) } else { flagButton }
                saveButton; shareButton; likeButton
            }
            .padding(.trailing, -7).chromeTarget()
        }
        .padding(.horizontal, 16)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                .frame(height: 170).offset(y: 96).allowsHitTesting(false)
        }
    }

    /// Review mode's "keep" and "delete", 80pt apart under the media; in the immersive footer small, in the flag's place.
    /// Once decided: "kept · undo".
    private func voteRow(compact: Bool) -> some View {
        let decision = review.decisions[item.id]
        return HStack(spacing: compact ? 4 : 80 - 2 * 16) {
            if let decision {
                Button { actions.vote?(item, nil) } label: {
                    (Text(decision == .kept ? "kept · " : "deleted · ").foregroundStyle(.white.opacity(0.6))
                        + Text("undo").foregroundStyle(.white.opacity(0.85)))
                        .modifier(VoteLabel(compact: compact))
                }
                .accessibilityIdentifier(compact ? "chrome.immersiveUndoVote" : "chrome.undoVote")
            } else {
                Button { actions.vote?(item, .kept) } label: { Text("keep").modifier(VoteLabel(compact: compact)) }
                    .accessibilityIdentifier(compact ? "chrome.immersiveKeep" : "chrome.keep")
                Button { actions.vote?(item, .deleted) } label: { Text("delete").modifier(VoteLabel(compact: compact)) }
                    .accessibilityIdentifier(compact ? "chrome.immersiveDelete" : "chrome.delete")
            }
        }
        .buttonStyle(.plain)
        .chromeTarget(compact || !playback.isImmersive)
    }

    private struct VoteLabel: ViewModifier {
        let compact: Bool
        func body(content: Content) -> some View {
            content.font(compact ? Inter.light(14) : Inter.regular(16)).foregroundStyle(.white.opacity(compact ? 0.6 : 0.85)).lineLimit(1).fixedSize()
                .padding(.horizontal, compact ? 8 : 16).frame(height: 44).contentShape(Rectangle())
        }
    }

    /// Who or what put it in the queue.
    private var reason: some View {
        let lines = FlagReason.lines(item)
        return VStack(alignment: .leading, spacing: 0) {
            if let people = lines.people { Text(people) }
            if let check = lines.check {
                HStack(alignment: .top, spacing: 6) {
                    SiteGlyph(d: SiteIcon.robot, box: 24, weight: 1.6, size: 16).padding(.top, 2).accessibilityLabel("Content check")
                    Text(check)
                }
            }
        }
        .font(Inter.regular(14)).foregroundStyle(.white.opacity(0.75)).lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine).accessibilityIdentifier("chrome.flagReason")
    }

    private var flagButton: some View {
        let flagged = flags.isFlagged(item)
        return actionButton(id: "chrome.flag", label: flagged ? "Remove flag" : "Flag for review", lit: flagged) {
            flags.toggle(item, actions)
        } icon: {
            ZStack {
                if flagged { SVGPath(d: SiteIcon.flagFill).fill().frame(width: 22, height: 22) }
                SiteGlyph(d: SiteIcon.flag)
            }
        }
        .accessibilityAddTraits(flagged ? .isSelected : [])
    }

    private var saveButton: some View {
        actionButton(id: "chrome.save", label: "Download", lit: confirmed == "save") {
            actions.save(item); confirm("save")
        } icon: { SiteGlyph(d: confirmed == "save" ? SiteIcon.check : SiteIcon.download) }
    }

    private var shareButton: some View {
        actionButton(id: "chrome.share", label: "Share", lit: false) { actions.share(item) } icon: { SiteGlyph(d: SiteIcon.share) }
    }

    /// Past a hairline, the heart and its count (media-actions.tsx LikeButton). The number is part of the button, with
    /// room for two digits so that the row holds still. Not in review mode, where the row is for deciding what stays.
    @ViewBuilder private var likeButton: some View {
        if let loaded = item.likes, actions.vote == nil {
            let liked = likes.isLiked(item.id), n = likes.count(item.id, loaded: loaded)
            Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 16).padding(.horizontal, 4).accessibilityHidden(true)
            Button { actions.like(item) } label: {
                HStack(spacing: 0) {
                    HeartGlyph(filled: liked).frame(width: 40, height: 44)
                    Text("\(n)").font(Inter.regular(14)).monospacedDigit()
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 18, alignment: .leading)
                }
                .foregroundStyle(.white.opacity(liked ? 1 : 0.6)).padding(.trailing, 11).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Like").accessibilityValue(n == 1 ? "1 like" : "\(n) likes")
            .accessibilityAddTraits(liked ? [.isSelected, .isToggle] : .isToggle).accessibilityIdentifier("chrome.like")
        }
    }

    private var band: some View {
        ScrollView {
            meta
                .padding(10).padding(.bottom, WindowInsets.current.bottom)
                .scaleEffect(open ? 1 : 0.9, anchor: .top)
        }
        .scrollPosition($captionScroll)
        .scrollDisabled(!open)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .overlay {
            // Figma's quiet-state fade: clear for the first 59% of the box, then down to the ground.
            LinearGradient(stops: [.init(color: .clear, location: 0.59), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                .opacity(open ? 0 : 1).allowsHitTesting(false)
        }
        .overlay {      // open, only the last lines fade; the ground is black, so no mask is needed
            LinearGradient(stops: [.init(color: .clear, location: 0.85), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                .opacity(open ? 1 : 0).allowsHitTesting(false)
        }
        .contentShape(Rectangle()).chromeTarget(!playback.isImmersive)
        // Quiet, it cannot be scrolled back to its buttons.
        .onChange(of: open) { _, open in if !open { captionScroll.scrollTo(edge: .top) } }
        .accessibilityValue(open ? "expanded" : "collapsed")
        .accessibilityIdentifier("chrome.caption")
    }

    private var dim: Double { open ? 1 : 0.5 }

    private var meta: some View {
        VStack(alignment: .leading, spacing: 0) {
            if actions.vote != nil { reason }
            HStack(spacing: 20) {
                HStack(spacing: 8) {
                    label(item.id).opacity(dim)
                    if actions.vote == nil { flagButton }
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    actionButton(id: "chrome.copyLink", label: "Copy link", lit: confirmed == "link") {
                        ChromeClipboard.copyLink(item); confirm("link")
                    } icon: { SiteGlyph(d: confirmed == "link" ? SiteIcon.check : SiteIcon.link) }
                    saveButton
                    shareButton
                    likeButton
                }
                .padding(.trailing, -11)
            }
            .padding(.vertical, -8)

            Button { open.toggle() } label: {
                Text(Caption.title(item)).font(Inter.bold(16)).foregroundStyle(.white).lineSpacing(4.64)
                    .padding(.vertical, 2.32).padding(.top, 5).opacity(dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chrome.title")

            if let t = Caption.transcripts(item) {
                block {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        label(showOriginal && t.original != nil ? "transcript · \(item.transcriptLanguage ?? "original")" : "transcript")
                        if t.original != nil {
                            Button { showOriginal.toggle() } label: {
                                Text(showOriginal ? "show English" : "show original" + (item.transcriptLanguage.map { " (\($0))" } ?? ""))
                                    .font(Inter.light(14)).foregroundStyle(.white.opacity(0.6))
                                    .underline(color: .white.opacity(0.3))
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("chrome.transcriptToggle")
                        }
                    }
                    Button { open.toggle() } label: {
                        para(showOriginal ? (t.original ?? t.english) : t.english)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chrome.transcript")
                }
            }
            Button { open.toggle() } label: {
                VStack(alignment: .leading, spacing: 0) {
                    if let song = Caption.song(item) {
                        block { label("song"); para(song) }
                    }
                    if let d = item.description {
                        block { label("description"); para(d) }
                    }
                    // The stat pair sits last on a phone, in two 157.55pt tracks.
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) { label("media type"); para(item.mediaType.rawValue) }
                            .frame(width: 157.55, alignment: .leading)
                        if let d = Caption.date(item.dateUploaded) {
                            VStack(alignment: .leading, spacing: 0) { label("date uploaded"); para(d) }.accessibilityIdentifier("chrome.date")
                        }
                    }
                    .padding(.top, 5).opacity(dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func block<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content).padding(.top, 10).opacity(dim)
    }

    /// Inter Light 14/20 at 80% — every label and the id.
    private func label(_ s: String) -> some View {
        Text(s).font(Inter.light(14)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).frame(minHeight: 20)
    }

    /// Inter Regular 16/24, markdown with Inter Bold for strong runs.
    private func para(_ s: String) -> some View {
        Text(Caption.markdown(s, bold: Inter.bold(16))).font(Inter.regular(16)).foregroundStyle(.white).lineSpacing(4.64)
            .padding(.vertical, 2.32)   // CSS puts half of the 24pt line's leading above the first line too
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A 44pt square target around a 22pt mark; rest white 60%, the check and lit flag at full.
    /// Using a full Rectangle contentShape keeps corner taps inside the 44×44 area from leaking
    /// through to the caption's expand tap gesture.
    private func actionButton<I: View>(id: String, label: String, lit: Bool, action: @escaping () -> Void, @ViewBuilder icon: () -> I) -> some View {
        Button(action: action) {
            icon().foregroundStyle(.white.opacity(lit ? 1 : 0.6)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func confirm(_ which: String) {
        confirmed = which
        Task { try? await Task.sleep(for: .milliseconds(1600)); if confirmed == which { confirmed = nil } }
    }
}

// MARK: - Status (feed-client.tsx's empty column)

struct FaithfulStatus: View {
    let status: FeedStatus
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            switch status {
            case .loading:
                Text("Loading…").font(Inter.regular(16)).foregroundStyle(.white.opacity(0.4))
            case .empty:
                Text("Nothing here yet.").font(Inter.regular(16)).foregroundStyle(.white.opacity(0.4))
            case .error(let message):
                Text("Can't reach tyDB").font(Inter.semibold(18)).foregroundStyle(.white.opacity(0.9))
                Text(message).font(Inter.regular(14)).foregroundStyle(.white.opacity(0.45)).multilineTextAlignment(.center)
                Button(action: retry) {
                    Text("Try again").font(Inter.medium(14)).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(Capsule().fill(.white.opacity(0.1)))
                }
                .buttonStyle(.plain).padding(.top, 8).accessibilityIdentifier("chrome.retry")
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .onAppear { Inter.register() }
    }
}
