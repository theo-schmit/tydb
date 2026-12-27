import SwiftUI

// OWNED BY THE UI WORKER. The native adaptation: the meme fills the screen and iOS furniture floats over it. A glass
// feed switcher and tools at the top, a glass action rail on the thumb's side, a two-line caption over a scrim, and
// system sheets for everything that needs reading or choosing. SF Pro text styles throughout, so Dynamic Type works.

@MainActor
struct NativeChrome: FeedChrome {
    func itemOverlay(item: FeedItem, playback: ItemPlayback, actions: FeedActions) -> AnyView {
        AnyView(NativeItemOverlay(item: item, playback: playback, actions: actions))
    }
    func header(state: FeedHeaderState, actions: FeedActions) -> AnyView {
        AnyView(NativeHeader(state: state, actions: actions))
    }
    func status(_ status: FeedStatus, retry: @escaping () -> Void) -> AnyView {
        AnyView(NativeStatus(status: status, retry: retry))
    }
}

/// Groups neighbouring glass so it blends and morphs on iOS 26; plain content before that.
private struct GlassGroup<C: View>: View {
    @ViewBuilder let content: C
    var body: some View {
        if #available(iOS 26.0, *) { GlassEffectContainer(spacing: 8) { content } } else { content }
    }
}

extension FeedAnchor {
    var symbol: String {
        switch kind {
        case .video: "rectangle.stack.fill"
        case .topic: key == "latest" ? "clock.fill" : "number"
        case .search: "magnifyingglass"
        }
    }
    var kindLabel: String {
        switch kind {
        case .video: "More like"
        case .topic: "Topic"
        case .search: "Search"
        }
    }
}

// MARK: - Header

struct NativeHeader: View {
    let state: FeedHeaderState
    let actions: FeedActions
    @State private var browse: Browse?
    private var queue = ShareQueue.shared

    enum Browse: String, Identifiable { case topics, search; var id: String { rawValue } }

    init(state: FeedHeaderState, actions: FeedActions) { self.state = state; self.actions = actions }

