import SwiftUI

struct ShelfFilters: Equatable {
    enum Chinese: String { case all = "", present = "yes", missing = "no" }
    enum Resolution: String { case all = "", uhd = "4K", fhd = "1080p" }

    var lossless = false
    var resolution: Resolution = .all
    var copies = false
    var kind = "all"
    var chinese: Chinese = .all
    var effect = ""
    var filtersEditions: Bool {
        copies || resolution != .all || lossless || chinese != .all || !effect.isEmpty
    }
    var parameters: [String: String] {
        var result = [String: String]()
        if lossless { result["lossless_surround"] = "true" }
        if resolution != .all { result["resolution"] = resolution.rawValue }
        if copies { result["copies"] = "true" }
        if kind != "all" { result["type"] = kind }
        if chinese != .all { result["subtitles"] = chinese.rawValue }
        if !effect.isEmpty { result["effect"] = effect }
        return result
    }

    func matches(_ file: FilmHoldings.Version) -> Bool {
        (!lossless || file.lossless_surround == true)
            && (resolution == .all || file.resolution == resolution.rawValue)
            && (effect.isEmpty || file.effect == effect)
            && (chinese == .all || file.chinese == (chinese == .present))
    }

    func initialEpisode(for film: CompanionFilm, season: Int, in holdings: FilmHoldings) -> Int? {
        guard film.isTV, season == film.specSeason, let episode = film.spec_episode,
              (1...9999).contains(episode), !holdings.files(episode: episode).isEmpty else { return nil }
        return episode
    }

    // A shelf result identifies a title, not the copy that matched the filters.
    func selection(in holdings: FilmHoldings, film: CompanionFilm, season: Int, episode: Int?,
                   keeping target: SubtitleTarget? = nil) -> Int? {
        if film.isTV && episode == nil { return nil }
        let files = holdings.files(episode: episode)
        if let target {
            return files.firstIndex { SubtitleTarget(film: film, file: $0, season: season, episode: episode) == target }
        }
        guard !copies || files.count > 1 else { return nil }
        let matches = files.indices.filter { self.matches(files[$0]) }
        guard holdings.complete, matches.count == 1, let index = matches.first else { return nil }
        if chinese != .all, SubtitleTarget(film: film, file: files[index], season: season, episode: episode) == nil {
            return nil
        }
        return index
    }

    func listFormats(for film: CompanionFilm, in holdings: FilmHoldings) -> FilmFormats? {
        let season = film.seasonNumber
        let episode = initialEpisode(for: film, season: season, in: holdings)
        guard let index = selection(in: holdings, film: film, season: season, episode: episode) else { return nil }
        let formats = holdings.files(episode: episode)[index].formats(episode: episode, forList: true)
        return formats.isEmpty ? nil : formats
    }
}

enum ShelfSort: String, CaseIterable {
    case added, year, title, relevance

    var label: String {
        switch self {
        case .added: "最近入库"
        case .year: "上映年份"
        case .title: "按片名"
        case .relevance: "相关性"
        }
    }
}

#if os(iOS)
struct FilmBrowser: View {
    let session: CompanionSession
    let library: Bool
    var onSubscribed: (() -> Void)?
    @State private var subscriptionTarget: SubscriptionRequest?
    @Environment(\.dismiss) private var dismiss
    @State private var results = FilmResults()
    @State private var owned = FilmResults()
    @State private var selected: String?
    @State private var text = ""
    @State private var filter = "all"
    @State private var shelf = ShelfFilters()
    @State private var browseSort = ShelfSort.added
    @State private var searchSort = ShelfSort.relevance
    @State private var managingSubtitles = false
    @State private var find = false
    @State private var reload = 0
    @State private var displayedQuery: [String: String]?

    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canFilter: Bool { library && session.unifiedSearch && session.streamSpecs }
    private var sorting: Binding<ShelfSort> { query.isEmpty ? $browseSort : $searchSort }
    private var options: [String: String] {
        guard canFilter else { return [:] }
        var parameters = shelf.parameters
        parameters["sort"] = sorting.wrappedValue.rawValue
        return parameters
    }
    private var editionFilters: ShelfFilters? {
        canFilter && shelf.filtersEditions ? shelf : nil
    }
    private var includeOwned: Bool { !library && session.unifiedSearch && session.can("我的媒体库") }
    private var includePrimary: Bool { library || session.can("资源搜索") }
    private var sources: [SearchSource] {
        if library { return [.library] }
        return (includeOwned ? [.library] : []) + (includePrimary ? [.online] : [])
    }

