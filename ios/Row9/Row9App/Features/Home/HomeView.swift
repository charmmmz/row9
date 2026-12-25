import SwiftUI
import UIKit

typealias HomeViewAPI = HomeAPI & HomeFeaturedAPI & HomeDetailAPI
    & PlaybackAPI & ForYouAPI & AuthenticatedImageAPI

private enum HomeDestination: Hashable {
    case lineup(start: String)
    case continueWatching
    case festival(start: String)
    case playback
    case explore
    case saved
}

struct HomeSectionTitle: View {
    let title: String
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 3 : 6) {
            Text(title)
            Image(systemName: "chevron.right")
                .font(compact ? .caption2.weight(.semibold) : .body.weight(.semibold))
                .accessibilityHidden(true)
        }
    }
}

struct HomeSectionButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HomeSectionTitle(title: title).font(Cinema.heading(23))
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
    }
}

struct HomeView: View {
    @Environment(CompanionSession.self) private var companion: CompanionSession?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var store: HomeStore
    @State private var charts = DiscoveryChartStore()
    @State private var featuredStore: HomeFeaturedStore
    let forYouStore: ForYouStore
    @State private var playbackStore: PlaybackStore
    @State private var pullingToRefresh = false
    @State private var selectedItem: MediaDetailItem?
    @State private var destination: HomeDestination?
    @State private var customizing = false
    @AppStorage("discovery.home.posters") private var posters = true
    @AppStorage("discovery.home.density") private var density = HomeDensity.standard
    private var posterDensity: HomeDensity? { posters ? density : nil }
    private var shelves: [HomeShelf] { companion?.homeLayout.layout.visible ?? HomeShelf.allCases }
    private var shouldLoadFavorites: Bool {
        guard let companion, companion.canFavorite, shelves.contains(.saved) else { return false }
        return !companion.canSyncHome || companion.homeLayout.layout.revision != nil || companion.homeLayout.loadFailed
    }
    private var lineupArtwork: LineupArtwork { forYouStore.artwork }
    @State private var sectionDetail: MediaDetailItem?
    @State private var selectedDetailDetent: PresentationDetent = .medium
    @State private var detailCache = HomeMediaDetailCache()

    private let detailAPI: any HomeDetailAPI
    private let authenticatedImageAPI: any AuthenticatedImageAPI
    private let imageBaseURL: URL?

    init(
        api: any HomeViewAPI,
        imageBaseURL: URL? = nil,
        recommendations: ForYouStore? = nil
    ) {
        _store = State(initialValue: HomeStore(api: api))
        _featuredStore = State(initialValue: HomeFeaturedStore(api: api))
        forYouStore = recommendations ?? ForYouStore(api: api)
        _playbackStore = State(initialValue: PlaybackStore(api: api))
        self.detailAPI = api
        self.authenticatedImageAPI = api
        self.imageBaseURL = imageBaseURL
    }

    private var logoTargets: [FilmLogoTarget] {
        guard let companion, companion.logoPreload, !companion.legacy else { return [] }
        var items = forYouStore.lineup.prefix(5).compactMap(\.mediaDetailItem)
        if items.isEmpty, let movie = featuredStore.movie { items.append(movie.mediaDetailItem) }
        if shelves.contains(.resume) { items += forYouStore.inProgress.prefix(3).map(\.resumeDetailItem) }
        if shelves.contains(.festival), let festival = forYouStore.festival {
            items += festival.initialPosters.map(\.resumeDetailItem)
        }
        let library = companion.can("我的媒体库")
        var targets = items.compactMap { FilmLogoTarget(CompanionFilm(home: $0), library: library) }
        if !companion.charts.isEmpty {
            targets += charts.films.prefix(8).compactMap { FilmLogoTarget($0, library: library) }
        } else if usesLegacyExplore {
            targets += store.items.prefix(8).compactMap { FilmLogoTarget(CompanionFilm(home: $0.mediaDetailItem), library: library) }
        }
        return targets
    }

    @ViewBuilder var body: some View {
        if let issue = companion?.initialConnectionIssue, store.errorMessage != nil,
           store.items.isEmpty, forYouStore.lineup.isEmpty, forYouStore.inProgress.isEmpty,
           forYouStore.festival == nil, featuredStore.movie == nil, playbackStore.sessions.isEmpty {
            ServerUnavailableView(issue: issue)
        } else {
            feed
        }
    }

    private var feed: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                homeControls
                if !forYouStore.lineup.isEmpty || forYouStore.canUndoFeedback {
                    CinemaLineup(store: forYouStore, api: authenticatedImageAPI, baseURL: imageBaseURL,
                                 display: .preview { destination = .lineup(start: $0) }, artwork: lineupArtwork,
                                 posterDensity: posterDensity, show: openFilm)
                } else if forYouStore.isLoading {
                    LineupPlaceholder()
                } else if featuredStore.movie != nil || featuredStore.isLoading {
                    HomeFeaturedSection(
                        movie: featuredStore.movie,
                        personalized: featuredStore.personalized,
                        isLoading: featuredStore.isLoading,
                        isSwitching: featuredStore.isSwitching,
                        canLoadNext: featuredStore.canLoadNext,
                        isAddingToContinue: featuredStore.isAddingToContinue,
                        isInContinueWatching:
                            featuredStore.isCurrentInContinueWatching,
                        imageBaseURL: imageBaseURL,
                        imageAPI: authenticatedImageAPI,
                        onShowDetails: { movie in
                            selectedDetailDetent = .medium
                            selectedItem = movie.mediaDetailItem
                        },
                        onOpenMediaServer: { url in
                            UIApplication.shared.open(url, options: [:])
                        },
                        onAddToContinue: {
                            Task {
                                await featuredStore
                                    .addCurrentToContinueWatching()
                            }
                        },
                        onLoadNext: {
                            Task {
                                await featuredStore.loadNext()
                            }
                        }
                    )
                    .padding(.horizontal)
                }

