import SwiftUI

struct TonightButton: View {
    let store: ForYouStore
    let api: NastoolAPIClient
    @State private var showingDeck = false

    var body: some View {
        Button { showingDeck = true } label: {
            TicketIcon()
                .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .frame(width: 21, height: 14)
                .rotationEffect(.degrees(-16))
                .foregroundStyle(Cinema.accent)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("home.tonight")
        .accessibilityLabel("今晚放映")
        .accessibilityHint("选一张票，查看推荐电影")
        .help("今晚放映")
        .disabled(store.isLoading && store.cards.isEmpty)
        .sheet(isPresented: $showingDeck) {
            TonightDraw(store: store, api: api)
                .task {
                    if store.cards.isEmpty { await store.reload() }
                }
        }
    }
}

struct TonightDraw: View {
    let store: ForYouStore
    let api: NastoolAPIClient

    @Environment(CompanionSession.self) private var companion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var preferences = ForYouDrawPreferences()
    @State private var editing = false
    @State private var hand: [ForYouDeckCard] = []
    @State private var seat: CinemaSeat?
    @State private var canShuffle = false
    @State private var scenes: [ForYouItem: StillImage] = [:]
    @State private var cache = HomeMediaDetailCache()
    @State private var details: MediaDetailItem?
    @State private var detent = PresentationDetent.medium
    @State private var contentHeight: CGFloat = 492
    @AccessibilityFocusState private var headingFocused: Bool

    private var movie: ForYouItem? {
        guard let seat, hand.indices.contains(seat.index) else { return nil }
        return hand[seat.index].item
    }

    private var director: String? {
        guard let film = movie?.mediaDetailItem,
              let detail = cache.detail(for: HomeMediaDetailCacheKey(item: film, language: companion.tmdbPreferences?.effectiveLanguage)) else { return nil }
        return HomeDetailCredit.credits(for: detail.crews).first { $0.jobs.contains("导演") }?.person
    }

    var body: some View {
        GeometryReader { proxy in
            let split = verticalSize == .compact && proxy.size.width >= 560 && !typeSize.isAccessibilitySize
            let width = max(0, min(split ? 720 : 520, proxy.size.width - 40))
            ScrollView {
                Group {
                    if store.cards.count < 3 && movie == nil {
                        VStack(alignment: .leading, spacing: 24) {
                            heading
                            unavailable
                        }
                    } else if split {
                        HStack(spacing: 28) {
                            tickets(width: min(width - 252, 420))
                            VStack(alignment: .leading, spacing: 24) {
                                heading
                                actions(stacked: true)
                            }
                            .frame(width: 224)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 24) {
                            heading
                            tickets(width: width)
                            actions(stacked: typeSize.isAccessibilitySize)
                        }
                    }
                }
                .frame(width: width)
                .padding(.top, split ? 14 : 28).padding(.bottom, split ? 14 : 22)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                    if !split { contentHeight = height }
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(idealHeight: contentHeight)
        .foregroundStyle(Cinema.ink)
        .presentationBackground(Cinema.surface)
        .presentationCornerRadius(32)
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(contentHeight)])
        .modifier(TicketSheetSize())
        .onChange(of: store.cards, initial: true) {
            if seat == nil { deal() }
        }
        .onChange(of: seat) { headingFocused = true }
        .task(id: [movie?.key, companion.tmdbPreferences?.effectiveLanguage]) { await loadCredits() }
        .sheet(isPresented: $editing) {
            TicketPreferences(initial: preferences) { choice in
                preferences = choice
                deal()
            }
        }
        .sheet(item: $details) { film in
            HomeMediaDetailView(item: film, api: api, detailCache: $cache, selectedDetent: $detent)
        }
    }

    private var heading: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(movie == nil ? "今晚看什么" : "今晚放映").font(Cinema.heading(30))
                if store.cards.count >= 3 || movie != nil {
                    Text(subtitle).font(.subheadline).foregroundStyle(Cinema.quiet)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($headingFocused)
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.weight(.medium))
                    .frame(width: 36, height: 36)
                    .background(Cinema.ink.opacity(0.09), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
            .accessibilityIdentifier("tonight.close")
        }
    }

    private var subtitle: String {
        if let seat {
            if let director { return "导演 · " + director }
            return seat.label
        }
        return hand.isEmpty ? "该类型的影片不足三部" : "选一张电影票，揭晓片名"
    }

    @ViewBuilder private var unavailable: some View {
        if store.isLoading {
            CinemaLoading("正在加载影片").frame(maxWidth: .infinity, minHeight: 180)
        } else {
            ContentUnavailableView {
                Label(store.errorMessage == nil ? "推荐影片不足三部" : "暂时无法加载影片", systemImage: "film")
            } actions: {
                Button("重试") { Task { await store.reload() } }
                    .foregroundStyle(Cinema.accent)
            }
        }
    }

    private struct TicketImage: Equatable {
        let item: ForYouItem?
        let pixels: Int
    }

