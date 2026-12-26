import SwiftUI

struct TVHome: View {
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var feed: ForYouStore
    @State private var trending: [CompanionFilm] = []
    @State private var issue: String?
    @State private var ready = false

    init(session: CompanionSession) {
        _feed = State(initialValue: ForYouStore(api: session.api))
    }

    private struct Shelf: Identifiable {
        let id, title: String
        let films: [CompanionFilm]
    }

    private var shelves: [Shelf] {
        var sections: [Shelf] = []
        func add(_ id: String, _ title: String, _ rows: [ForYouItem]) {
            var seen = Set<String>()
            let films = rows.map { CompanionFilm(home: $0.resumeDetailItem) }
                .filter { seen.insert($0.id).inserted }
            guard !films.isEmpty else { return }
            sections.append(Shelf(id: id, title: title, films: films))
        }
        add("picks", feed.lineupTitle, feed.lineup)
        for shelf in session.homeLayout.layout.visible {
            let rows = switch shelf {
            case .festival: feed.festival?.films ?? []
            case .resume: feed.inProgress
            default: feed.homeItems(shelf)
            }
            add(shelf.rawValue, shelf.title, rows)
        }
        if !trending.isEmpty {
            sections.append(Shelf(id: "online", title: "本周热门", films: trending))
        }
        return sections
    }

    var body: some View {
        let rows = shelves
        Group {
            if let first = rows.first, let hero = first.films.first {
                ScrollView {
                    VStack(alignment: .leading, spacing: 32) {
                        Button { nav.push(.detail(hero)) } label: {
                            ZStack(alignment: .leading) {
                                TVArtwork(path: hero.art ?? hero.image, large: true)
                                LinearGradient(colors: [.black.opacity(0.95), .black.opacity(0.62), .clear],
                                               startPoint: .leading, endPoint: .trailing)
                                VStack(alignment: .leading, spacing: 20) {
                                    Text(first.title).font(.system(size: 30, weight: .semibold)).foregroundStyle(Cinema.accent)
                                    Text(hero.title).font(Cinema.heading(74)).lineLimit(2).minimumScaleFactor(0.65)
                                    Text(filmLine(hero.released, hero.kind, hero.rating?.displayText))
                                    Label("查看详情", systemImage: "chevron.forward.circle.fill")
                                        .font(.system(size: 30, weight: .semibold)).padding(.top, 12)
                                }.padding(54).frame(maxWidth: 970, alignment: .leading).foregroundStyle(.white)
                            }.frame(height: 400)
                        }
                        .buttonStyle(TVButton(tile: true)).accessibilityIdentifier("home.featured")
                        ForEach(rows) { row in
                            TVShelf(title: row.title, films: row.films)
                        }
                        if let issue { Text(issue).foregroundStyle(Cinema.accent) }
                        Button("刷新发现", systemImage: "arrow.clockwise") { Task { await load() } }
                            .buttonStyle(TVButton())
                    }.padding(.horizontal, 24).padding(.vertical, 13)
                }
            } else if !ready {
                CinemaLoading("正在读取推荐")
            } else {
                TVMessage(text: issue ?? "暂无推荐内容") { Task { await load() } }
            }
        }
        .task { if !ready { await load() } }
    }

    private func load() async {
        issue = nil
        if session.canSyncHome { await session.homeLayout.load() }
        guard !Task.isCancelled else { return }
        if session.can("我的媒体库") { await feed.reload() }
        guard !Task.isCancelled else { return }
        if shelves.allSatisfy({ $0.id == "online" }) && session.homeLayout.layout.visible.contains(.trending) {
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
    }
}

struct TVSearch: View {
    @Environment(TVNavigation.self) private var nav
    @State private var store: GlobalSearchStore
    @State private var input = ""