                ForEach(shelves, id: \.self) { shelf in homeShelf(shelf) }
                if !playbackStore.sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HomeSectionButton(title: "正在播放") { destination = .playback }
                            .accessibilityIdentifier("playback.all")
                        CurrentPlaybackSection(sessions: playbackStore.sessions, imageBaseURL: imageBaseURL)
                    }
                    .padding(.horizontal)
                }

                exploreSection { destination = .explore }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .background(.clear)
        .background(Cinema.paper)
        .foregroundStyle(Cinema.ink)
        .sheet(isPresented: $customizing) {
            if let companion {
                HomeCustomization(store: companion.homeLayout, sync: companion.canSyncHome, density: $density)
            }
        }
        .task(id: companion?.canSyncHome) { await refreshLayout() }
        .onChange(of: phase) {
            if phase == .active && !customizing { Task { await refreshLayout() } }
        }
        .task(id: shouldLoadFavorites) { await refreshFavorites() }
        .refreshable {
            pullingToRefresh = true
            defer { pullingToRefresh = false }
            async let preferences: Void = refreshPreferences()
            await forYouStore.reload()
            if forYouStore.lineup.isEmpty { await featuredStore.reloadCurrent() }
            if usesLegacyExplore { await store.loadInitial() } else { await refreshCharts() }
            await playbackStore.load()
            await preferences
        }
        .task(id: logoTargets, priority: .utility) {
            let targets = logoTargets
            guard !targets.isEmpty, let companion else { return }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            await companion.filmLogos.preload(targets, using: companion.api)
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            await companion.filmLogos.preload(targets, using: companion.api)
        }
        .task { await playbackStore.load() }
        .task {
            await forYouStore.loadIfNeeded()
            if forYouStore.lineup.isEmpty { await featuredStore.loadIfNeeded() }
        }
        .navigationDestination(item: $destination) { section in
            Group {
                if section == .saved, let companion, companion.canFavorite {
                    FavoritesPage(session: companion)
                } else if section == .explore && companion?.charts.isEmpty == false {
                    sectionScroll(section).refreshable { await refreshCharts() }
                } else {
                    sectionScroll(section)
                }
            }
            .background(Cinema.paper)
            .foregroundStyle(Cinema.ink)
            .navigationTitle(sectionTitle(section))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $sectionDetail, content: filmDetail)
        }
        .sheet(item: $selectedItem, content: filmDetail)
    }

    private var homeControls: some View {
        CompanionHeader(title: "发现") {
            if let companion {
                Button { customizing = true } label: {
                    Label("定制首页", systemImage: "slider.horizontal.3")
                        .font(.subheadline).frame(minHeight: 44)
                }
                .disabled(companion.permissions == nil && !companion.legacy)
                .accessibilityIdentifier("home.customize")
            }
            Button { posters.toggle() } label: {
                Image(systemName: posters ? "list.bullet" : "square.grid.2x2")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(posters ? "首页切换到列表" : "首页切换到海报墙")
            .accessibilityIdentifier("home.layout")
        }
    }

    private func refreshLayout() async {
        if let companion, companion.canSyncHome { await companion.homeLayout.load() }
    }

    private func refreshPreferences() async {
        let alreadyVisible = shouldLoadFavorites
        await refreshLayout()
        // A newly visible favorites shelf starts its own request.
        if alreadyVisible { await refreshFavorites() }
    }

    private func refreshFavorites() async {
        if let companion, shouldLoadFavorites, !companion.favorites.loading {
            await companion.favorites.reload(companion.api)
        }
    }

    @ViewBuilder private func homeShelf(_ shelf: HomeShelf) -> some View {
        switch shelf {
        case .resume:
            let items = forYouStore.inProgress
            if !items.isEmpty {
                if posters {
                    ContinueRail(items: items, density: density, api: authenticatedImageAPI, baseURL: imageBaseURL,
                                 openAll: { destination = .continueWatching }, show: showDetail)
                } else {
                    HomeSectionButton(title: shelf.title) { destination = .continueWatching }
                        .accessibilityIdentifier("continue.all").padding(.horizontal, 18)
                    HomeSectionFilms(source: .continueWatching(items), preview: true,
                                     api: authenticatedImageAPI, baseURL: imageBaseURL,
                                     artwork: lineupArtwork, show: showDetail)
                }
            }
        case .festival:
            if let festival = forYouStore.festival {
                if posters {
                    FestivalShelf(festival: festival, api: authenticatedImageAPI, baseURL: imageBaseURL,
                                  artwork: lineupArtwork, openAll: { destination = .festival(start: $0) },
                                  show: { showDetail($0.resumeDetailItem) })
                } else {
                    let start = festival.films[festival.index(for: nil)].key
                    HomeSectionButton(title: shelf.title) { destination = .festival(start: start) }
                        .padding(.horizontal, 18)
                    HomeSectionFilms(source: .festival(festival, start: start),
                                     api: authenticatedImageAPI, baseURL: imageBaseURL,
                                     artwork: lineupArtwork, show: showDetail)
                }
            }
        case .saved:
            if let companion, companion.canFavorite {
                HomeFavoritesShelf(session: companion, density: posterDensity) { destination = .saved }
            }
        case .recent, .trending, .similar, .rated:
            HomeRecommendationShelf(shelf: shelf, store: forYouStore, api: authenticatedImageAPI,
                                    baseURL: imageBaseURL, density: posterDensity, show: showDetail)
        }
    }

    private func sectionScroll(_ section: HomeDestination) -> some View {
        ScrollView {
            sectionContent(section)
                .padding(.top, 12)
                .padding(.bottom, 24)
        }
    }

    private func sectionTitle(_ section: HomeDestination) -> String {
        switch section {
        case .lineup: forYouStore.lineupTitle
        case .continueWatching: "继续观看"
        case .festival: "本周影展"
        case .playback: "正在播放"
        case .explore: companion?.charts.isEmpty == false ? "榜单" : "探索"
        }
    }

    @ViewBuilder private func sectionContent(_ section: HomeDestination) -> some View {
        switch section {
        case .lineup(let start):
            CinemaLineup(store: forYouStore, api: authenticatedImageAPI, baseURL: imageBaseURL,
                         display: .full(start: start), artwork: lineupArtwork, show: openFilm)
        case .continueWatching:
            HomeSectionFilms(source: .continueWatching(forYouStore.inProgress),
                             api: authenticatedImageAPI, baseURL: imageBaseURL, artwork: lineupArtwork, show: showDetail)
        case .festival(let start):
            if let festival = forYouStore.festival {
                HomeSectionFilms(source: .festival(festival, start: start),
                                 api: authenticatedImageAPI, baseURL: imageBaseURL, artwork: lineupArtwork, show: showDetail)
            } else {
                ContentUnavailableView("暂无影展影片", systemImage: "film")
            }
        case .playback:
            CurrentPlaybackSection(sessions: playbackStore.sessions, imageBaseURL: imageBaseURL)
                .padding(.horizontal)
        case .explore:
            exploreSection(openAll: nil)
        case .saved:
            EmptyView()
        }
    }

    private var usesLegacyExplore: Bool {
        guard let companion else { return true }
        return companion.legacy || companion.initialConnectionIssue != nil
            || (companion.can("探索") && companion.charts.isEmpty)
    }

    private func refreshCharts() async {
        guard let companion, let selection = charts.current(in: companion.charts) else { return }
        await charts.load(selection.query(region: store.effectiveRegion), .refresh, fetch: companion.api.discoveryChart)
    }

    @ViewBuilder private func exploreSection(openAll: (() -> Void)?) -> some View {
        if let companion, let selection = charts.current(in: companion.charts) {
            DiscoveryCharts(session: companion, store: charts, selection: selection, home: store,
                            artwork: lineupArtwork, openAll: openAll, homeDensity: posterDensity)
        } else if usesLegacyExplore {
            legacyExplore(openAll: openAll).task { await store.loadIfNeeded() }
        }
    }

    private func legacyExplore(openAll: (() -> Void)?) -> some View {
        let flushList = !store.items.isEmpty && store.errorMessage == nil
        return VStack(alignment: .leading, spacing: flushList ? 0 : 16) {
            HomeHeader(store: store, region: store.selectedGroup == .popular ? regionTitle : nil,
                       openAll: openAll, select: selectFeed, selectRegion: selectRegion)

            if let errorMessage = store.errorMessage, !store.failedLoadingMore {
                ServerNotice(message: errorMessage) { await store.loadInitial() }
                    .padding(.horizontal)
            }

            if store.items.isEmpty {
                if store.errorMessage == nil && !pullingToRefresh {
                    HomeEmptyState(isLoading: store.isLoading)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 56)
                }
            } else {
                HomeFilmList(
                    items: store.items,
                    ratingSource: (store.loadedFeedKey?.group ?? store.selectedGroup).posterRatingSource,
                    isRefreshing: !pullingToRefresh && HomePosterLoadingPresentation.showsRefreshOverlay(
                        isRefreshingItems: store.isRefreshingItems,
                        itemCount: store.items.count
                    ),
                    imageBaseURL: imageBaseURL, api: authenticatedImageAPI, artwork: lineupArtwork,
                    posterDensity: openAll == nil ? nil : posterDensity,
                    onSelect: { showDetail($0.mediaDetailItem) },
                    onLastItemAppear: {
                        Task {
                            await store.loadMore()
                        }
                    }
                )
                .id(store.loadedFeedKey)
                if let errorMessage = store.errorMessage, store.failedLoadingMore {
                    ServerNotice(message: errorMessage) { await store.loadMore() }
                        .padding()
                }
                if HomePosterLoadingPresentation.showsPaginationSpinner(
                    isLoading: store.isLoading,
                    isRefreshingItems: store.isRefreshingItems,
                    itemCount: store.items.count
                ) {
                    CinemaLoading("正在加载更多")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
            }
        }
    }

    private func filmDetail(_ item: MediaDetailItem) -> some View {
        HomeMediaDetailView(
            item: item,
            api: detailAPI,
            detailCache: $detailCache,
            selectedDetent: $selectedDetailDetent
        )
    }

    private func openFilm(_ film: ForYouItem) {
        if let item = film.mediaDetailItem {
            showDetail(item)
        } else if let url = film.playbackLink {
            openURL(url)
        }
    }

    private func showDetail(_ item: MediaDetailItem) {
        selectedDetailDetent = .medium
        if destination != nil { sectionDetail = item } else { selectedItem = item }
    }

    private func selectFeed(_ filter: HomeFeedFilter) {
        guard store.selectedFilter != filter else { return }
        store.select(explore: filter)
        Task { await store.loadInitial() }
    }

    private var regionTitle: String {
        guard let code = store.effectiveRegion else { return "自动" }
        return Locale(identifier: "zh-Hans").localizedString(forRegionCode: code) ?? code
    }

    private func selectRegion(_ selection: HomeRegionSelection) {
        store.regionSelection = selection
        if store.selectedGroup == .popular {
            Task {
                await store.loadInitial()
            }
        }
    }

}

