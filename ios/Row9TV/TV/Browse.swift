import SwiftUI

// Recheck on a later visit, never poll shelves while somebody is browsing.
private struct TVVisit<Query: Equatable>: Equatable {
    let query: Query
    var revision = 0
}

private struct TVFreshness {
    var loaded: ContinuousClock.Instant?
    var revision = 0

    func isStale(_ current: Int = 0) -> Bool {
        guard let loaded else { return true }
        return revision != current || loaded.duration(to: .now) > .seconds(120)
    }
}

struct TVHome: View {
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var featureFocused: Bool
    @State private var returnToFeature: String?
    @State private var feed: ForYouStore
    @State private var trending: [CompanionFilm] = []
    @State private var issue: String?
    @State private var ready = false
    @Environment(\.scenePhase) private var phase
    @State private var freshness = TVFreshness()

    init(session: CompanionSession) {
        _feed = State(initialValue: ForYouStore(api: session.api))
    }

    private struct Shelf: Identifiable {
        let shelf: HomeShelf?
        let title: String
        let items: [TVListFilm]
        var id: String { shelf?.rawValue ?? "picks" }
    }

    private var personalShelves: [Shelf] {
        var sections: [Shelf] = []
        func add(_ shelf: HomeShelf?, _ title: String, _ rows: [TVListFilm]) {
            var seen = Set<String>()
            let films = rows.filter { seen.insert($0.id).inserted }
            guard !films.isEmpty else { return }
            sections.append(Shelf(shelf: shelf, title: title, items: films))
        }
        func rows(_ items: [ForYouItem], showsLibraryStatus: Bool = true) -> [TVListFilm] {
            items.map { item in
                var film = CompanionFilm(home: item.resumeDetailItem)
                film.rating = film.rating ?? item.visibleRating
                return TVListFilm(film: film, program: item, showsLibraryStatus: showsLibraryStatus)
            }
        }
        add(nil, feed.lineupTitle, rows(feed.lineup, showsLibraryStatus: false))
        for shelf in session.homeLayout.layout.visible {
            switch shelf {
            case .saved:
                if session.canFavorite {
                    add(shelf, shelf.title, session.favorites.items.prefix(10).map { TVListFilm(film: $0) })
                }
            case .festival: add(shelf, shelf.title, rows(feed.festival?.films ?? []))
            case .resume: add(shelf, shelf.title, rows(feed.inProgress))
            default: add(shelf, shelf.title, rows(feed.homeItems(shelf)))
            }
        }
        return sections
    }

    private var needsTrending: Bool {
        session.homeLayout.layout.visible.contains(.trending) && personalShelves.allSatisfy { $0.shelf == .saved }
    }

    private var shelves: [Shelf] {
        var sections = personalShelves
        let visible = session.homeLayout.layout.visible
        if needsTrending, !trending.isEmpty, let index = visible.firstIndex(of: .trending) {
            let position = visible.prefix(index).contains(.saved) ? sections.count : 0
            sections.insert(Shelf(shelf: .trending, title: HomeShelf.trending.title,
                                  items: trending.map { TVListFilm(film: $0) }), at: position)
        }
        return sections
    }