    init(session: CompanionSession, username: String) {
        _store = State(initialValue: GlobalSearchStore(session: session, username: username))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            HStack(spacing: 30) {
                TextField(store.prompt, text: $input).onSubmit { submit() }.accessibilityIdentifier("query")
                Button("搜索", systemImage: "magnifyingglass") { submit() }.buttonStyle(TVButton())
            }
            if !store.term.isEmpty {
                HStack(spacing: 20) {
                    Button("全部") { store.scope = nil }.buttonStyle(TVButton(selected: store.scope == nil))
                    ForEach(store.sources, id: \.self) { source in
                        Button(source.rawValue) { store.scope = source }.buttonStyle(TVButton(selected: store.scope == source))
                    }
                    Spacer()
                    Text("「\(store.term)」").lineLimit(1).foregroundStyle(Cinema.quiet)
                }.focusSection()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 25) {
                        ForEach(store.request.visible, id: \.self) { source in
                            results(source)
                        }
                        if !store.pending && store.request.visible.allSatisfy({
                            store.filtered($0).isEmpty && store.groups[$0]?.loading == nil && store.groups[$0]?.error == nil
                        }) {
                            TVMessage(text: "没有找到相关内容")
                        }
                    }.padding(12)
                }
            } else if !store.recent.isEmpty {
                TVHeading(title: "最近搜索")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(store.recent, id: \.self) { word in
                            Button(word) { input = word; submit() }.buttonStyle(TVButton())
                        }
                        Button("清除记录") { store.clearRecent() }.buttonStyle(TVButton())
                    }.padding(10)
                }
            } else {
                TVMessage(text: "输入中文译名或原名，选择作品后查找下载资源。")
            }
            Spacer(minLength: 0)
        }
        .task(id: store.request) { await store.search() }
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == store.term {
            Task { for source in store.request.visible { await store.load(source) } }
        } else {
            store.text = text
        }
        store.remember()
    }

    @ViewBuilder private func results(_ source: SearchSource) -> some View {
        let group = store.groups[source]
        let hits = store.filtered(source)
        if !hits.isEmpty {
            TVHeading(title: source.heading, note: group?.notice)
            LazyVGrid(columns: TVLibrary.columns, spacing: 30) {
                ForEach(hits) { row in
                    switch row {
                    case .film(let film):
                        Button { nav.push(.detail(film)) } label: { TVFilmCard(film: film) }
                            .buttonStyle(TVButton(tile: true))
                            .accessibilityIdentifier("result." + source.rawValue + "." + film.id)
                    case .task(let task):
                        Button {
                            if let film = CompanionFilm(task: task) {
                                nav.push(.detail(film, episode: task.singleEpisode?.episode))
                            } else { nav.activity(task.id) }
                        } label: {
                            VStack(alignment: .leading, spacing: 13) {
                                Text(task.title).lineLimit(2)
                                Text(task.statusTitle).foregroundStyle(Cinema.quiet)
                            }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(TVButton(tile: true))
                    }
                }
            }.focusSection()
        }
        if group?.loading != nil {
            CinemaLoading("正在搜索\(source.rawValue)")
        } else if let message = group?.error {
            TVMessage(text: message) { Task { await store.load(source) } }
        } else if group?.cursor != nil {
            Button("更多\(source.rawValue)结果") { Task { await store.load(source, more: true) } }.buttonStyle(TVButton())
        }
    }
}

struct TVLibrary: View {
    static let columns = Array(repeating: GridItem(.flexible(), spacing: 32), count: 4)
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var filter = ShelfFilters()
    @State private var films: [CompanionFilm] = []
    @State private var loading = false
    @State private var next: Int?
    @State private var issue: String?
    @State private var notice: String?
    @State private var request = UUID()
    @State private var applied: ShelfFilters?

    var body: some View {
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
                Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }.buttonStyle(TVButton())
            }
            if let notice { Text(notice).foregroundStyle(Cinema.quiet) }
            ScrollView {
                LazyVStack(spacing: 26) {
                    LazyVGrid(columns: Self.columns, spacing: 33) {
                        ForEach(films) { film in
                            Button { nav.push(.detail(film, filters: filter.filtersEditions ? filter : nil)) } label: {
                                TVFilmCard(film: film)
                            }
                                .buttonStyle(TVButton(tile: true))
                                .accessibilityIdentifier("library." + film.id)
                        }
                    }
                    if loading { CinemaLoading("正在读取片库") }
                    else if let issue { TVMessage(text: issue) { Task { await load() } } }
                    else if films.isEmpty { TVMessage(text: "暂无符合条件的作品") }
                    else if let next {
                        Button("加载更多") { Task { await load(page: next) } }.buttonStyle(TVButton())
                    }
                }.padding(14)
            }
        }
        .task(id: filter) { if applied != filter { await load() } }
    }

    private func load(page: Int = 1) async {
        let ticket = UUID()
        request = ticket
        let criteria = filter
        if applied != criteria { films = []; next = nil; notice = nil; applied = nil }
        loading = true
        issue = nil
        defer { if ticket == request { loading = false } }
        do {
            let result = try await session.filmPage("", library: true, page: page, filters: criteria.parameters)
            guard !Task.isCancelled, criteria == filter, ticket == request else { return }
            var items = page == 1 ? [] : films
            var keys = Set(items.map(\.id))
            items.append(contentsOf: result.items.filter { keys.insert($0.id).inserted })
            films = items
            applied = criteria
            notice = result.notice
            next = (result.more ?? (page < (result.pages ?? 1))) ? page + 1 : nil
        } catch {
            if !Task.isCancelled && request == ticket { issue = error.displayMessage }
        }
    }
}
