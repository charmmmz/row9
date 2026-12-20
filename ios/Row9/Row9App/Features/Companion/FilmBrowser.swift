import SwiftUI

private struct ShelfFilters: Equatable {
    var lossless = false
    var uhd = false
    var chinese = false
    var effect = ""
    var parameters: [String: String] {
        var result = [String: String]()
        if lossless { result["lossless_surround"] = "true" }
        if uhd { result["resolution"] = "4K" }
        if chinese { result["subtitles"] = "yes" }
        if !effect.isEmpty { result["effect"] = effect }
        return result
    }
}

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
    @State private var find = false
    @State private var reload = 0

    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var options: [String: String] { library && session.streamSpecs ? shelf.parameters : [:] }
    private var includeOwned: Bool { !library && session.unifiedSearch && session.can("我的媒体库") }
    private var includePrimary: Bool { library || session.can("资源搜索") }
    private var groups: FilmGroups {
        FilmGroups(owned: owned.items, results: results.items, filter: library ? "all" : filter)
    }

    private func master(_ current: String?) -> some View {
        VStack(spacing: 0) {
            header
            if !library || find {
                CompanionField(text: $text, placeholder: library ? "筛选片库" : "搜索电影或剧集")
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
                        FilmSummary(session: session, film: film) { selected = nil }
                    } else {
                        MovieSheet(session: session, film: film)
                    }
                }
            }
        }
        .task(id: options.merging(["q": query]) { _, value in value }) {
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
                if session.streamSpecs {
                    Menu {
                        Toggle("4K", isOn: $shelf.uhd)
                        Toggle("无损环绕声", isOn: $shelf.lossless)
                        Toggle("有中文字幕", isOn: $shelf.chinese)
                        Picker("动态范围", selection: $shelf.effect) {
                            Text("全部").tag("")
                            Text("杜比视界").tag("vision")
                            Text("HDR10+").tag("plus")
                            Text("HDR10").tag("hdr")
                            Text("SDR").tag("sdr")
                        }
                        Button("清空筛选") { shelf = ShelfFilters() }.disabled(options.isEmpty)
                    } label: {
                        Image(systemName: options.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("片库筛选").accessibilityValue("已选 \(options.count) 项")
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
        let waiting = owned.loading == .initial || results.loading == .initial
        return ScrollView {
            if films.owned.isEmpty && films.results.isEmpty && owned.loading == nil && results.loading == nil
                && results.message == nil && owned.message == nil {
                if !library && query.isEmpty {
                    ContentUnavailableView("输入片名开始搜索", systemImage: "magnifyingglass")
                } else {
                    ContentUnavailableView(library && text.isEmpty ? "暂无已同步的影片" : "没有匹配影片", systemImage: "film")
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
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await refresh(pulled: true) }
    }

    @ViewBuilder private func section(
        _ group: FilmResults, films: [CompanionFilm], current: String?, local: Bool, heading: String?
    ) -> some View {
        if let heading, !films.isEmpty || group.message != nil {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 14)
        }
        if let message = group.message {
            VStack {
                Text(message).font(.footnote).foregroundStyle(Cinema.accent)
                Button("重新加载") { Task { await fetch(group, local: local) } }
            }.padding()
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
                                selected: current == film.id, reload: reload)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("film." + film.id)
                    .disabled(onSubscribed != nil && film.mediaID == nil)
            }
        }.padding(.horizontal, 10).padding(.top, films.isEmpty ? 0 : 16)
        if group.loading == .more {
            CinemaLoading("正在加载更多").padding()
        } else if group.more {
            Button(local && !library ? "载入更多馆藏" : "载入更多") {
                Task { await fetch(group, local: local, next: true) }
            }.disabled(group.loading != nil).padding()
        }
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
                       preservingPages: Bool = false, pulled: Bool = false) async {
        let id = UUID()
        group.requestID = id
        group.loading = CinemaListLoad(next: next, refreshing: pulled || !group.items.isEmpty)
        group.message = nil
        defer { if id == group.requestID { group.loading = nil } }
        let start = next ? group.page + 1 : 1
        let end = preservingPages ? max(1, group.page) : start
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
                    if !next { reload += 1 }
                    group.message = response.notice
                    break
                }
            }
        } catch {
            if !Task.isCancelled, id == group.requestID, term == query { group.message = error.localizedDescription }
        }
    }
}

extension CompanionSession {
    func filmPage(_ term: String, library: Bool, page: Int, filters: [String: String] = [:]) async throws -> CompanionPage {
        if unifiedSearch {
            return try await api.searchFilms(term, library: library, page: page, filters: filters)
        }
        return try await api.companion(
            library ? "library" : "films", query: ["q": term, "page": String(page), "source": "tmdb"])
    }
}

@MainActor @Observable
private final class FilmResults {
    var items: [CompanionFilm] = []
    var more = false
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