private struct CurrentPlaybackSection: View {
    let sessions: [MobilePlaybackSession]
    let imageBaseURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(sessions) { session in
                CurrentPlaybackRow(session: session, imageBaseURL: imageBaseURL)

                if session.id != sessions.last?.id {
                    Divider()
                        .padding(.leading, 74)
                }
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
        )
    }
}

private struct CurrentPlaybackRow: View {
    let session: MobilePlaybackSession
    let imageBaseURL: URL?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HomeRemoteImage(
                path: session.imagePath,
                baseURL: imageBaseURL,
                contentMode: .fit
            )
            .aspectRatio(HomePosterLayout.posterAspectRatio, contentMode: .fit)
            .frame(width: 54)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(session.title.isEmpty ? "正在播放" : session.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Label(PlaybackDisplay.stateText(for: session), systemImage: PlaybackDisplay.stateIcon(for: session))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                }

                Text(PlaybackDisplay.detailText(for: session))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                ProgressView(value: PlaybackDisplay.progressValue(for: session))
                    .tint(.accentColor)

                Text(PlaybackDisplay.timeText(for: session))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }
}

enum PlaybackDisplay {
    static func progressValue(for session: MobilePlaybackSession) -> Double {
        min(1, max(0, session.progress / 100))
    }

    static func detailText(for session: MobilePlaybackSession) -> String {
        [
            session.user,
            session.device,
            session.client
        ]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: " / ")
    }

    static func timeText(for session: MobilePlaybackSession) -> String {
        if let subtitle = session.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subtitle.isEmpty {
            return subtitle
        }

        guard session.durationSeconds > 0 else {
            return "\(Int(session.progress.rounded()))%"
        }

        return "\(format(seconds: session.positionSeconds)) / \(format(seconds: session.durationSeconds))"
    }

    static func stateText(for session: MobilePlaybackSession) -> String {
        switch session.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "paused", "pause":
            return "暂停"
        case "idle", "stopped", "stop":
            return "停止"
        default:
            return "播放"
        }
    }

    static func stateIcon(for session: MobilePlaybackSession) -> String {
        switch session.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "paused", "pause":
            return "pause.fill"
        case "idle", "stopped", "stop":
            return "stop.fill"
        default:
            return "play.fill"
        }
    }

    private static func format(seconds: Int) -> String {
        let safeSeconds = max(0, seconds)
        let hours = safeSeconds / 3600
        let minutes = (safeSeconds % 3600) / 60
        let remainingSeconds = safeSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }
}