    private func results(for source: SearchSource) -> FilmResults {
        source == .library && !library ? owned : results
    }
    private var groups: FilmGroups {
        FilmGroups(owned: owned.items, results: results.items, filter: library ? "all" : filter)
    }

    private func master(_ current: String?) -> some View {
        VStack(spacing: 0) {
            header
            if !library || find {
                CompanionField(text: $text, placeholder: library ? "筛选片库" : "搜索电影或剧集",
                               autofocus: find || onSubscribed != nil)
            }
            if library {
                Divider().padding(.horizontal, 20).padding(.top, 7)
            } else {
                FilmFilters(entries: [("all", "全部"), ("MOV", "电影"), ("TV", "剧集")], selection: $filter)
            }
            catalog(current)
        }
    }

    var body: some View {
        let request = options.merging(["q": query]) { _, value in value }
        Group {
            if let onSubscribed {
                master(nil)
                    .foregroundStyle(Cinema.ink).background(Cinema.paper)
                    .sheet(item: $subscriptionTarget) { request in
                        SubscriptionEditor(session: session, request: request, wide: false) {
                            subscriptionTarget = nil
                            session.changed()
                            onSubscribed()
                        }
                    }
            } else {
                CompanionColumns(items: groups.owned + groups.results, selected: $selected,
                                 compactSheet: true, master: master) { film, wide in
                    if wide {
                        FilmSummary(session: session, film: film, shelfFilters: editionFilters,
                                    initialSection: library ? .library : .overview) { selected = nil }
                    } else {
                        MovieSheet(session: session, film: film, shelfFilters: editionFilters,
                                   initialSection: library ? .library : .overview)
                    }
                }
            }
        }
        .prepareListFavorites(session, enabled: onSubscribed == nil)
        .task(id: request) {
            // A tab or collection can cover this view without changing the user's query.
            if displayedQuery == request, results.page > 0 || owned.page > 0 {
                await refresh(preservingPages: true)
                return
            }
            displayedQuery = request
            selected = nil
            results = FilmResults()
            owned = FilmResults()
            guard library || !query.isEmpty else { return }
            if includePrimary { results.loading = .initial }
            if includeOwned { owned.loading = .initial }
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            await refresh()
        }
        .onChange(of: filter) { selected = nil }
        .fullScreenCover(isPresented: $managingSubtitles) {
            SubtitleCenter(session: session)
        }
        .onChange(of: session.subtitleCenter) { if !session.subtitleCenter { managingSubtitles = false } }
        .onChange(of: session.changes) {
            Task { await refresh(preservingPages: true) }
        }
    }