    var body: some View {
        let rows = shelves
        Group {
            if let first = rows.first, let lead = first.items.first {
                let featured = first.shelf != .resume && first.items.count > 1
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        Button {
                            returnToFeature = lead.id
                            nav.push(.detail(lead.film))
                        } label: {
                            TVFeature(title: first.title, item: lead, focused: featureFocused)
                                .frame(height: featured && first.items.count == 6 ? 202 : 247)
                        }
                        .buttonStyle(TVButton(tile: true, zoom: false))
                        .focused($featureFocused)
                        .onAppear {
                            if returnToFeature == lead.id { featureFocused = true }
                            returnToFeature = nil
                        }
                        .accessibilityIdentifier("home.featured")
                        .accessibilityLabel(filmLine(first.title, lead.accessibilityTitle))
                        .accessibilityHint("按确定查看作品详情")
                        ForEach(rows) { row in shelfView(row, featuringFirst: featured && first.id == row.id) }
                        if let issue { Text(issue).foregroundStyle(Cinema.accent) }
                        Button("刷新发现", systemImage: "arrow.clockwise") { Task { await load() } }
                            .buttonStyle(TVButton())
                    }.padding(.horizontal, 24).padding(.vertical, 13)
                }.accessibilityIdentifier("films.scroll")
            } else if !ready {
                CinemaLoading("正在读取推荐")
            } else {
                TVMessage(text: issue ?? "暂无推荐内容") { Task { await load() } }
            }
        }
        .task(id: nav.tab == .home && phase == .active && nav.path.isEmpty) {
            if nav.tab == .home, phase == .active, nav.path.isEmpty, freshness.isStale() { await load() }
        }
    }

    private func shelfView(_ row: Shelf, featuringFirst: Bool) -> some View {
        let store = session.homeLayout
        let posters = row.shelf.map { store.posters[$0] } ?? store.posters.picks
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 24) {
                Text(row.title).font(Cinema.heading(39)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Rectangle().fill(Cinema.line).frame(height: 1).accessibilityHidden(true)
                TVLayoutButton(list: !posters, name: row.title, identifier: "home." + row.id, alternative: "海报墙") {
                    var views = store.posters
                    if let shelf = row.shelf { views[shelf] = !posters }
                    else { views.picks = !posters }
                    store.setPosters(views)
                }
                .contextMenu {
                    Button("首页全部使用列表") { store.setPosters(HomeShelfViews(all: false)) }
                    Button("首页全部使用海报墙") { store.setPosters(HomeShelfViews()) }
                }
            }.focusSection()
            if posters {
                let items = featuringFirst ? Array(row.items.dropFirst()) : row.items
                TVFilmStrip(items: items, resume: row.shelf == .resume, identifier: row.id,
                            fillFive: featuringFirst && items.count == 5)
            } else {
                TVFilmRows(items: row.items, identifier: "home." + row.id) { film in nav.push(.detail(film)) }
            }
        }
        .animation(TVMotion.change(reduced), value: posters)
    }

    private func load() async {
        issue = nil
        if session.canSyncHome { await session.homeLayout.load() }
        guard !Task.isCancelled else { return }
        let saved = session.canFavorite && session.homeLayout.layout.visible.contains(.saved)
        async let favorites: Void = loadFavorites(ifVisible: saved)
        if session.can("我的媒体库") { await feed.reload() }
        await favorites
        guard !Task.isCancelled else { return }
        if saved { issue = session.favorites.error }
        if needsTrending {
            do {
                let response = try await session.api.fetchHomeFeed(group: .trending, filter: .week, region: nil, page: 1)
                try Task.checkCancellation()
                trending = response.data.items.map { CompanionFilm(home: $0.mediaDetailItem) }
            } catch {
                if !Task.isCancelled { issue = error.displayMessage }
            }
        } else {
            trending = []
        }
        guard !Task.isCancelled else { return }
        if shelves.isEmpty { issue = issue ?? feed.errorMessage }
        ready = true
        freshness.loaded = .now
    }

    private func loadFavorites(ifVisible visible: Bool) async {
        if visible { await session.favorites.reload(session.api) }
    }
}

/// Give the still its own portion of the spread instead of cropping it to the entire 8:1 strip.
private struct TVFeature: View {
    let title: String
    let item: TVListFilm
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            let short = bounds.size.height < 220
            ZStack(alignment: .leading) {
                Cinema.wash
                TVArtwork(path: item.backdrop ?? item.poster, size: .large)
                    .frame(width: width * 0.62)
                    .scaleEffect(focused && !reduced ? 1.035 : 1)
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black.opacity(0.18), location: 0.15),
                                               .init(color: .black, location: 0.45)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                VStack(alignment: .leading, spacing: short ? 9 : 14) {
                    HStack(spacing: 16) {
                        Rectangle().frame(width: 45, height: 3)
                        Text(title).tracking(2)
                        Text(filmLine(item.film.kind, item.season, item.status)).foregroundStyle(Cinema.quiet)
                    }
                    .font(.system(size: 26, weight: .semibold)).foregroundStyle(Cinema.accent).lineLimit(1)
                    Text(item.film.title).font(Cinema.heading(short ? 66 : 73))
                        .foregroundStyle(Cinema.ink).lineLimit(1).minimumScaleFactor(0.56)
                    let facts = item.program?.programFacts.filmText ?? filmLine(item.film.released, item.film.rating?.displayText)
                    if !facts.isEmpty {
                        Text(facts).font(.system(size: 27)).foregroundStyle(Cinema.quiet).lineLimit(1)
                    }
                }
                .frame(width: width * 0.43, alignment: .leading).padding(.leading, 49)
            }
            .overlay(alignment: .trailing) {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white).frame(width: 66, height: 66)
                    .background(focused ? Cinema.vermilion : Color.black.opacity(0.5), in: .circle)
                    .overlay(Circle().strokeBorder(.white.opacity(0.72), lineWidth: 2))
                    .padding(.trailing, 36)
            }
            .animation(TVMotion.change(reduced), value: focused)
        }
    }
}