    var body: some View {
        GlassGroup {
            HStack(spacing: 8) {
                if state.anchor != nil || state.inSideLane {
                    tool("chevron.backward", label: "Back to Random", id: "chrome.random") { actions.selectAnchor(nil) }
                        .glass(in: Circle())
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                switcher
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    tool("magnifyingglass", label: "Search", id: "chrome.search") { browse = .search }
                    tool("ellipsis", label: "tyDB Menu", id: "chrome.menu", action: actions.openMenu)
                        .overlay(alignment: .topTrailing) { queueBadge }
                }
                .glass(in: Capsule())
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.top, 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.snappy, value: state.anchor)
        .environment(\.colorScheme, .dark)
        .sheet(item: $browse) { NativeBrowseSheet(state: state, actions: actions, searching: $0 == .search) }
    }

    /// The feed you are in, and the way to another one.
    private var switcher: some View {
        Button { browse = .topics } label: {
            HStack(spacing: 8) {
                Image(systemName: state.anchor?.symbol ?? "shuffle").font(.subheadline.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: -1) {
                    if let anchor = state.anchor {
                        Text(anchor.kindLabel).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(state.anchor?.label ?? (state.inSideLane ? "Related" : "Random"))
                        .font(state.anchor == nil ? .headline : .subheadline.weight(.semibold)).lineLimit(1)
                        .accessibilityIdentifier("chrome.anchorLabel")
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).frame(minHeight: 44)
            .contentShape(Capsule()).chromeTarget()
        }
        .buttonStyle(.plain)
        .glass(in: Capsule())
        .accessibilityIdentifier("chrome.topics")
        .accessibilityLabel("Feed: \(state.anchor?.label ?? "Random")").accessibilityHint("Choose a topic")
    }

    private func tool(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle()).chromeTarget()
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    @ViewBuilder private var queueBadge: some View {
        if queue.hasFailedItems || queue.pendingCount > 0 {
            Circle().fill(queue.hasFailedItems ? .red : .blue).frame(width: 8, height: 8).padding(9)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Browse: topics and search in one system sheet

struct NativeBrowseSheet: View {
    let state: FeedHeaderState
    let actions: FeedActions
    @State var searching: Bool
    @State private var query = ""
    @State private var detent: PresentationDetent
    @Environment(\.dismiss) private var dismiss

    init(state: FeedHeaderState, actions: FeedActions, searching: Bool) {
        self.state = state; self.actions = actions
        _searching = State(initialValue: searching)
        _detent = State(initialValue: searching ? .large : .medium)
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var topics: [Topic] {
        trimmed.isEmpty ? state.topics : state.topics.filter { $0.label.localizedStandardContains(trimmed) }
    }

    var body: some View {
        NavigationStack {
            List {
                if trimmed.isEmpty {
                    Section {
                        row("Random", symbol: "shuffle", selected: state.anchor == nil && !state.inSideLane) { actions.selectAnchor(nil) }
                        row("More Like This", symbol: "rectangle.stack", selected: state.anchor?.kind == .video) { actions.openSideLane() }
                    }
                } else {
                    Section { row("Search for “\(trimmed)”", symbol: "magnifyingglass", selected: false, action: search) }
                }
                if !topics.isEmpty {
                    Section("Topics") {
                        ForEach(topics) { t in
                            row(t.label, symbol: t.id == "latest" ? "clock" : "number",
                                selected: state.anchor?.kind == .topic && state.anchor?.key == t.id) {
                                actions.selectAnchor(FeedAnchor(kind: .topic, key: t.id, label: t.label))
                            }
                        }
                    }
                }
            }
            .navigationTitle("Browse")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, isPresented: $searching, prompt: "Memes, quotes, topics")
            .onSubmit(of: .search) { if !trimmed.isEmpty { search(); dismiss() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }.accessibilityIdentifier("chrome.closeBrowse")
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func search() { actions.selectAnchor(FeedAnchor(kind: .search, key: trimmed, label: trimmed)) }

    private func row(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button { action(); dismiss() } label: {
            HStack {
                Label { Text(title).foregroundStyle(.primary) } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
                Spacer()
                if selected { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("chrome.tag.\(title)")
    }
}

// MARK: - Over each meme

struct NativeItemOverlay: View {
    let item: FeedItem
    let playback: ItemPlayback
    let actions: FeedActions
    @State private var showDetails = false
    @State private var saved = false
    @State private var copied = false
    private var flags = FlagStore.shared

    init(item: FeedItem, playback: ItemPlayback, actions: FeedActions) { self.item = item; self.playback = playback; self.actions = actions }

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            caption.frame(maxWidth: .infinity, alignment: .leading)
            rail
        }
        .padding(.leading, 16).padding(.trailing, 12)
        // Clear of the engine's controls row. Window insets, not the page's: a page mid-swipe has none of its own.
        .padding(.bottom, max(WindowInsets.current.bottom, 8) + 36 + 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(alignment: .bottom) {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.55), location: 0.5), .init(color: .black.opacity(0.8), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 300).allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .environment(\.colorScheme, .dark)
        .opacity(playback.isScrubbing ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: playback.isScrubbing)
        .sensoryFeedback(.success, trigger: saved) { _, on in on }
        .sensoryFeedback(.success, trigger: copied) { _, on in on }
        .sheet(isPresented: $showDetails) { NativeDetails(item: item, actions: actions) }
        .onChange(of: playback.isActive) { _, active in if !active { showDetails = false } }
    }

    /// Title, a taste of the description, the song. All of it opens the details.
    private var caption: some View {
        Button { showDetails = true } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(Caption.title(item)).font(.headline).lineLimit(2)
                    .accessibilityIdentifier("chrome.title")
                if let line = item.description ?? Caption.transcripts(item)?.english {
                    Text(Caption.markdown(line)).font(.subheadline).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                }
                if let song = Caption.song(item) {
                    Label(song, systemImage: "music.note").labelStyle(TightLabel())
                        .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).padding(.top, 2)
                }
            }
            .multilineTextAlignment(.leading)
            .shadow(color: .black.opacity(0.35), radius: 4)
            .contentShape(Rectangle()).chromeTarget()
        }
        .buttonStyle(.plain).foregroundStyle(.white)
        .accessibilityHint("Shows the description and transcript")
        .accessibilityIdentifier("chrome.caption")
    }

    private var rail: some View {
        VStack(spacing: 0) {
            railButton("square.and.arrow.up", label: "Share", id: "chrome.share") { actions.share(item) }
            railButton(saved ? "checkmark" : "arrow.down.to.line", label: "Save to Photos", id: "chrome.save") {
                actions.save(item); flash($saved)
            }
            Menu {
                Button("Copy Link", systemImage: "link") { ChromeClipboard.copyLink(item); flash($copied) }
                Button("More Like This", systemImage: "rectangle.stack", action: actions.openSideLane)
                Button("Details", systemImage: "text.alignleft") { showDetails = true }
                Divider()
                let flagged = flags.flagged.contains(item.id)
                Button(flagged ? "Flagged for Review" : "Flag for Review", systemImage: flagged ? "flag.fill" : "flag", role: flagged ? nil : .destructive) {
                    flags.flag(item, actions)
                }
                .disabled(flagged)
            } label: {
                railIcon(copied ? "checkmark" : "ellipsis")
            }
            .accessibilityLabel("More").accessibilityIdentifier("chrome.more")
        }
        .foregroundStyle(.white)
        .glass(in: Capsule())
    }

    private func railButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { railIcon(symbol) }
            .buttonStyle(.plain).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func railIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).contentTransition(.symbolEffect(.replace))
            .frame(width: 48, height: 48).contentShape(Rectangle()).chromeTarget()
    }

    private func flash(_ flag: Binding<Bool>) {
        withAnimation { flag.wrappedValue = true }
        Task { try? await Task.sleep(for: .milliseconds(1600)); withAnimation { flag.wrappedValue = false } }
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: 5) { configuration.icon; configuration.title } }
}

// MARK: - Details: the whole caption, in a sheet the meme keeps playing behind

struct NativeDetails: View {
    let item: FeedItem
    let actions: FeedActions
    @State private var showOriginal = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Caption.title(item)).font(.title2.bold())
                        if let d = item.description { Text(Caption.markdown(d)).font(.body).foregroundStyle(.white.opacity(0.85)) }
                    }
                    .padding(.vertical, 4)
                }
                if let t = Caption.transcripts(item) {
                    Section("Transcript") {
                        if t.original != nil {
                            Picker("Language", selection: $showOriginal) {
                                Text("English").tag(false)
                                Text(Caption.languageName(item.transcriptLanguage) ?? "Original").tag(true)
                            }
                            .pickerStyle(.segmented).listRowSeparator(.hidden)
                            .accessibilityIdentifier("chrome.transcriptToggle")
                        }
                        Text(Caption.markdown(showOriginal ? (t.original ?? t.english) : t.english))
                            .accessibilityIdentifier("chrome.transcript")
                    }
                }
                if let song = item.songTitle, let artist = item.songArtist, Caption.song(item) != nil {
                    Section("Song") {
                        Label {
                            VStack(alignment: .leading) { Text(song); Text(artist).font(.subheadline).foregroundStyle(.secondary) }
                        } icon: { Image(systemName: "music.note").foregroundStyle(.secondary) }
                    }
                }
                Section {
                    LabeledContent("Type", value: item.isVideo ? "Video" : "Image")
                    LabeledContent("ID", value: item.id)
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .textSelection(.enabled)
            .navigationTitle("Details").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }.accessibilityIdentifier("chrome.closeDetails")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Status

struct NativeStatus: View {
    let status: FeedStatus
    let retry: () -> Void
    var body: some View {
        Group {
            switch status {
            case .loading: ProgressView().controlSize(.large)
            case .empty: ContentUnavailableView("Nothing Here Yet", systemImage: "rectangle.stack", description: Text("Try another topic or search."))
            case .error(let message):
                ContentUnavailableView {
                    Label("Can’t Reach tyDB", systemImage: "wifi.exclamationmark")
                } description: { Text(message) } actions: {
                    Button("Try Again", action: retry).buttonStyle(.borderedProminent).accessibilityIdentifier("chrome.retry")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }
}