    private func tickets(width: CGFloat) -> some View {
        let face = width * CinemaTicket.faceFraction
        let pixels = BackdropSize.pixels(CGSize(width: face, height: face / CinemaTicket.imageRatio), scale: scale)
        let gap: CGFloat = 10
        let cardWidth = max(0, (width - 2 * gap) / 3)
        return ZStack {
            HStack(spacing: gap) {
                ForEach(CinemaSeat.allCases) { place in
                    let candidate = hand.indices.contains(place.index) ? hand[place.index].item : nil
                    Button {
                        guard seat == nil, candidate != nil else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.48)) { seat = place }
                    } label: {
                        TicketBack(seat: place, width: cardWidth, gap: gap)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tonight.seat.\(place.rawValue)")
                    .accessibilityLabel(place.label)
                    .accessibilityHint("揭晓这张票对应的电影")
                    .modifier(TicketTurn(angle: seat == place ? -180 : 0,
                                         toCenter: CGFloat(1 - place.index) * (cardWidth + gap)))
                    .opacity(seat == nil || seat == place ? 1 : 0)
                    .zIndex(seat == place ? 1 : 0)
                    .task(id: TicketImage(item: candidate, pixels: pixels), priority: .utility) {
                        if let candidate { await preload(candidate, pixels: pixels) }
                    }
                }
            }
            .opacity(hand.isEmpty ? 0.4 : 1)
            .disabled(hand.isEmpty || seat != nil)
            .accessibilityHidden(hand.isEmpty || seat != nil)
            .phaseAnimator([false, true], trigger: hand.map(\.id)) { tickets, raised in
                tickets.offset(y: raised && !reduceMotion ? -6 : 0)
            } animation: { _ in reduceMotion ? nil : .easeInOut(duration: 0.14) }

            if let seat, let movie {
                TonightResult(item: movie, seat: seat, scene: scenes[movie], width: width) {
                    details = movie.mediaDetailItem
                }
                .transition(reduceMotion ? .identity : .modifier(active: TicketTurn(angle: 180), identity: TicketTurn(angle: 0)))
            }
        }
        .frame(width: width)
        .frame(minHeight: CinemaTicket.minimumHeight(width: width))
        .sensoryFeedback(.selection, trigger: seat)
    }

    @ViewBuilder private func actions(stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        if let movie {
            TicketResultActions(item: movie, layout: layout, stacked: stacked) {
                deal(avoiding: [movie.key])
            } showDetails: { film in
                details = film
            }
            .id(movie.key)
        } else {
            drawActions(layout: layout, stacked: stacked)
        }
    }

    private func drawActions(layout: AnyLayout, stacked: Bool) -> some View {
        layout {
            Button("调整偏好", systemImage: "slider.horizontal.3") { editing = true }
                .frame(minHeight: 44).foregroundStyle(Cinema.quiet)
                .accessibilityIdentifier("tonight.preferences")
            if !stacked { Spacer(minLength: 8) }
            if hand.isEmpty {
                Button("查看全部类型") {
                    preferences.genre = .any
                    deal()
                }.frame(minHeight: 44).foregroundStyle(Cinema.accent)
            } else if canShuffle {
                Button {
                    deal(avoiding: Set(hand.map { $0.item.key }))
                } label: {
                    Label("换一批", systemImage: "arrow.counterclockwise")
                        .padding(.horizontal, 18).frame(minHeight: 44)
                        .overlay(Capsule().strokeBorder(Cinema.ink.opacity(0.18)))
                }
                .accessibilityIdentifier("tonight.shuffle")
            }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(.plain).font(.subheadline.weight(.medium))
    }

    private func deal(avoiding previous: Set<String> = []) {
        let drawn = ForYouDrawBuilder.draw(from: store.cards, preferences: preferences,
                                           seed: .random(in: 0...Int.max), count: 4, avoiding: previous)
        canShuffle = drawn.count > 3
        // Keep only the current hand's references. LineupArtwork owns the bounded, per-account cache.
        let next = drawn.count >= 3 ? drawn.prefix(3).shuffled() : []
        let items = Set(next.map(\.item))
        scenes = scenes.filter { items.contains($0.key) }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            hand = next
            seat = nil
        }
    }

    private func preload(_ item: ForYouItem, pixels: Int) async {
        let url = HomeImageURLResolver.resolvedURL(path: item.heroPath, baseURL: api.baseURL)
        let poster = HomeImageURLResolver.resolvedURL(path: item.imagePath, baseURL: api.baseURL)
        guard let scene = await store.artwork.backdrop(url, poster: poster, scale: scale, api: api, pixels: pixels),
              !Task.isCancelled else { return }
        scenes[item] = scene
    }

    private func loadCredits() async {
        guard let item = movie?.mediaDetailItem, CompanionFilm(home: item).catalogID != nil,
              companion.legacy || companion.can("探索") else { return }
        let key = HomeMediaDetailCacheKey(item: item, language: companion.tmdbPreferences?.effectiveLanguage)
        guard cache.detail(for: key) == nil,
              let response = try? await api.fetchHomeMediaDetail(tmdbID: item.tmdbID, mediaType: item.mediaType),
              !Task.isCancelled, response.code == 0, let detail = response.data else { return }
        cache.store(detail, for: key)
    }
}