enum HomeFeaturedHeroLayout {
    static let height: CGFloat = 330
}

private struct HomeFeaturedSection: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    let movie: LibraryFeaturedMovie?
    let personalized: Bool
    let isLoading: Bool
    let isSwitching: Bool
    let canLoadNext: Bool
    let isAddingToContinue: Bool
    let isInContinueWatching: Bool
    let imageBaseURL: URL?
    let imageAPI: any AuthenticatedImageAPI
    let onShowDetails: (LibraryFeaturedMovie) -> Void
    let onOpenMediaServer: (URL) -> Void
    let onAddToContinue: () -> Void
    let onLoadNext: () -> Void

    var body: some View {
        ZStack {
            if let movie {
                HomeFeaturedHero(
                    movie: movie,
                    personalized: personalized,
                    canLoadNext: canLoadNext,
                    isAddingToContinue: isAddingToContinue,
                    isInContinueWatching: isInContinueWatching,
                    imageBaseURL: imageBaseURL,
                    imageAPI: imageAPI,
                    onShowDetails: {
                        onShowDetails(movie)
                    },
                    onOpenMediaServer: {
                        if let url = movie.mediaServerURL {
                            onOpenMediaServer(url)
                        }
                    },
                    onAddToContinue: onAddToContinue,
                    onLoadNext: onLoadNext
                )
                .id(movie.id)
                .transition(.opacity.combined(with: .scale(scale: 0.995)))
                .opacity(isSwitching ? 0.46 : 1)
                .scaleEffect(isSwitching ? 0.995 : 1)
                .allowsHitTesting(!isSwitching)
            } else {
                HomeFeaturedSkeleton()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: HomeFeaturedHeroLayout.height)
        .animation(
            accessibilityReduceMotion ? nil : .easeInOut(duration: 0.28),
            value: movie?.id
        )
        .animation(
            accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2),
            value: isSwitching
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(movie == nil && isLoading ? "正在加载馆藏推荐" : "馆藏推荐")
    }
}

private struct HomeFeaturedHero: View {
    let movie: LibraryFeaturedMovie
    let personalized: Bool
    let canLoadNext: Bool
    let isAddingToContinue: Bool
    let isInContinueWatching: Bool
    let imageBaseURL: URL?
    let imageAPI: any AuthenticatedImageAPI
    let onShowDetails: () -> Void
    let onOpenMediaServer: () -> Void
    let onAddToContinue: () -> Void
    let onLoadNext: () -> Void

    private var ratingBadges: [HomeDetailRatingBadge] {
        HomeDetailRating.badges(for: movie.mediaDetailItem, limit: 3)
    }

    private var facts: String {
        var values: [String] = []
        if let year = movie.year?.nilIfEmpty {
            values.append(year)
        }
        values.append(contentsOf: movie.genres.prefix(2))
        if movie.runtimeMinutes > 0 {
            values.append("\(movie.runtimeMinutes) min")
        }
        return values.joined(separator: " · ")
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HomeAuthenticatedRemoteImage(
                path: movie.backdropPath ?? movie.posterPath,
                baseURL: imageBaseURL,
                api: imageAPI
            )

            LinearGradient(
                colors: [
                    .black.opacity(0.22),
                    .black.opacity(0.58),
                    .black.opacity(0.94)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            LinearGradient(
                colors: [
                    .black.opacity(0.88),
                    .black.opacity(0.34),
                    .clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            VStack(alignment: .leading, spacing: 9) {
                Text(personalized ? "FOR YOU" : "LIBRARY PICK")
                    .font(.caption2.weight(.bold))
                    .tracking(1.4)
                    .foregroundStyle(.white.opacity(0.76))

                Text(movie.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let reason = movie.reason?.nilIfEmpty {
                    Text(reason)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.blue.opacity(0.72), in: Capsule())
                        .lineLimit(1)
                }

                if !facts.isEmpty {
                    Text(facts)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }

                if let overview = movie.overview?.nilIfEmpty {
                    Text(overview)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(2)
                }

                if !ratingBadges.isEmpty {
                    HomeRatingFlowLayout(spacing: 7) {
                        ForEach(ratingBadges) { badge in
                            HomeDetailRatingBadgeView(badge: badge)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button("Details", action: onShowDetails)
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)

                    if movie.mediaServerURL != nil {
                        HStack(spacing: 0) {
                            Button(action: onOpenMediaServer) {
                                MediaServerBrandLabel(mediaServer: movie.mediaServer)
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                            }
                            .buttonStyle(.plain)

                            if movie.mediaServer == "emby" {
                                Rectangle()
                                    .fill(.white.opacity(0.34))
                                    .frame(width: 1, height: 20)

                                Button(action: onAddToContinue) {
                                    Group {
                                        if isAddingToContinue {
                                            CinemaLoading("正在加入继续观看", iconOnly: true, tint: .white)
                                        } else {
                                            Image(
                                                systemName: isInContinueWatching
                                                    ? "checkmark"
                                                    : "plus"
                                            )
                                        }
                                    }
                                    .frame(width: 38, height: 34)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(
                                    isAddingToContinue || isInContinueWatching
                                )
                                .accessibilityLabel(
                                    isInContinueWatching
                                        ? "Already in Continue Watching"
                                        : "Add to Continue Watching"
                                )
                            }
                        }
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.08))
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: 8,
                                style: .continuous
                            )
                        )
                        .overlay {
                            RoundedRectangle(
                                cornerRadius: 8,
                                style: .continuous
                            )
                            .stroke(.white.opacity(0.86), lineWidth: 1)
                        }
                    }

                    Button(action: onLoadNext) {
                        Label("Next", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .disabled(!canLoadNext)
                }
                .font(.subheadline.weight(.semibold))
            }
            .padding(18)
            .frame(maxWidth: 560, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: HomeFeaturedHeroLayout.height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.24), radius: 18, y: 10)
    }
}

private struct HomeFeaturedSkeleton: View {
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.white.opacity(0.08))

            LinearGradient(
                colors: [.clear, .black.opacity(0.68)],
                startPoint: .top,
                endPoint: .bottom
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 4)
                    .frame(width: 72, height: 10)
                RoundedRectangle(cornerRadius: 8)
                    .frame(width: 230, height: 32)
                RoundedRectangle(cornerRadius: 5)
                    .frame(width: 174, height: 20)
                RoundedRectangle(cornerRadius: 4)
                    .frame(maxWidth: 310)
                    .frame(height: 12)
                RoundedRectangle(cornerRadius: 8)
                    .frame(width: 206, height: 32)
            }
            .foregroundStyle(.white.opacity(0.16))
            .padding(18)
            .redacted(reason: .placeholder)
        }
        .frame(maxWidth: .infinity)
        .frame(height: HomeFeaturedHeroLayout.height)
        .accessibilityHidden(true)
    }
}