struct TVSearch: View {
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var freshness = TVFreshness()
    @State private var store: GlobalSearchStore
    @State private var input = ""
    @AppStorage private var list: Bool
    private enum Filter: Hashable {
        case scope(SearchSource?)
        case type(String)
    }
    @FocusState private var filterFocus: Filter?

    init(session: CompanionSession, username: String) {
        _store = State(initialValue: GlobalSearchStore(session: session, username: username))
        _list = AppStorage(wrappedValue: false, TVListPage.search.storageKey(for: session.api))
    }

    var body: some View {
        let request = store.request
        let active = nav.tab == .search && phase == .active && nav.path.isEmpty
        let visit = active ? TVVisit(query: request, revision: nav.libraryRevision) : nil
        VStack(alignment: .leading, spacing: 25) {
            HStack(spacing: 30) {
                TextField(store.prompt, text: $input).onSubmit { submit() }.accessibilityIdentifier("query")
                Button("搜索", systemImage: "magnifyingglass") { submit() }.buttonStyle(TVButton())
            }
            if !request.term.isEmpty {
                filters(request)
                results(request)
            } else if !store.recent.isEmpty {
                TVHeading(title: "最近搜索")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(store.recent, id: \.self) { word in
                            Button(word) { input = word; submit() }.buttonStyle(TVButton())
                                .contextMenu {
                                    Button("删除这条记录", role: .destructive) { store.removeRecent(word) }
                                }
                        }
                        Button("清除记录") { store.clearRecent() }.buttonStyle(TVButton())
                    }.padding(10)
                }
            } else {
                TVMessage(text: "输入中文译名或原名，选择作品后查找下载资源。")
            }
            Spacer(minLength: 0)
        }
        .task(id: visit) {
            guard let visit else { return }
            if !request.term.isEmpty, !store.pending, freshness.isStale(visit.revision) {
                await store.refresh()
            } else {
                await store.search()
            }
            if !Task.isCancelled { freshness = TVFreshness(loaded: .now, revision: visit.revision) }
        }
        .onChange(of: request.sources) {
            if let scope = store.scope, !store.sources.contains(scope) { store.scope = nil }
        }
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            store.reset()
            return
        }
        if text == store.term {
            Task { await store.refresh() }
        } else {
            store.text = text
        }
        store.remember()
    }

    private func filters(_ request: GlobalSearchStore.Request) -> some View {
        HStack(spacing: 18) {
            if request.sources.count > 1 {
                Button("全部") { store.scope = nil }
                    .buttonStyle(TVButton(selected: request.scope == nil))
                    .focused($filterFocus, equals: .scope(nil))
                    .accessibilityIdentifier("search.scope.all")
                ForEach(request.sources, id: \.self) { source in
                    Button(source.rawValue) { store.scope = source }
                        .buttonStyle(TVButton(selected: request.scope == source))
                        .focused($filterFocus, equals: .scope(source))
                        .accessibilityIdentifier("search.scope." + source.rawValue)
                }
            }
            Spacer()
            Text("「\(request.term)」").lineLimit(1).foregroundStyle(Cinema.quiet)
            ForEach(["", "MOV", "TV"], id: \.self) { type in
                Button(type.isEmpty ? "全部类型" : type == "MOV" ? "电影" : "剧集") {
                    store.mediaType = type
                }
                .buttonStyle(TVButton(selected: store.mediaType == type))
                .focused($filterFocus, equals: .type(type))
                .accessibilityIdentifier("search.type." + (type.isEmpty ? "all" : type))
                .fixedSize()
            }
            if request.visible.contains(where: { $0 != .activity }) {
                TVLayoutButton(list: list, name: "搜索", identifier: "search") { list.toggle() }
            }
        }.focusSection()
    }

    struct ResultGroup {
        let source: SearchSource
        let group: GlobalSearchStore.Group?
        let hits: [SearchHit]
        let showAll: Bool

        @MainActor init(source: SearchSource, group: GlobalSearchStore.Group?, filtered: [SearchHit],
                        grouped: Bool, list: Bool) {
            self.source = source
            self.group = group
            let limit = list || source == .activity ? source.previewCount : TVLibrary.posterColumns.count
            hits = grouped ? Array(filtered.prefix(limit)) : filtered
            showAll = grouped && (filtered.count > limit || group?.cursor != nil)
        }

        var waiting: Bool { group == nil || group?.loading == .initial || group?.loading == .refresh }
        var empty: Bool { hits.isEmpty && group?.cursor == nil && group?.error == nil }
    }

    private func results(_ request: GlobalSearchStore.Request) -> some View {
        let sources = request.visible
        let groups = sources.map {
            ResultGroup(source: $0, group: store.groups[$0], filtered: store.filtered($0),
                        grouped: sources.count > 1, list: list)
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                if !store.pending {
                    ForEach(groups, id: \.source) { group in
                        if !group.empty || group.group?.notice != nil {
                            Section {
                                resultsSection(group)
                            } header: {
                                let hint = request.sources.count > 1 && request.scope != nil ? "按返回键切换来源" : nil
                                TVHeading(title: group.source.heading, note: group.group?.error == nil ? (group.group?.notice ?? hint) : nil)
                                    .padding(.bottom, 10)
                                    .background(Cinema.paper)
                            }
                        }
                    }
                }
                if store.pending || groups.contains(where: \.waiting) {
                    CinemaLoading("正在搜索").frame(maxWidth: .infinity)
                } else if groups.allSatisfy(\.empty) {
                    TVMessage(text: "没有找到相关内容")
                }
            }.padding(12)
        }
        .id([request.term, request.scope?.rawValue ?? "", store.mediaType])
        .animation(TVMotion.change(reduced), value: list)
        .accessibilityIdentifier("films.scroll")
        .onExitCommand {
            // Reach the pinned source row from any page without scrolling back through results.
            filterFocus = request.sources.count > 1 ? .scope(request.scope) : .type(store.mediaType)
        }
    }

    @ViewBuilder private func resultsSection(_ section: ResultGroup) -> some View {
        let source = section.source
        let group = section.group
        let hits = section.hits
        if !hits.isEmpty {
            if list && source != .activity {
                let films = hits.compactMap { hit -> TVListFilm? in
                    if case .film(let film) = hit { return TVListFilm(film: film) }
                    return nil
                }
                TVFilmRows(items: films, identifier: "result." + source.rawValue) { nav.push(.detail($0)) }
            } else {
                grid(hits, source: source)
            }
        }
        if let message = group?.error, group?.failedAppend != true {
            TVMessage(text: message) {
                Task { await store.load(source) }
            }.accessibilityIdentifier("search.retry." + source.rawValue)
        } else if section.showAll {
            Button("查看全部\(source.rawValue)结果", systemImage: "chevron.right") {
                store.scope = source
                filterFocus = .scope(source)
            }
            .buttonStyle(TVButton())
            .accessibilityIdentifier("search.all." + source.rawValue)
        } else if group?.cursor != nil {
            Button {
                guard group?.loading == nil else { return }
                Task { await store.load(source, more: true) }
            } label: {
                if group?.loading == .more { CinemaLoading("正在加载更多") }
                else { Text(group?.error == nil ? "更多\(source.rawValue)结果" : "加载失败，重试本页") }
            }
            .buttonStyle(TVButton())
            .accessibilityIdentifier("search.more." + source.rawValue)
        }
    }

    private func grid(_ hits: [SearchHit], source: SearchSource) -> some View {
        let columns = source == .activity
            ? Array(repeating: GridItem(.flexible(), spacing: 30, alignment: .top), count: 3)
            : Array(repeating: GridItem(.flexible(), spacing: 56, alignment: .top), count: TVLibrary.posterColumns.count)
        return LazyVGrid(columns: columns, spacing: 30) {
            ForEach(hits) { row in
                switch row {
                case .film(let film):
                    TVPoster(item: TVListFilm(film: film)) { nav.push(.detail($0)) }
                        .accessibilityIdentifier("result." + source.rawValue + "." + film.id)
                case .task(let task):
                    Button {
                        nav.push(.activity(task.id))
                    } label: {
                        VStack(alignment: .leading, spacing: 13) {
                            Text(task.title).lineLimit(2)
                            Text(filmLine(task.episode, task.statusTitle)).lineLimit(1).foregroundStyle(Cinema.quiet)
                        }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(TVButton(tile: true))
                        .accessibilityIdentifier("result." + source.rawValue + ".\(task.id)")
                }
            }
        }.focusSection()
    }
}