private struct TicketSheetSize: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.presentationSizing(.form.fitted(horizontal: false, vertical: true))
        } else {
            content
        }
    }
}

private struct TicketTurn: ViewModifier, Animatable {
    nonisolated var angle: Double
    let toCenter: CGFloat

    init(angle: Double, toCenter: CGFloat = 0) {
        self.angle = angle
        self.toCenter = toCenter
    }

    nonisolated var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(abs(angle) < 90 ? 1 : 0)
            .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.45)
            .offset(x: toCenter * min(1, abs(angle) / 90))
    }
}

private struct TicketResultActions: View {
    let item: ForYouItem
    let layout: AnyLayout
    let stacked: Bool
    let redraw: () -> Void
    let showDetails: (MediaDetailItem) -> Void
    @Environment(CompanionSession.self) private var companion

    var body: some View {
        let target = companion.canWatchLater ? WatchTarget(movie: item) : nil
        VStack(spacing: 10) {
            layout {
                Button("再抽一次", systemImage: "arrow.counterclockwise", action: redraw)
                    .frame(minHeight: 44).foregroundStyle(Cinema.quiet)
                    .accessibilityIdentifier("tonight.redraw")
                if !stacked { Spacer(minLength: 0) }
                if let target {
                    WatchLaterButton(store: companion.watchLater, target: target, season: 1, placement: .tonight)
                } else if let url = item.playbackLink {
                    Link(destination: url) {
                        Label("打开 " + item.serverLabel, systemImage: "arrow.up.right")
                            .padding(.horizontal, 16).frame(minHeight: 44)
                            .foregroundStyle(Cinema.paper).background(Cinema.ink, in: Capsule())
                    }
                } else if let film = item.mediaDetailItem {
                    Button("影片详情") { showDetails(film) }.frame(minHeight: 44)
                }
            }
            .font(.subheadline.weight(.medium))
            if target != nil { WatchLaterError(store: companion.watchLater) }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(.plain)
    }
}

private struct TonightResult: View {
    let item: ForYouItem
    let seat: CinemaSeat
    let scene: StillImage?
    let width: CGFloat
    let showDetail: () -> Void

    var body: some View {
        Group {
            if item.mediaDetailItem != nil {
                Button(action: showDetail) { ticket }
                    .accessibilityHint("查看影片详情")
            } else if let url = item.playbackLink {
                Link(destination: url) { ticket }
            } else {
                ticket
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if item.mediaDetailItem != nil {
                Button("影片详情", systemImage: "info.circle", action: showDetail)
            }
            if let url = item.playbackLink {
                Link(destination: url) { Label("打开 " + item.serverLabel, systemImage: "arrow.up.right") }
            }
        }
    }

    private var ticket: some View {
        CinemaTicket(item: item, seat: seat, scene: scene, width: width)
    }
}

private extension ForYouItem {
    var serverLabel: String {
        switch mediaServer?.lowercased() {
        case "emby": "Emby"
        case "jellyfin": "Jellyfin"
        case "plex": "Plex"
        default: "媒体服务器"
        }
    }
}

private struct TicketPreferences: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ForYouDrawPreferences
    let apply: (ForYouDrawPreferences) -> Void

    init(initial: ForYouDrawPreferences, apply: @escaping (ForYouDrawPreferences) -> Void) {
        // A draft belongs to this presentation. Cancelling leaves the current hand intact.
        _draft = State(initialValue: initial)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    choices("片长", ForYouDrawDuration.allCases, selection: $draft.duration, title: \.title)
                    choices("类型", ForYouDrawGenre.allCases, selection: $draft.genre, title: \.title)
                    choices("氛围", ForYouDrawMood.allCases, selection: $draft.mood, title: \.title)
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                Button {
                    apply(draft)
                    dismiss()
                } label: {
                    Text("抽三张票").font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(Cinema.paper).background(Cinema.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Cinema.surface)
            }
            .navigationTitle("调整偏好").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .background(Cinema.surface.ignoresSafeArea())
        }
        .presentationDetents([.height(590), .large])
        .presentationDragIndicator(.visible)
    }

    private func choices<Option: Identifiable & Hashable>(_ heading: String, _ options: [Option],
                                                          selection: Binding<Option>, title: KeyPath<Option, String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
            HomeRatingFlowLayout(spacing: 8) {
                ForEach(options) { option in
                    let selected = selection.wrappedValue == option
                    Button {
                        selection.wrappedValue = option
                    } label: {
                        Text(option[keyPath: title]).font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .foregroundStyle(selected ? Cinema.paper : Cinema.ink)
                            .background(selected ? Cinema.ink : Cinema.wash, in: Capsule())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}