private struct HomeHeader: View {
    let store: HomeStore
    let region: String?
    let openAll: (() -> Void)?
    let select: (HomeFeedFilter) -> Void
    let selectRegion: (HomeRegionSelection) -> Void
    @State private var isShowingRegionSheet = false
    private var filter: HomeFeedFilter { store.selectedFilter }
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var minimumTabWidth: CGFloat = 48

    var body: some View {
        VStack(spacing: 0) {
            if size == .regular && typeSize <= .large {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 24) {
                        title.fixedSize()
                        tabs.frame(width: 400)
                        Spacer(minLength: 0)
                        controls.fixedSize()
                    }
                    compact
                }
            } else {
                compact
            }
        }
        .background(alignment: .bottom) { Cinema.line.frame(height: 0.6) }
        .padding(.horizontal, 18)
        .padding(.top, 11)
        .sheet(isPresented: $isShowingRegionSheet) {
            HomeRegionSelectionSheet(selection: store.regionSelection, effectiveRegion: store.effectiveRegion,
                                     onSelect: selectRegion)
        }
    }

    private var compact: some View {
        VStack(spacing: 0) {
            if openAll != nil || region != nil {
                HStack {
                    title
                    Spacer()
                    controls
                }
            }
            ViewThatFits(in: .horizontal) {
                tabs
                ScrollView(.horizontal) { tabs.fixedSize() }.scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder private var title: some View {
        if let openAll {
            HomeSectionButton(title: "探索", action: openAll)
                .accessibilityIdentifier("explore.all")
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if let region {
                Button { isShowingRegionSheet = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                        Text(region).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline).foregroundStyle(Cinema.quiet).frame(minHeight: 44)
                }.accessibilityLabel("地区，\(region)")
            }
        }.buttonStyle(.plain)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(HomeFeedFilter.exploreTabs) { tab in
                Button { select(tab) } label: {
                    Text(tab.exploreTitle)
                        .font(.subheadline.weight(tab == filter ? .semibold : .medium))
                        .foregroundStyle(tab == filter ? Cinema.accent : Cinema.quiet)
                        .fixedSize()
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if tab == filter {
                                Capsule().fill(Cinema.vermilion).frame(height: 2)
                            }
                        }
                        .frame(minWidth: max(44, minimumTabWidth), maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == filter ? .isSelected : [])
                .accessibilityIdentifier("explore.\(tab.rawValue)")
            }
        }
    }
}

struct HomeFilmList: View {
    let items: [HomePosterItem]
    let ratingSource: String
    let isRefreshing: Bool
    let imageBaseURL: URL?
    let api: any AuthenticatedImageAPI
    let artwork: LineupArtwork
    var posterDensity: HomeDensity?
    let onSelect: (HomePosterItem) -> Void
    let onLastItemAppear: () -> Void
    var ranked = true

    @State private var expanded: String?
    @State private var visible = Set<Int>()
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let posterDensity {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: posterDensity.width), spacing: 12, alignment: .top)],
                          spacing: 18) {
                    ForEach(Array(items.enumerated()), id: \.element.exploreKey) { index, item in
                        FilmPosterButton(title: item.title, year: filmLine(item.year, item.voteText),
                                         image: item.posterPath, api: api, baseURL: imageBaseURL) { onSelect(item) }
                            .onAppear { if index == items.count - 1 { onLastItemAppear() } }
                    }
                }.padding(.horizontal, 18).padding(.top, 8)
            } else {
                rows
            }
        }
        .opacity(isRefreshing ? 0.46 : 1)
        .allowsHitTesting(!isRefreshing)
        .overlay(alignment: .top) {
            if isRefreshing {
                CinemaLoading("正在刷新影片", iconOnly: true).padding(12)
                    .background(Cinema.surface, in: Circle())
                    .padding(.top, 12)
            }
        }
    }

    private var rows: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.exploreKey) { index, item in
                LineupPreviewRow(item: .explore(item, source: ratingSource), number: ranked ? index + 1 : nil,
                                 active: expanded == item.exploreKey,
                                 followsActive: index > 0 && expanded == items[index - 1].exploreKey,
                                 api: api, baseURL: imageBaseURL,
                                 artwork: artwork, expand: { expanded = item.exploreKey },
                                 open: { onSelect(item) })
                    .accessibilityIdentifier("explore.row.\(index + 1)")
                    .onAppear {
                        visible.insert(index)
                        if index == items.count - 1 { onLastItemAppear() }
                    }
                    .onDisappear { visible.remove(index) }
            }
        }
        .task(id: lookahead, priority: .utility) {
            let upcoming = lookahead
            guard !upcoming.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            for item in upcoming {
                guard !Task.isCancelled else { return }
                let url = HomeImageURLResolver.resolvedURL(path: item.backdropPath, baseURL: imageBaseURL)
                let poster = HomeImageURLResolver.resolvedURL(path: item.posterPath, baseURL: imageBaseURL)
                _ = await artwork.backdrop(url, poster: poster, scale: scale, api: api)
            }
        }
    }

    private var lookahead: [HomePosterItem] {
        guard let last = visible.max() else { return [] }
        return Array(items.dropFirst(last + 1).prefix(3))
    }

}


extension HomeFeedGroup {
    var posterRatingSource: String {
        switch self {
        case .recommend:
            "trakt"
        case .trending, .popular:
            "tmdb"
        }
    }
}