struct TVLibrary: View {
    static let posterColumns = Array(repeating: GridItem(.flexible(), spacing: 30, alignment: .top), count: 6)
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var filter = ShelfFilters()
    @Environment(\.scenePhase) private var phase
    @State private var freshness = TVFreshness()
    @State private var pages = 0
    @State private var films: [CompanionFilm] = []
    @State private var loading = false
    @State private var next: Int?
    @State private var issue: String?
    @State private var failedPage = 1
    @State private var notice: String?
    @State private var request = UUID()
    @State private var applied: ShelfFilters?
    @AppStorage private var list: Bool

    init(api: NastoolAPIClient) {
        _list = AppStorage(wrappedValue: false, TVListPage.library.storageKey(for: api))
    }

    private func open(_ film: CompanionFilm) {
        nav.push(.detail(film, filters: filter.filtersEditions ? filter : nil))
    }

    var body: some View {
        let active = nav.tab == .library && phase == .active && nav.path.isEmpty
        let visit = active ? TVVisit(query: filter, revision: nav.libraryRevision) : nil
        VStack(alignment: .leading, spacing: 25) {
            HStack(spacing: 20) {
                Text("片库").font(Cinema.heading(49))
                Spacer()
                if session.unifiedSearch {
                    ForEach(["all", "MOV", "TV"], id: \.self) { type in
                        Button(type == "all" ? "全部" : type == "MOV" ? "电影" : "剧集") { filter.kind = type }
                            .buttonStyle(TVButton(selected: filter.kind == type))
                    }
                    if session.streamSpecs {
                        Button("4K") { filter.resolution = filter.resolution == .uhd ? .all : .uhd }
                            .buttonStyle(TVButton(selected: filter.resolution == .uhd))
                        Button("多版本") { filter.copies.toggle() }.buttonStyle(TVButton(selected: filter.copies))
                        if session.subtitleCenter {
                            Button("缺中文字幕") { filter.chinese = filter.chinese == .missing ? .all : .missing }
                                .buttonStyle(TVButton(selected: filter.chinese == .missing))
                        }
                    }
                }
                TVLayoutButton(list: list, name: "片库", identifier: "library") { list.toggle() }
                Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }.buttonStyle(TVButton())
            }.focusSection()
            if let notice { Text(notice).foregroundStyle(Cinema.quiet) }
            ScrollView {
                LazyVStack(spacing: 26) {
                    if list {
                        TVFilmRows(items: films.map { TVListFilm(film: $0) }, identifier: "library", open: open)
                    } else {
                        LazyVGrid(columns: Self.posterColumns, spacing: 33) {
                            ForEach(films) { film in
                                TVPoster(item: TVListFilm(film: film), open: open)
                                    .accessibilityIdentifier("library." + film.id)
                            }
                        }.frame(maxWidth: .infinity).focusSection()
                    }
                    if loading { CinemaLoading("正在读取片库") }
                    else if let issue { TVMessage(text: issue) { Task { await load(page: failedPage) } } }
                    else if films.isEmpty { TVMessage(text: "暂无符合条件的作品") }
                    else if let next {
                        Button("加载更多") { Task { await load(page: next) } }.buttonStyle(TVButton())
                    }
                }.padding(14)
            }
            .animation(TVMotion.change(reduced), value: list)
            .accessibilityIdentifier("films.scroll")
        }
        .task(id: visit) {
            guard let visit else { return }
            if applied != filter || freshness.isStale(visit.revision) { await load() }
        }
    }

    private func load(page: Int = 1) async {
        let ticket = UUID()
        request = ticket
        let criteria = filter
        let revision = nav.libraryRevision
        if applied != criteria { films = []; next = nil; notice = nil; applied = nil; pages = 0 }
        loading = true
        issue = nil
        defer { if ticket == request { loading = false } }
        do {
            var items = page == 1 ? [] : films
            var keys = Set(items.map(\.id))
            var more = false
            var message: String?
            var last = page
            // Publish an updated snapshot only after replaying all previously visible pages.
            for number in page...max(pages, page) {
                let result = try await session.filmPage("", library: true, page: number, filters: criteria.parameters)
                guard !Task.isCancelled, criteria == filter, ticket == request else { return }
                items.append(contentsOf: result.items.filter { keys.insert($0.id).inserted })
                message = result.notice ?? message
                last = number
                more = result.more ?? (number < (result.pages ?? 1))
                if !more { break }
            }
            films = items
            applied = criteria
            pages = last
            notice = message
            next = more ? last + 1 : nil
            freshness = TVFreshness(loaded: .now, revision: revision)
        } catch {
            if !Task.isCancelled && request == ticket {
                failedPage = page
                issue = error.displayMessage
            }
        }
    }
}