    private var header: some View {
        CompanionHeader(title: onSubscribed != nil ? "添加订阅" : library ? "片库" : "搜索") {
            if onSubscribed != nil {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("关闭添加订阅")
            } else if library {
                if session.subtitleCenter {
                    Button { managingSubtitles = true } label: {
                        Image(systemName: "captions.bubble").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("字幕管理").accessibilityIdentifier("library.subtitleCenter")
                }
                if canFilter {
                    Menu {
                        Picker("排序", selection: sorting) {
                            ForEach(ShelfSort.allCases, id: \.self) { sort in
                                if sort != .relevance || !query.isEmpty { Text(sort.label).tag(sort) }
                            }
                        }.pickerStyle(.inline)
                    } label: {
                        Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44)
                    }.accessibilityLabel("片库排序").accessibilityValue(sorting.wrappedValue.label)
                    Menu {
                        Picker("类型", selection: $shelf.kind) {
                            Text("全部").tag("all")
                            Text("电影").tag("movie")
                            Text("剧集").tag("series")
                        }
                        Picker("分辨率", selection: $shelf.resolution) {
                            Text("全部").tag(ShelfFilters.Resolution.all)
                            Text("4K").tag(ShelfFilters.Resolution.uhd)
                            Text("1080p").tag(ShelfFilters.Resolution.fhd)
                        }
                        Toggle("仅多版本", isOn: $shelf.copies)
                        Toggle("无损环绕声", isOn: $shelf.lossless)
                        Menu {
                            Picker("中文字幕", selection: $shelf.chinese) {
                                Text("全部").tag(ShelfFilters.Chinese.all)
                                Text("有").tag(ShelfFilters.Chinese.present)
                                Text("无").tag(ShelfFilters.Chinese.missing)
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Text("中文字幕")
                            switch shelf.chinese {
                            case .all: Text("全部")
                            case .present: Text("有")
                            case .missing: Text("无")
                            }
                        }
                        Picker("动态范围", selection: $shelf.effect) {
                            Text("全部").tag("")
                            Text("杜比视界").tag("vision")
                            Text("HDR10+").tag("plus")
                            Text("HDR10").tag("hdr")
                            Text("SDR").tag("sdr")
                        }
                        if !shelf.parameters.isEmpty {
                            Button("清空筛选") { shelf = ShelfFilters() }
                        }
                    } label: {
                        Image(systemName: shelf.parameters.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("片库筛选").accessibilityValue("已选 \(shelf.parameters.count) 项")
                }
                Button {
                    find.toggle()
                    text = ""
                } label: {
                    Image(systemName: find ? "xmark" : "magnifyingglass").frame(width: 44, height: 44)
                }.accessibilityLabel(find ? "关闭片库搜索" : "搜索片库")
            }
        }
    }

    private func catalog(_ current: String?) -> some View {
        let films = groups
        let waiting = sources.contains { results(for: $0).loading == .initial }
        let feedback = SearchFeedback.grouped(sources) { source in
            let group = results(for: source)
            return group.loading == nil ? (group.message, nil) : (nil, nil)
        }
        return ScrollView {
            if (library || !query.isEmpty) && films.owned.isEmpty && films.results.isEmpty
                && feedback.isEmpty && sources.allSatisfy({ results(for: $0).page > 0 && results(for: $0).loading == nil }) {
                if canFilter && !shelf.parameters.isEmpty {
                    ContentUnavailableView {
                        Label("没有匹配影片", systemImage: "film")
                    } actions: {
                        Button("清空筛选") { shelf = ShelfFilters() }
                            .frame(minHeight: 44).foregroundStyle(Cinema.accent)
                    }
                } else {
                    ContentUnavailableView(query.isEmpty ? "暂无已同步的影片" : "没有匹配影片", systemImage: "film")
                }
            }
            if includeOwned {
                section(owned, films: films.owned, current: current, local: true, heading: "我的片库")
            }
            if includePrimary {
                section(results, films: films.results, current: current, local: library,
                        heading: library ? nil : "探索更多")
            }
            // Local and online requests share a single status for the user's search.
            if waiting {
                CinemaLoading(library ? "正在加载片库" : "正在搜索影片")
                    .frame(maxWidth: .infinity).padding()
            } else {
                ForEach(feedback) { issue in
                    ServerNotice(message: issue.label(visibleCount: sources.count)) {
                        await retry(issue)
                    }.padding()
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refresh(pulled: true) }
    }

    @ViewBuilder private func section(
        _ group: FilmResults, films: [CompanionFilm], current: String?, local: Bool, heading: String?
    ) -> some View {
        if let heading, !films.isEmpty {
            Text(heading).font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 20).padding(.top, 8)
        }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(films) { film in
                Button {
                    if onSubscribed != nil, let mid = film.mediaID {
                        subscriptionTarget = SubscriptionRequest(film: film, mediaID: mid, season: film.seasonNumber)
                    } else {
                        selected = film.id
                    }
                } label: {
                    FilmListRow(film: film, api: session.api, library: local,
                                selected: current == film.id, reload: reload, shelfFilters: editionFilters)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("film." + film.id)
                    .disabled(onSubscribed != nil && film.mediaID == nil)
                    .modifier(FilmFavoriteShortcut(session: session, film: film, enabled: onSubscribed == nil))
            }
        }.padding(.horizontal, 10).padding(.top, library && !films.isEmpty ? 6 : 0)
        if group.loading == .more {
            CinemaLoading("正在加载更多").padding()
        } else if group.more && !group.failedAppend {
            Button(local && !library ? "载入更多馆藏" : "载入更多") {
                Task { await fetch(group, local: local, next: true) }
            }.disabled(group.loading != nil).padding()
        }
    }

    private func retry(_ issue: SearchFeedback) async {
        async let local: Void = retry(issue, source: .library)
        await retry(issue, source: .online)
        await local
    }

    private func retry(_ issue: SearchFeedback, source: SearchSource) async {
        guard issue.sources.contains(source), sources.contains(source) else { return }
        let group = results(for: source)
        guard group.message == issue.message, group.loading == nil else { return }
        await fetch(group, local: source == .library, next: group.failedAppend, preservingPages: true, retrying: true)
    }

    private func refresh(preservingPages: Bool = false, pulled: Bool = false) async {
        guard library || !query.isEmpty else { return }
        async let local: Void = fetchOwned(preservingPages: preservingPages, pulled: pulled)
        if includePrimary { await fetch(results, local: library, preservingPages: preservingPages, pulled: pulled) }
        await local
    }

    private func fetchOwned(preservingPages: Bool, pulled: Bool) async {
        if includeOwned { await fetch(owned, local: true, preservingPages: preservingPages, pulled: pulled) }
    }

    private func fetch(_ group: FilmResults, local: Bool, next: Bool = false,
                       preservingPages: Bool = false, pulled: Bool = false, retrying: Bool = false) async {
        let id = UUID()
        group.requestID = id
        group.loading = CinemaListLoad(next: next, refreshing: pulled || (!retrying && group.page > 0))
        group.message = nil
        defer { if id == group.requestID { group.loading = nil } }
        let start = next ? group.page + 1 : 1
        let end = preservingPages && !next ? max(1, group.page) : start
        let term = query
        let selectedOptions = options
        do {
            var items = next ? group.items : []
            var keys = Set(items.map(\.id))
            for index in start...end {
                let response = try await session.filmPage(term, library: local, page: index, filters: selectedOptions)
                guard !Task.isCancelled, id == group.requestID, term == query, selectedOptions == options else { return }
                items.append(contentsOf: response.items.filter { keys.insert($0.id).inserted })
                let hasMore = response.more ?? (index < (response.pages ?? 1))
                if !hasMore || index == end {
                    group.items = items
                    group.page = index
                    group.more = hasMore
                    group.failedAppend = false
                    if !next { reload += 1 }
                    group.message = response.notice
                    break
                }
            }
        } catch {
            if !Task.isCancelled, !error.isRequestCancellation, id == group.requestID, term == query, selectedOptions == options {
                group.message = error.listMessage
                group.failedAppend = next
            }
        }
    }
}
#endif

extension CompanionSession {
    func filmPage(_ term: String, library: Bool, page: Int, filters: [String: String] = [:],
                  provider: FilmSearchProvider = .tmdb) async throws -> CompanionPage {
        if unifiedSearch {
            return try await api.searchFilms(term, library: library, page: page, filters: filters, provider: provider)
        }
        return try await api.companion(
            library ? "library" : "films", query: ["q": term, "page": String(page), "source": library ? "tmdb" : provider.rawValue])
    }
}

#if os(iOS)
@MainActor @Observable
private final class FilmResults {
    var items: [CompanionFilm] = []
    var more = false
    var failedAppend = false
    var page = 0
    var loading: CinemaListLoad?
    var message: String?
    var requestID = UUID()
}

struct FilmGroups {
    let owned: [CompanionFilm]
    let results: [CompanionFilm]

    init(owned: [CompanionFilm], results: [CompanionFilm], filter: String) {
        let keys = Set(owned.map(\.id))
        self.owned = owned.filter { filter == "all" || $0.type == filter }
        self.results = results.filter { !keys.contains($0.id) && (filter == "all" || $0.type == filter) }
    }
}

struct ResourceWorkspace: View {
    let session: CompanionSession
    let film: CompanionFilm?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SearchView(api: session.api, imageBaseURL: session.api.baseURL, isActive: false,
                       initialFilm: film?.candidate, reviewSession: session.resourceReview ? session : nil)
                .navigationTitle(film?.title ?? "资源搜索历史")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
#endif