enum HomePosterLayout {
    static let posterAspectRatio: CGFloat = 2.0 / 3.0
}

enum HomePosterLoadingPresentation {
    static func showsRefreshOverlay(isRefreshingItems: Bool, itemCount: Int) -> Bool {
        isRefreshingItems && itemCount > 0
    }

    static func showsPaginationSpinner(isLoading: Bool, isRefreshingItems: Bool, itemCount: Int) -> Bool {
        isLoading && !isRefreshingItems && itemCount > 0
    }
}

struct HomeDetailRatingBadge: Equatable, Hashable, Identifiable {
    let source: String
    let label: String
    let title: String
    let displayText: String
    let logoAssetName: String?
    let url: URL?

    var id: String { "\(source)-\(title)" }
    var isWordmark: Bool { logoAssetName == "rating-imdb" }
}

struct HomeRatingMark: View {
    let badge: HomeDetailRatingBadge
    let size: CGFloat

    var body: some View {
        if let asset = badge.logoAssetName {
            // Show just the lettering in the center of the square IMDb mark.
            let side = badge.isWordmark ? size * 2.3 : size
            Image(asset)
                .renderingMode(.template)
                .resizable().scaledToFit()
                .frame(width: side, height: side)
                .frame(width: badge.isWordmark ? size * 1.9 : size, height: size)
                .clipped()
                .accessibilityHidden(true)
        }
    }
}

enum HomeRatingLogo {
    static func assetName(for source: String) -> String? {
        switch normalizedSource(for: source) {
        case "tmdb":
            return "rating-tmdb"
        case "trakt":
            return "rating-trakt"
        case "douban":
            return "rating-douban"
        case "bangumi":
            return "rating-bangumi"
        case "mdblist":
            return "rating-mdblist"
        case "rotten_tomatoes":
            return "rating-rotten_tomatoes"
        case "rotten_popcorn":
            return "rating-rotten_popcorn"
        case "metacritic":
            return "rating-metacritic"
        case "metacritic_user":
            return "rating-metacritic_user"
        case "imdb":
            return "rating-imdb"
        case "letterboxd":
            return "rating-letterboxd"
        case "rogerebert":
            return "rating-rogerebert"
        case "myanimelist":
            return "rating-myanimelist"
        case "vote":
            return "rating-vote"
        default:
            return nil
        }
    }

    static func normalizedSource(for source: String) -> String {
        switch source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "_") {
        case "豆瓣":
            return "douban"
        case "评分":
            return "vote"
        case "媒体库":
            return "library"
        case "tomatoes", "rt", "rottentomatoes", "烂番茄":
            return "rotten_tomatoes"
        case "popcorn", "audience", "爆米花":
            return "rotten_popcorn"
        case "metacriticuser":
            return "metacritic_user"
        case "mdb":
            return "mdblist"
        case "mal":
            return "myanimelist"
        case "roger_ebert":
            return "rogerebert"
        default:
            return source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "_")
        }
    }

    static func displayName(for source: String, label: String = "") -> String {
        let fallback = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return switch normalizedSource(for: source.nilIfEmpty ?? fallback) {
        case "tmdb": "TMDB"
        case "trakt": "Trakt"
        case "douban": "Douban"
        case "imdb": "IMDb"
        case "metacritic": "MC"
        case "letterboxd": "Letterboxd"
        case "rogerebert": "Ebert"
        case "bangumi": "Bangumi"
        case "rotten_tomatoes": "RT"
        case "rotten_popcorn": "Popcorn"
        case "library": "Library"
        case "vote": normalizedSource(for: fallback) == "library" ? "Library" : "Rating"
        default: fallback.nilIfEmpty ?? source.uppercased()
        }
    }
}

extension HomeMediaRating {
    var visibleSource: String? {
        let key = HomeRatingLogo.normalizedSource(for: source.nilIfEmpty ?? label)
        return key == "mdblist" ? nil : key
    }
}

enum HomePosterRating {
    static func badge(for item: HomePosterItem, source: String?) -> HomeDetailRatingBadge? {
        let requestedSource = HomeRatingLogo.normalizedSource(for: source ?? "")
        guard requestedSource != "mdblist" else { return nil }
        if !requestedSource.isEmpty {
            if let explicitBadge = item.ratings.compactMap({ badge(for: $0, matching: requestedSource) }).first {
                return explicitBadge
            }
            return fallbackBadge(for: item, source: requestedSource)
        }

        return HomeDetailRating.badges(for: item, limit: 1).first
    }

    private static func badge(for rating: HomeMediaRating, matching requestedSource: String) -> HomeDetailRatingBadge? {
        guard rating.visibleSource == requestedSource else {
            return nil
        }
        let displayText = rating.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !displayText.isEmpty, displayText != "0" else {
            return nil
        }
        let label = HomeRatingLogo.displayName(for: rating.source, label: rating.label)
        let title = label.isEmpty ? displayText : "\(label) \(displayText)"
        return HomeDetailRatingBadge(
            source: rating.source,
            label: label,
            title: title,
            displayText: displayText,
            logoAssetName: HomeRatingLogo.assetName(for: rating.source),
            url: nil
        )
    }

    private static func fallbackBadge(for item: HomePosterItem, source: String) -> HomeDetailRatingBadge? {
        guard let voteText = HomeDetailRating.fallbackVote(item.voteText, ratings: item.ratings) else {
            return nil
        }
        let label = HomeRatingLogo.displayName(for: source)
        return HomeDetailRatingBadge(
            source: source,
            label: label,
            title: "\(label) \(voteText)",
            displayText: voteText,
            logoAssetName: HomeRatingLogo.assetName(for: source),
            url: nil
        )
    }
}

enum HomeDetailRating {
    static func fallbackVote(_ vote: String?, ratings: [HomeMediaRating]) -> String? {
        guard let vote = vote?.trimmingCharacters(in: .whitespacesAndNewlines),
              !vote.isEmpty, vote.wholeMatch(of: /0(?:\.0+)?%?/) == nil else { return nil }
        // Some feeds also copy a rating into the unlabelled legacy vote field.
        let hidden = ratings.contains {
            $0.visibleSource == nil && $0.displayText.trimmingCharacters(in: .whitespacesAndNewlines) == vote
        }
        return hidden ? nil : vote
    }

