import SwiftUI
import UIKit

typealias HomeViewAPI = HomeAPI & HomeFeaturedAPI & HomeDetailAPI
    & ForYouAPI & AuthenticatedImageAPI

#if os(iOS)
private enum HomeDestination: Hashable {
    case lineup(start: String)
    case continueWatching
    case festival(start: String)
    case explore
    case saved
}

struct HomeSectionTitle: View {
    let title: String

    var body: some View {
        Text(title).font(Cinema.heading(23))
    }
}

struct HomeSectionButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                HomeSectionTitle(title: title)
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .accessibilityHidden(true)
            }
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
    @State private var pullingToRefresh = false
    @State private var selectedItem: MediaDetailItem?
    @State private var destination: HomeDestination?
    @State private var customizing = false
    @AppStorage("discovery.home.posters") private var legacyPosters = true
    @AppStorage("discovery.home.density") private var density = HomeDensity.standard
    private var posters: HomeShelfViews { companion?.homeLayout.posters ?? HomeShelfViews(all: legacyPosters) }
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
           forYouStore.festival == nil, featuredStore.movie == nil {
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
                                 posterDensity: posters.picks ? density : nil, show: openFilm)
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
                HomeCustomization(store: companion.homeLayout, sync: companion.canSyncHome,
                                  picksTitle: forYouStore.lineup.isEmpty ? "片库精选" : forYouStore.lineupTitle,
                                  exploreTitle: companion.charts.isEmpty && !usesLegacyExplore ? nil : sectionTitle(.explore),
                                  density: $density)
            }
        }
        .onChange(of: companion?.tmdbPreferences?.effectiveLanguage) { previous, current in
            guard previous != nil, current != nil else { return }
            let selection = charts.selection
            charts = DiscoveryChartStore()
            charts.selection = selection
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
            if let companion, companion.canViewPlayback { await companion.playback.load() }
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
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(companion.permissions == nil && !companion.legacy)
                .accessibilityIdentifier("home.customize")
            }
            if posters.uniform {
                Button {
                    if let companion { companion.homeLayout.setPosters(HomeShelfViews(all: !posters.picks)) }
                    else { legacyPosters.toggle() }
                } label: {
                    Image(systemName: posters.picks ? "list.bullet" : "square.grid.2x2")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(posters.picks ? "首页切换到列表" : "首页切换到海报墙")
                .accessibilityIdentifier("home.layout")
            }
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
        let posterDensity = posters[shelf] ? density : nil
        switch shelf {
        case .resume:
            let items = forYouStore.inProgress
            if !items.isEmpty {
                if let posterDensity {
                    ContinueRail(items: items, density: posterDensity, api: authenticatedImageAPI, baseURL: imageBaseURL,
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
                if posterDensity != nil {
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
                HomeFavoritesShelf(session: companion, density: posterDensity, artwork: lineupArtwork) { destination = .saved }
            }
        case .recent, .trending, .similar, .rated:
            HomeRecommendationShelf(shelf: shelf, store: forYouStore, api: authenticatedImageAPI,
                                    baseURL: imageBaseURL, density: posterDensity, artwork: lineupArtwork, show: showDetail)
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
        case .saved: HomeShelf.saved.title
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
        await charts.load(selection.query(region: companion.tmdbPreferences?.region), .refresh, fetch: companion.api.discoveryChart)
    }

    @ViewBuilder private func exploreSection(openAll: (() -> Void)?) -> some View {
        if let companion, let selection = charts.current(in: companion.charts) {
            DiscoveryCharts(session: companion, store: charts, selection: selection,
                            artwork: lineupArtwork, openAll: openAll, homeDensity: posters.explore ? density : nil)
                .id(ObjectIdentifier(charts))
        } else if usesLegacyExplore {
            legacyExplore(openAll: openAll).task(id: companion?.tmdbRegion) {
                store.region = companion?.tmdbRegion ?? "US"
                await store.loadIfNeeded()
            }
        }
    }

    private func legacyExplore(openAll: (() -> Void)?) -> some View {
        let flushList = !store.items.isEmpty && store.errorMessage == nil
        return VStack(alignment: .leading, spacing: flushList ? 0 : 16) {
            HomeHeader(store: store, openAll: openAll, select: selectFeed)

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
                    posterDensity: openAll != nil && posters.explore ? density : nil,
                    onSelect: { showDetail($0.mediaDetailItem) },
                    onLastItemAppear: {
                        Task {
                            await store.loadMore()
                        }
                    }, homePreview: openAll != nil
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
                api: imageAPI,
                fallbackPath: movie.posterPath, isBackdrop: movie.backdropPath != nil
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
    let openAll: (() -> Void)?
    let select: (HomeFeedFilter) -> Void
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
    }

    private var compact: some View {
        VStack(spacing: 0) {
            if openAll != nil {
                HStack {
                    title
                    Spacer()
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
    var homePreview = false

    @State private var expanded: String?
    @State private var visible = Set<Int>()
    @Environment(\.displayScale) private var scale
    private var metrics = HomePosterMetrics()

    var body: some View {
        Group {
            if let posterDensity {
                let width = metrics.width(posterDensity.width)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 12, alignment: .top)],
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
        let current = homePreview && !items.contains(where: { $0.exploreKey == expanded })
            ? items.first?.exploreKey : expanded
        return LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.exploreKey) { index, item in
                LineupPreviewRow(item: .explore(item, source: ratingSource), number: ranked ? index + 1 : nil,
                                 active: current == item.exploreKey,
                                 followsActive: index > 0 && current == items[index - 1].exploreKey,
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
    var traktID: String?

    var id: String { "\(source)-\(title)" }
}
#endif

struct HomeRatingMark: View {
    let asset: String?
    let size: CGFloat

    var body: some View {
        if let asset {
            // Only the central lettering is visible in the square IMDb artwork.
            let wordmark = asset == "rating-imdb"
            let side = wordmark ? size * 2.3 : size
            Image(asset)
                .renderingMode(.template)
                .resizable().scaledToFit()
                .frame(width: side, height: side)
                .frame(width: wordmark ? size * 1.9 : size, height: size)
                .clipped()
                .accessibilityHidden(true)
        }
    }
}

/// Keep the visible ink height consistent despite the different SVG canvases.
struct DetailRatingFace: View {
    let value: String
    let label: String
    let asset: String?

    #if os(tvOS)
    private let scale: CGFloat = 1.8
    private let number = Font.system(size: 40, weight: .semibold, design: .serif)
    private let caption = Font.system(size: 23, weight: .medium)
    #else
    private let scale: CGFloat = 1
    private let number = Font.system(.title2, design: .serif, weight: .semibold)
    private let caption = Font.caption2.weight(.medium)
    #endif

    private var markSize: CGFloat {
        switch asset {
        case "rating-douban": 17
        case "rating-tmdb": 24
        case "rating-rotten_popcorn": 21
        case "rating-letterboxd", "rating-myanimelist": 28
        case "rating-imdb": 16
        default: 18
        }
    }

    var body: some View {
        VStack(spacing: 4 * scale) {
            Text(value).font(number).monospacedDigit().lineLimit(1).minimumScaleFactor(0.76)
                .foregroundStyle(Cinema.ink)
            if let asset {
                HomeRatingMark(asset: asset, size: markSize * scale)
                    .frame(height: 18 * scale)
                    .foregroundStyle(Cinema.mark)
            } else {
                Text(label).font(caption).lineLimit(2)
                    .minimumScaleFactor(0.84).multilineTextAlignment(.center)
                    .foregroundStyle(Cinema.quiet)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 50 * scale)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value)")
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

#if os(iOS)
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
    static func linkedBadges(_ ratings: [HomeMediaRating]) -> [HomeDetailRatingBadge] {
        badges(ratings: ratings, voteText: nil, limit: nil, fallbackURL: { _ in nil })
            .filter { $0.url?.scheme == "https" }
    }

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
                url: rating.url ?? fallbackURL(rating),
                traktID: rating.url == nil ? rating.traktID : nil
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
                HomeRatingMark(asset: badge.logoAssetName, size: 14)
                Text(badge.displayText).monospacedDigit().fontWeight(.medium)
            }.fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(badge.title)
        }
    }
}

private struct HomeDetailRatingBadgeView: View {
    let badge: HomeDetailRatingBadge

    var body: some View {
        RatingLink(badge: badge) { content }.buttonStyle(.plain)
    }

    private var content: some View {
        HStack(spacing: 6) {
            HomeRatingMark(asset: badge.logoAssetName, size: 17)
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
#endif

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

#if os(iOS)
enum HomeRemoteImageContentMode: Equatable {
    case fill
    case fit
}

struct HomeRemoteImage: View {
    let path: String?
    let baseURL: URL?
    let contentMode: HomeRemoteImageContentMode
    let isBackdrop: Bool
    @Environment(\.displayScale) private var scale

    init(
        path: String?,
        baseURL: URL?,
        contentMode: HomeRemoteImageContentMode = .fill,
        isBackdrop: Bool = false
    ) {
        self.path = path
        self.baseURL = baseURL
        self.contentMode = contentMode
        self.isBackdrop = isBackdrop
    }

    var body: some View {
        Group {
            if let url = resolvedURL, isBackdrop {
                GeometryReader { box in
                    let pixels = BackdropSize.pixels(box.size, scale: scale)
                    let sources = BackdropSize.sources(url, pixels: pixels)
                    if pixels > 0, let preferred = sources.first, preferred != url {
                        AsyncImage(url: preferred) { phase in
                            if case .failure = phase { original(url) }
                            else { render(phase) }
                        }
                    } else if pixels > 0 {
                        original(url)
                    }
                }
            } else if let url = resolvedURL {
                original(url)
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.secondary.opacity(0.14))
    }

    private func original(_ url: URL) -> some View {
        AsyncImage(url: url) { phase in render(phase) }
    }

    @ViewBuilder private func render(_ phase: AsyncImagePhase) -> some View {
        switch phase {
        case .success(let image): renderedImage(image)
        case .empty: CinemaIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
        default: placeholder
        }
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
    var isBackdrop = false

    @Environment(\.displayScale) private var scale
    @State private var displayed: StillRequest?
    @State private var region: CGRect?
    @State private var faces: CGRect?
    @State private var image: UIImage?
    @State private var isLoading = false
    @State private var didFail = false

    var body: some View {
        GeometryReader { proxy in
            let wide = isBackdrop || (framing != nil && framing != .portrait)
            let pixels = wide ? BackdropSize.pixels(proxy.size, scale: scale, mode: framing ?? .cover) : 0
            let request = StillRequest(source: resolvedURL, pixels: pixels)
            Group {
                if displayed?.source == request.source, let image {
                    if let framing, framing == .portrait || image.size.width > image.size.height {
                        let ratio = image.size.width / image.size.height
                        FramedStill(image: Image(uiImage: image), ratio: ratio, region: region, mode: framing)
                            .preference(key: DetailShadeKey.self, value: framing == .detail
                                ? DetailShade(size: proxy.size, ratio: ratio, faces: faces) : nil)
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
            .task(id: request) {
                if !wide || pixels > 0 { await load(request) }
            }
        }
        .background(Color.black)
        .clipped()
    }

    private func load(_ request: StillRequest) async {
        if displayed?.source != request.source {
            image = nil
            displayed = nil
        } else if let displayed, displayed.pixels >= request.pixels { return }
        didFail = false
        guard let primary = request.source else {
            isLoading = false
            if framing == .portrait { onPrimaryFailure?() }
            return
        }
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        for (index, url) in BackdropSize.sources(primary, pixels: request.pixels).enumerated() {
            // Don't replace an already decoded still with the small fallback on resize.
            guard !Task.isCancelled, index == 0 || image == nil else { return }
            let response: StillResponse?
            if let framing {
                response = try? await api.fetchFramedImage(from: url, portrait: framing == .portrait)
            } else {
                response = try? await StillResponse(api.fetchAuthenticatedImage(from: url))
            }
            guard let response, !Task.isCancelled else { continue }
            let loaded: UIImage?
            if request.pixels > 0 {
                loaded = await StillImage.decode(response.data, maxPixels: request.pixels).map { UIImage(cgImage: $0) }
            } else {
                loaded = UIImage(data: response.data)
            }
            if let loaded {
                guard !Task.isCancelled else { return }
                region = response.region
                faces = response.faces
                image = loaded
                displayed = request
                return
            }
        }
        guard !Task.isCancelled, image == nil else { return }
        onPrimaryFailure?()
        if let fallback = HomeImageURLResolver.resolvedURL(path: fallbackPath, baseURL: baseURL),
           fallback != primary, let data = try? await api.fetchAuthenticatedImage(from: fallback),
           let poster = UIImage(data: data), !Task.isCancelled {
            region = nil
            faces = nil
            image = poster
            displayed = request
        } else if !Task.isCancelled { didFail = true }
    }

    private var resolvedURL: URL? {
        HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL)
    }
}
#endif
