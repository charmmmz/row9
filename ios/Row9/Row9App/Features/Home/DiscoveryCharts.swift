import SwiftUI

struct DiscoveryChart: Decodable, Hashable, Identifiable {
    let id, provider, title: String
    let kinds: [String]
    let regional, interleave: Bool

    static func available(_ options: [Self]) -> [Self] {
        var seen = Set<String>()
        return options.filter {
            !$0.id.isEmpty && !$0.provider.isEmpty && !$0.title.isEmpty && !$0.kinds.isEmpty
            && $0.kinds.allSatisfy(["all", "MOV", "TV"].contains) && seen.insert($0.id).inserted
        }
    }

    func label(for kind: String) -> String {
        switch kind {
        case "MOV": "电影"
        case "TV": "剧集"
        default: interleave ? "混排" : "全部"
        }
    }
}

struct ChartSelection: Hashable {
    let chart: DiscoveryChart
    var kind: String
    var weekday = 0

    init(_ chart: DiscoveryChart, previous: ChartSelection? = nil) {
        self.chart = chart
        // Only an explicit film/series filter carries over within a provider.
        if let previous, previous.chart.provider == chart.provider, previous.chart.kinds.count > 1,
           previous.kind != "all", chart.kinds.contains(previous.kind) {
            kind = previous.kind
        } else {
            kind = chart.kinds.first ?? "MOV"
        }
    }

    var ranked: Bool { chart.id != "bangumi" && !(chart.interleave && kind == "all") }

    func query(region: String?) -> [String: String] {
        var params = ["source": chart.id, "kind": kind]
        if chart.id == "bangumi" { params["weekday"] = String(weekday) }
        if chart.regional { params["region"] = region ?? "US" }
        return params
    }
}

extension CompanionFilm {
    var bangumiURL: URL? {
        guard key.wholeMatch(of: /TV:BG:[1-9][0-9]{0,15}/) != nil else { return nil }
        return URL(string: "https://bgm.tv/subject/" + key.dropFirst(6))
    }

    var chartPoster: HomePosterItem {
        HomePosterItem(id: key, tmdbID: catalogID ?? "", title: title, type: type,
                       year: weekday?.filmText ?? released, voteText: rating?.displayText,
                       posterPath: image, backdropPath: backdrop, isFavorite: local == true)
    }
}

@MainActor @Observable
final class DiscoveryChartStore {
    typealias Query = [String: String]
    typealias Fetch = @MainActor (Query) async throws -> CompanionPage
    enum Operation { case initial, refresh, next }

    var selection: ChartSelection?
    private(set) var query: Query?
    private(set) var films: [CompanionFilm] = []
    private(set) var page = 0
    private(set) var more = false
    private(set) var loading: Operation?
    private(set) var failure: String?
    private(set) var failedPage = 1
    private var generation = 0

    func current(in options: [DiscoveryChart]) -> ChartSelection? {
        if let selection, options.contains(selection.chart) { return selection }
        return options.first.map { ChartSelection($0) }
    }

    func load(_ request: Query, _ operation: Operation = .initial, fetch: Fetch) async {
        guard !Task.isCancelled else { return }
        if operation == .next {
            guard query == request, more, loading == nil else { return }
        } else if query != request {
            query = request
            films = []
            page = 0
            more = false
        } else if operation == .initial && (page > 0 || failure != nil) {
            return
        }
        generation += 1
        let ticket = generation
        let target = operation == .next ? page + 1 : 1
        loading = operation
        failure = nil
        defer { if ticket == generation { loading = nil } }
        do {
            var params = request
            params["page"] = String(target)
            let result = try await fetch(params)
            guard ticket == generation, !Task.isCancelled else { return }
            var seen = target == 1 ? Set<String>() : Set(films.map(\.key))
            let new = result.items.filter { seen.insert($0.key).inserted }
            if target == 1 { films = new } else { films.append(contentsOf: new) }
            more = result.more == true
            page = target
        } catch {
            guard ticket == generation, !Task.isCancelled, !error.isRequestCancellation else { return }
            failedPage = target
            failure = error.displayMessage
        }
    }
}