    static func badges(for item: HomePosterItem, limit: Int? = nil) -> [HomeDetailRatingBadge] {
        badges(
            ratings: item.ratings,
            voteText: item.voteText,
            limit: limit,
            fallbackURL: { rating in
                fallbackURL(for: rating, item: item)
            }
        )
    }

    static func badges(for item: MediaDetailItem, limit: Int? = nil) -> [HomeDetailRatingBadge] {
        badges(
            ratings: item.ratings,
            voteText: item.voteText,
            limit: limit,
            fallbackURL: { rating in
                fallbackURL(for: rating, item: item)
            }
        )
    }

    private static func badges(
        ratings: [HomeMediaRating],
        voteText: String?,
        limit: Int?,
        fallbackURL: (HomeMediaRating) -> URL?
    ) -> [HomeDetailRatingBadge] {
        var seen = Set<String>()
        let explicitBadges = ratings.compactMap { rating -> HomeDetailRatingBadge? in
            let displayText = rating.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = rating.visibleSource,
                !displayText.isEmpty, displayText.wholeMatch(of: /0(?:\.0+)?%?/) == nil,
                seen.insert(key).inserted else { return nil }
            let label = HomeRatingLogo.displayName(for: key, label: rating.label)
            let title = label.isEmpty ? displayText : "\(label) \(displayText)"
            return HomeDetailRatingBadge(
                source: rating.source,
                label: label,
                title: title,
                displayText: displayText,
                logoAssetName: HomeRatingLogo.assetName(for: key),
                url: rating.url ?? fallbackURL(rating)
            )
        }
        if !explicitBadges.isEmpty {
            if let limit {
                return Array(explicitBadges.prefix(max(0, limit)))
            }
            return explicitBadges
        }

        guard let voteText = fallbackVote(voteText, ratings: ratings) else {
            return []
        }
        return [
            HomeDetailRatingBadge(
                source: "vote",
                label: HomeRatingLogo.displayName(for: "vote"),
                title: voteText,
                displayText: voteText,
                logoAssetName: HomeRatingLogo.assetName(for: "vote"),
                url: nil
            )
        ]
    }

    private static func fallbackURL(for rating: HomeMediaRating, item: MediaDetailItem) -> URL? {
        switch HomeRatingLogo.normalizedSource(for: rating.source.nilIfEmpty ?? rating.label) {
        case "douban":
            guard item.tmdbID.wholeMatch(of: /DB:[1-9][0-9]{0,15}/) != nil else { return nil }
            return URL(string: "https://movie.douban.com/subject/\(item.tmdbID.dropFirst(3))/")
        case "tmdb":
            guard !item.tmdbID.hasPrefix("DB:") else { return nil }
            let mediaPath = item.mediaType == "TV" ? "tv" : "movie"
            return URL(string: "https://www.themoviedb.org/\(mediaPath)/\(item.tmdbID)")
        case "trakt":
            let idType = item.mediaType == "TV" ? "show" : "movie"
            return URL(string: "https://trakt.tv/search/tmdb/\(item.tmdbID)?id_type=\(idType)")
        default:
            return nil
        }
    }

    private static func fallbackURL(for rating: HomeMediaRating, item: HomePosterItem) -> URL? {
        switch HomeRatingLogo.normalizedSource(for: rating.source) {
        case "tmdb":
            let mediaPath = item.type == "TV" ? "tv" : "movie"
            return URL(string: "https://www.themoviedb.org/\(mediaPath)/\(item.tmdbID)")
        case "trakt":
            let idType = item.type == "TV" ? "show" : "movie"
            return URL(string: "https://trakt.tv/search/tmdb/\(item.tmdbID)?id_type=\(idType)")
        default:
            return nil
        }
    }
}

struct ExploreTitle: View {
    let item: HomePosterItem

    var body: some View {
        HStack(spacing: 5) {
            Text(item.title).lineLimit(2).multilineTextAlignment(.leading)
            if item.rssID?.nilIfEmpty != nil {
                Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(Cinema.accent)
                    .accessibilityLabel("已订阅")
            } else if item.isFavorite {
                Image(systemName: "checkmark.circle").font(.caption).foregroundStyle(Cinema.quiet)
                    .accessibilityLabel("已入库")
            }
        }
    }
}

struct ExploreYear: View {
    let item: HomePosterItem

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: item.type == "TV" ? "tv" : "movieclapper")
                .accessibilityLabel(item.type == "TV" ? "剧集" : "电影")
            if let year = item.year?.nilIfEmpty { Text(year) }
        }
    }
}

struct ExploreScore: View {
    let item: HomePosterItem
    let source: String

    var body: some View {
        if let badge = HomePosterRating.badge(for: item, source: source) {
            HStack(spacing: 4) {
                HomeRatingMark(badge: badge, size: 14)
                Text(badge.displayText).monospacedDigit().fontWeight(.medium)
            }.fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(badge.title)
        }
    }
}

private struct HomeDetailRatingBadgeView: View {
    let badge: HomeDetailRatingBadge

    var body: some View {
        if let url = badge.url {
            Link(destination: url) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }

    private var content: some View {
        HStack(spacing: 6) {
            HomeRatingMark(badge: badge, size: 17)
            Text(badge.logoAssetName == nil ? badge.title : badge.displayText)
                .font(.caption.weight(.bold))
        }
        .foregroundStyle(.white)
        .frame(minHeight: 36)
        .contentShape(Rectangle())
        .accessibilityLabel(badge.title)
    }
}

enum HomeDetailActionLayout: Equatable {
    case horizontal
    case vertical

    static func preferred(for horizontalSizeClass: UserInterfaceSizeClass?) -> HomeDetailActionLayout {
        horizontalSizeClass == .regular ? .horizontal : .vertical
    }
}

struct HomeRegionSelectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    let selection: HomeRegionSelection
    let effectiveRegion: String?
    let onSelect: (HomeRegionSelection) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onSelect(.automatic)
                        dismiss()
                    } label: {
                        HomeRegionRow(
                            title: "自动",
                            subtitle: effectiveRegion.map { "跟随系统 · \($0)" },
                            isSelected: selection == .automatic
                        )
                    }
                    .buttonStyle(.plain)
                }

                Section("地区") {
                    ForEach(filteredRegions) { region in
                        Button {
                            onSelect(.region(region.code))
                            dismiss()
                        } label: {
                            HomeRegionRow(
                                title: region.name,
                                subtitle: region.code,
                                isSelected: selection.storedRegionCode == region.code
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索地区")
            .navigationTitle("地区")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var filteredRegions: [HomeRegionOption] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return HomeRegionOption.all
        }

        return HomeRegionOption.all.filter { region in
            region.code.localizedCaseInsensitiveContains(trimmedQuery)
                || region.name.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }
}

private struct HomeRegionRow: View {
    let title: String
    let subtitle: String?
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.headline)
                    .foregroundStyle(.tint)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct HomeEmptyState: View {
    let isLoading: Bool

    var body: some View {
        if isLoading {
            CinemaLoading("正在加载影片")
        } else {
            ContentUnavailableView("暂无影片", systemImage: "film.stack")
        }
    }
}

enum HomeImageURLResolver {
    static func resolvedURL(path: String?, baseURL: URL?) -> URL? {
        guard let path, !path.isEmpty else {
            return nil
        }
        if let absoluteURL = URL(string: path), absoluteURL.scheme != nil {
            if let proxiedURL = posterProxyURL(for: absoluteURL, baseURL: baseURL) {
                return proxiedURL
            }
            return absoluteURL
        }
        guard let baseURL else {
            return nil
        }
        if path.hasPrefix("/") {
            guard var components = URLComponents(
                url: baseURL,
                resolvingAgainstBaseURL: false
            ), let relativeComponents = URLComponents(string: path) else {
                return nil
            }
            components.percentEncodedPath = relativeComponents.percentEncodedPath
            components.percentEncodedQuery = relativeComponents.percentEncodedQuery
            return components.url
        }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL
    }

    private static func posterProxyURL(for url: URL, baseURL: URL?) -> URL? {
        guard let baseURL, let host = url.host, ["https", "http"].contains(url.scheme),
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        if ["image.tmdb.org", "media.themoviedb.org"].contains(host), url.path.hasPrefix("/t/p/") {
            components.path = "/tmdb/image"
        } else if host.hasSuffix(".doubanio.com"), url.path.hasPrefix("/view/photo/") {
            components.path = "/douban/image"
        } else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return components.url
    }
}

enum HomeRemoteImageContentMode: Equatable {
    case fill
    case fit
}

struct HomeRemoteImage: View {
    let path: String?
    let baseURL: URL?
    let contentMode: HomeRemoteImageContentMode

    init(
        path: String?,
        baseURL: URL?,
        contentMode: HomeRemoteImageContentMode = .fill
    ) {
        self.path = path
        self.baseURL = baseURL
        self.contentMode = contentMode
    }

    var body: some View {
        Group {
            if let url = resolvedURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        renderedImage(image)
                    case .failure:
                        placeholder
                    case .empty:
                        CinemaIndicator()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.secondary.opacity(0.14))
    }

    @ViewBuilder
    private func renderedImage(_ image: Image) -> some View {
        switch contentMode {
        case .fill:
            image
                .resizable()
                .scaledToFill()
        case .fit:
            image
                .resizable()
                .scaledToFit()
        }
    }

    private var placeholder: some View {
        Image(systemName: "film")
            .font(.largeTitle)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resolvedURL: URL? {
        HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL)
    }
}

struct MediaServerBrandLabel: View {
    let mediaServer: String?
    var title: String? = nil
    var iconSize: CGFloat = 17

    private var brand: (name: String, logo: String)? {
        switch mediaServer {
        case "emby": return ("Emby", "mark-emby")
        case "jellyfin": return ("Jellyfin", "jellyfin-logo")
        default: return nil
        }
    }

    var body: some View {
        Label {
            Text(title ?? brand?.name ?? "Open")
        } icon: {
            if let brand {
                Image(brand.logo)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
            } else {
                Image(systemName: "play.tv")
            }
        }
    }
}

struct HomeAuthenticatedRemoteImage: View {
    let path: String?
    let baseURL: URL?
    let api: any AuthenticatedImageAPI
    var fallbackPath: String? = nil
    var onPrimaryFailure: (() -> Void)? = nil
    var framing: StillMode? = nil

    @State private var region: CGRect?
    @State private var image: UIImage?
    @State private var isLoading = false
    @State private var didFail = false

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let image {
                    if let framing, framing == .portrait || image.size.width > image.size.height {
                        FramedStill(image: Image(uiImage: image), ratio: image.size.width / image.size.height,
                                    region: region, mode: framing)
                    } else {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                } else if isLoading {
                    CinemaIndicator(tint: .white)
                } else {
                    Image(
                        systemName:
                            didFail
                                ? "photo.badge.exclamationmark"
                                : "film"
                    )
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.54))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .background(Color.black)
        .clipped()
        .task(id: resolvedURL) {
            image = nil
            didFail = false
            guard let resolvedURL else {
                if framing == .portrait { onPrimaryFailure?() }
                return
            }
            isLoading = true
            defer {
                isLoading = false
            }
            let fallback = HomeImageURLResolver.resolvedURL(path: fallbackPath, baseURL: baseURL)
            for url in [resolvedURL, fallback == resolvedURL ? nil : fallback].compactMap({ $0 }) {
                if Task.isCancelled { return }
                let response: StillResponse?
                if let framing, url == resolvedURL {
                    response = try? await api.fetchFramedImage(from: url, portrait: framing == .portrait)
                } else {
                    response = try? await StillResponse(api.fetchAuthenticatedImage(from: url))
                }
                guard let response, let loaded = UIImage(data: response.data) else {
                    if !Task.isCancelled, url == resolvedURL { onPrimaryFailure?() }
                    continue
                }
                guard !Task.isCancelled else { return }
                region = response.region
                image = loaded
                return
            }
            if !Task.isCancelled { didFail = true }
        }
    }

    private var resolvedURL: URL? {
        HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL)
    }
}

private struct HomeRegionOption: Identifiable, Hashable {
    let code: String
    let name: String

    var id: String { code }

    static let all: [HomeRegionOption] = Locale.Region.isoRegions
        .map(\.identifier)
        .filter { code in
            code.count == 2 && code.allSatisfy(\.isLetter)
        }
        .map { code in
            HomeRegionOption(
                code: code,
                name: Locale.autoupdatingCurrent.localizedString(forRegionCode: code) ?? code
            )
        }
        .sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
}