struct DiscoveryChartControls: View {
    let options: [DiscoveryChart]
    @Binding var selection: ChartSelection
    @Binding var posters: Bool
    let region: String
    let chooseRegion: () -> Void
    let openAll: (() -> Void)?
    private var chart: DiscoveryChart { selection.chart }
    private var charts: [DiscoveryChart] { options.filter { $0.provider == chart.provider } }
    private var providers: [String] {
        var seen = Set<String>()
        return options.map(\.provider).filter { seen.insert($0).inserted }
    }
    private let weekdays = ["全部放送日", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                title.fixedSize()
                sources.fixedSize()
                Spacer(minLength: 0)
                chartMenu.fixedSize()
                filters.fixedSize()
                layoutButton
            }
            compact
        }
        .padding(.horizontal, 18)
        .padding(.top, openAll == nil ? 0 : 10)
    }

    private var compact: some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    title.fixedSize()
                    sources.fixedSize()
                    Spacer(minLength: 0)
                    layoutButton
                }
                VStack(alignment: .leading, spacing: 0) {
                    if openAll != nil {
                        HStack { title; Spacer(); layoutButton }
                    }
                    HStack {
                        ViewThatFits(in: .horizontal) {
                            sources.fixedSize()
                            Menu {
                                Picker("来源", selection: Binding(get: { chart.provider }, set: selectProvider)) {
                                    ForEach(providers, id: \.self) { name in Text(name).tag(name) }
                                }
                            } label: {
                                HStack {
                                    Text(chart.provider).font(.subheadline.bold())
                                    Image(systemName: "chevron.down").font(.caption)
                                }.frame(minHeight: 44)
                            }.tint(Cinema.accent)
                        }
                        Spacer(minLength: 0)
                        if openAll == nil { layoutButton }
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    chartMenu.fixedSize()
                    Spacer(minLength: 0)
                    filters.fixedSize()
                }
                VStack(alignment: .leading, spacing: 0) {
                    chartMenu
                    ViewThatFits(in: .horizontal) {
                        filters.fixedSize()
                        ScrollView(.horizontal) { filters }.scrollIndicators(.hidden)
                    }
                }
            }
        }
    }

    @ViewBuilder private var title: some View {
        if let openAll {
            HomeSectionButton(title: "榜单", action: openAll).accessibilityIdentifier("charts.all")
        }
    }

    private func selectProvider(_ name: String) {
        if chart.provider != name, let first = options.first(where: { $0.provider == name }) {
            selection = ChartSelection(first)
        }
    }

    private var sources: some View {
        HStack(spacing: 16) {
            ForEach(providers, id: \.self) { name in
                let active = name == chart.provider
                Button {
                    selectProvider(name)
                } label: {
                    Text(name).font(.subheadline.weight(active ? .bold : .medium))
                        .foregroundStyle(active ? Cinema.ink : Cinema.quiet)
                        .fixedSize().frame(minWidth: 44, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if active { Capsule().fill(Cinema.accent).frame(height: 2) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("charts.provider.\(name)")
            }
        }
    }

    private var layoutButton: some View {
        Button {
            posters.toggle()
        } label: {
            Image(systemName: posters ? "list.bullet" : "square.grid.2x2")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(posters ? "切换到列表" : "切换到海报墙")
    }

    @ViewBuilder private var chartMenu: some View {
        if charts.count > 1 {
            Menu {
                Picker("榜单", selection: Binding(get: { chart }, set: { next in
                    if next != chart { selection = ChartSelection(next, previous: selection) }
                })) {
                    ForEach(charts) { option in Text(option.title).tag(option) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(chart.title).font(.headline)
                    Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Cinema.accent)
                }.frame(minHeight: 44)
            }.tint(Cinema.ink).accessibilityIdentifier("charts.title")
        } else {
            Text(chart.title).font(.headline).frame(minHeight: 44)
        }
    }

    private var filters: some View {
        HStack(spacing: 12) {
            if chart.kinds.count > 1 {
                Menu {
                    Picker("影视类型", selection: $selection.kind) {
                        ForEach(chart.kinds, id: \.self) { kind in Text(chart.label(for: kind)).tag(kind) }
                    }
                } label: {
                    Label(chart.label(for: selection.kind), systemImage: "line.3.horizontal.decrease")
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("charts.kind")
            }
            if chart.regional {
                Button(action: chooseRegion) {
                    Label(region, systemImage: "globe").frame(minHeight: 44)
                }.accessibilityLabel("地区，\(region)").accessibilityIdentifier("charts.region")
            }
            if chart.id == "bangumi" {
                Menu {
                    Picker("放送日", selection: $selection.weekday) {
                        ForEach(weekdays.indices, id: \.self) { day in Text(weekdays[day]).tag(day) }
                    }
                } label: {
                    Label(weekdays[selection.weekday], systemImage: "calendar").frame(minHeight: 44)
                }.accessibilityIdentifier("charts.weekday")
            }
        }.font(.subheadline).tint(Cinema.quiet)
    }
}

extension NastoolAPIClient {
    func discoveryChart(_ params: [String: String]) async throws -> CompanionPage {
        try await companion("discover/browse", query: params)
    }
}

struct DiscoveryCharts: View {
    let session: CompanionSession
    let store: DiscoveryChartStore
    let selection: ChartSelection
    let home: HomeStore
    let artwork: LineupArtwork
    let openAll: (() -> Void)?

    @AppStorage("discovery.chart.posters") private var posters = false
    @State private var showRegion = false
    @State private var selected: CompanionFilm?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var posterWidth: CGFloat = 108

    private var query: DiscoveryChartStore.Query { selection.query(region: home.effectiveRegion) }
    private var region: String {
        let code = home.effectiveRegion ?? "US"
        return Locale(identifier: "zh-Hans").localizedString(forRegionCode: code) ?? code
    }

    var body: some View {
        let request = query
        VStack(alignment: .leading, spacing: 0) {
            DiscoveryChartControls(options: session.charts,
                                   selection: Binding(get: { selection }, set: { store.selection = $0 }),
                                   posters: $posters, region: region,
                                   chooseRegion: { showRegion = true }, openAll: openAll)
            if session.canFavorite, let error = session.favorites.error {
                ServerNotice(message: error) { await session.favorites.reload(session.api) }.padding()
            }
            if request != store.query || (store.page == 0 && store.failure == nil) {
                CinemaLoading("正在获取片单").frame(maxWidth: .infinity).padding(.vertical, 40)
            } else {
                results(store.films, request: request).id(request)
            }
        }
        .task(id: request) { await store.load(request, fetch: session.api.discoveryChart) }
        .task(id: phase == .active && session.canFavorite) {
            if phase == .active && session.canFavorite { await session.favorites.reload(session.api) }
        }
        .sheet(isPresented: $showRegion) {
            HomeRegionSelectionSheet(selection: home.regionSelection, effectiveRegion: home.effectiveRegion) {
                home.regionSelection = $0
            }
        }
        .sheet(item: $selected) { film in MovieSheet(session: session, film: film, size: .medium) }
    }

    @ViewBuilder private func results(_ films: [CompanionFilm], request: DiscoveryChartStore.Query) -> some View {
        if !films.isEmpty {
            if posters || typeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(posters ? .adaptive(minimum: posterWidth) : .flexible(),
                                           spacing: 12, alignment: .top)],
                          spacing: 18) {
                    ForEach(Array(films.enumerated()), id: \.element.key) { index, film in
                        let caption = filmLine(film.weekday, film.released, film.kind, film.rating?.displayText,
                                               film.local == true ? "已入库" : nil)
                        HStack {
                            FilmPosterButton(title: film.title, year: caption, image: film.image,
                                             api: session.api, baseURL: session.api.baseURL, list: !posters) { open(film) }
                            if !posters { favorite(film) }
                        }
                            .overlay(alignment: .topLeading) {
                                if selection.ranked {
                                    Text(String(format: "%02d", index + 1))
                                        .font(.caption.bold()).monospacedDigit().foregroundStyle(.white)
                                        .padding(6).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                                        .accessibilityLabel("第 \(index + 1) 名")
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if posters {
                                    favorite(film).background(Cinema.paper.opacity(0.86), in: Circle())
                                }
                            }
                            .onAppear { if index == films.count - 1 { next(request) } }
                    }
                }.padding(.horizontal, 18).padding(.top, 8)
            } else {
                HomeFilmList(items: films.map(\.chartPoster), ratingSource: selection.chart.provider,
                             isRefreshing: false, imageBaseURL: session.api.baseURL, api: session.api, artwork: artwork,
                             onSelect: { item in
                                 if let film = films.first(where: { $0.key == item.id }) { open(film) }
                             }, onLastItemAppear: { next(request) }, ranked: selection.ranked) { index in
                    favorite(films[index]).padding(.trailing, 12)
                }
            }
        }
        if let failure = store.failure {
            ServerNotice(message: failure) {
                await store.load(request, store.failedPage > 1 ? .next : .refresh, fetch: session.api.discoveryChart)
            }.padding()
        } else if store.loading == .next {
            CinemaLoading("正在加载更多").frame(maxWidth: .infinity).padding()
        } else if store.loading == nil && store.more {
            // A page can consist entirely of repeats, so the previous last row need not reappear.
            Button("加载更多") { next(request) }.frame(maxWidth: .infinity, minHeight: 44).tint(Cinema.quiet)
        } else if films.isEmpty && store.loading == nil {
            Text(selection.chart.id == "trakt" ? "暂无推荐，请核对 Trakt 授权。" : "暂无内容")
                .foregroundStyle(Cinema.quiet).frame(maxWidth: .infinity).padding(.vertical, 40)
        }
    }

    @ViewBuilder private func favorite(_ film: CompanionFilm) -> some View {
        if session.canFavorite && film.favoriteKey != nil {
            FavoriteHeart(session: session, film: film, inChart: true)
        }
    }

    private func open(_ film: CompanionFilm) {
        if let url = film.bangumiURL { openURL(url) } else { selected = film }
    }

    private func next(_ request: DiscoveryChartStore.Query) {
        guard store.more, store.failure == nil, store.loading == nil else { return }
        Task { await store.load(request, .next, fetch: session.api.discoveryChart) }
    }
}
