import SwiftUI

extension CompanionFilm {
    func tvDetailFormats(season: Int, episode: Int?, holdings: FilmHoldings?) -> FilmFormats? {
        if isTV && episode == nil { return nil }
        if let holdings { return holdings.files(episode: episode).first?.formats(episode: episode) }
        // The entry may describe a single episode, not the whole series.
        guard !isTV || (season == seasonNumber && episode == spec_episode) else { return nil }
        return listFormats
    }
}

struct TVFileLabel: View {
    let file: FilmHoldings.Version

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 26) {
                if !file.formats().isEmpty {
                    FilmListFormats(formats: file.formats(), detail: true)
                }
                Spacer()
                Text(file.size ?? "").monospacedDigit()
            }
            Text(filmLine(file.cut?.label, file.sourceLabel, file.codec, file.chinese == true ? "有中文" : nil))
                .font(.system(size: 25)).foregroundStyle(Cinema.quiet).lineLimit(1)
            if let name = file.file {
                Text(name).font(.system(size: 23)).foregroundStyle(Cinema.quiet).lineLimit(2)
            }
        }
    }
}

struct TVDetail: View {
    let film: CompanionFilm
    let filters: ShelfFilters?
    let origin: InboxItem?
    @Environment(\.dismiss) private var dismiss
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(TVActivityStore.self) private var activity
    @State private var season: Int
    @State private var episode: Int?
    @State private var remote: FilmCatalog?
    @State private var library: FilmHoldings?
    @State private var librarySeason: Int?
    @State private var artwork: String?
    @State private var loading = true
    @State private var error: String?
    @State private var searchIssue: String?
    @State private var watchIssue: String?
    @State private var infoIssue: String?
    @State private var infoAttempt = 0
    @State private var readingInfo = true
    @State private var infoTicket: UUID?
    @State private var libraryTicket: UUID?
    @State private var section: Section
    @State private var selectedFile: Int?
    @State private var returnTo: Control?
    @FocusState private var focused: Control?
    @State private var expandedCast = false
    @State private var expandedOverview = false

    private enum Section: String, CaseIterable {
        case about, episodes, files, tasks

        var label: String {
            switch self {
            case .about: "概览"
            case .episodes: "季与集"
            case .files: "版本与文件"
            case .tasks: "任务"
            }
        }
    }

    private enum Control: Hashable {
        case player, find, file(Int), subtitles(Int), tab(Section)
    }

    init(film: CompanionFilm, episode: Int?, filters: ShelfFilters?, origin: InboxItem? = nil) {
        self.film = film
        self.filters = filters
        self.origin = origin
        _season = State(initialValue: film.seasonNumber)
        let initial = episode ?? film.spec_episode
        _episode = State(initialValue: film.isTV ? initial.flatMap { (1...9999).contains($0) ? $0 : nil } : nil)
        _artwork = State(initialValue: film.art)
        _section = State(initialValue: film.isTV ? .episodes : (filters != nil ? .files : .about))
    }

    private var holdings: FilmHoldings? { librarySeason == season ? library : nil }
    private var catalog: FilmCatalog? {
        if let metadata = holdings?.metadata { return remote?.supplementingLibrary(metadata) ?? metadata }
        return remote
    }
    private var files: [FilmHoldings.Version] {
        if film.isTV && episode == nil { return [] }
        return holdings?.files(episode: episode) ?? []
    }
    private var matchingFile: Int? {
        guard let filters, let holdings else { return nil }
        return filters.selection(in: holdings, film: film, season: season, episode: episode)
    }
    private var formats: FilmFormats? {
        if let selectedFile, files.indices.contains(selectedFile) { return files[selectedFile].formats(episode: episode) }
        if filters != nil { return matchingFile.map { files[$0].formats(episode: episode, forList: true) } }
        return film.tvDetailFormats(season: season, episode: episode, holdings: holdings)
    }
    private var seasons: [Int] {
        var numbers = Set(catalog?.seasons?.map(\.number) ?? [])
        numbers.formUnion(film.subscriptions?.compactMap(\.number) ?? [])
        numbers.insert(season)
        return numbers.filter { (1...999).contains($0) }.sorted()
    }
    private var episodes: FilmEpisodes {
        let canReadQueue = session.activityTools && session.can("下载管理") && session.can("资源搜索")
        let owned = canReadQueue ? activity.queue.entries.filter {
            film.mediaID != nil && $0.task.tmdbID == film.mediaID && $0.task.mediaType == film.type
        } : []
        return FilmEpisodes(season: season, total: catalog?.seasons?.first(where: { $0.number == season })?.total,
                            lastAired: catalog?.lastAired, canCheckLibrary: session.can("我的媒体库"),
                            holdings: holdings, subscription: film.subscriptions?.first { $0.number == season },
                            transfers: owned, requested: episode)
    }
    private var subtitle: String {
        filmLine(film.released ?? catalog?.year, film.kind, catalog?.runtime_minutes.map { "\($0) 分钟" },
                 catalog?.genres?.prefix(2).joined(separator: " / "))
    }

    private var hasLibrary: Bool {
        session.can("我的媒体库") && (film.mediaID != nil || film.item_id?.filmText != nil)
    }

    private var player: TVPlayerTarget? {
        guard session.can("我的媒体库"), let holdings else { return nil }
        return TVPlayerTarget(film: film, season: season, episode: episode, library: holdings)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 58) {
            VStack(alignment: .leading, spacing: 23) {
                TVCover(title: film.title, path: artwork ?? film.image, note: subtitle,
                        formats: formats, height: 472)
                if let original = (catalog?.original_title ?? film.original_title)?.filmText, original != film.title {
                    Text(original).font(.system(size: 29)).lineLimit(2).foregroundStyle(Cinema.quiet)
                }
                if let note = film.tvCalendarNote(inLibrary: holdings?.local),
                   !film.isTV || (season == film.seasonNumber && episode == film.spec_episode) {
                    Text(note).font(.system(size: 26)).foregroundStyle(Cinema.accent).lineLimit(2)
                }
                TVDetailFacts(film: film, catalog: catalog, inLibrary: holdings?.local)
            }.frame(width: 665, alignment: .leading)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    actions
                    sections
                    if let error {
                        TVMessage(text: error) { Task { await load(season) } }
                    } else if (loading || readingInfo) && holdings == nil && catalog == nil {
                        CinemaLoading("正在核对作品与片库")
                    }
                    switch section {
                    case .about:
                        if let infoIssue {
                            TVMessage(text: infoIssue, action: "重新读取资料") { infoAttempt += 1 }
                        } else if readingInfo && catalog == nil && holdings != nil {
                            CinemaLoading("正在读取作品资料")
                        }
                        TVFilmOverview(film: film, catalog: catalog, loading: loading || readingInfo || infoIssue != nil || error != nil,
                                       expandedOverview: $expandedOverview, expandedCast: $expandedCast)
                    case .episodes:
                        episodeControls
                    case .files:
                        versions
                    case .tasks:
                        TVFilmTasks(film: film, origin: origin)
                    }
                }.padding(16)
            }
        }
        .padding(.top, 36)
        .task(id: season) {
            if holdings == nil && error == nil { await load(season) }
            else { loading = false }
        }
        .task(id: infoAttempt) { await loadCatalog() }
        .onAppear {
            if let returnTo { focused = returnTo; self.returnTo = nil }
        }
    }

    private var sections: some View {
        HStack(spacing: 11) {
            ForEach(Section.allCases, id: \.self) { page in
                if page == .about || (page == .episodes && film.isTV) || (page == .files && hasLibrary)
                    || (page == .tasks && TVFilmTasks.supports(film, session: session)) {
                    Button {
                        section = page
                    } label: {
                        HStack(spacing: 11) {
                            Text(page.label)
                            if page == .files && !files.isEmpty {
                                Text("\(files.count)").monospacedDigit().opacity(0.72)
                            }
                        }
                    }
                    .buttonStyle(TVButton(selected: page == section, zoom: false))
                    .focused($focused, equals: .tab(page))
                    .accessibilityIdentifier("detail.tab." + page.rawValue)
                }
            }
            Spacer(minLength: 0)
        }
        .focusSection()
        .padding(.bottom, 23)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var episodeLabel: String? {
        guard film.isTV else { return nil }
        return String(format: "S%02d", season) + (episode.map { String(format: "E%02d", $0) } ?? "")
    }

    private func choose(_ number: Int, episode next: Int?) {
        guard season != number || episode != next else { return }
        if season != number { error = nil; loading = true }
        season = number
        episode = next
        selectedFile = nil
        searchIssue = nil
        watchIssue = nil
    }

    private var episodeControls: some View {
        let list = episodes
        return VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 22) {
                Menu("第 \(season) 季") {
                    ForEach(seasons, id: \.self) { n in
                        Button("第 \(n) 季") { if season != n { choose(n, episode: nil) } }
                    }
                }
                Button("整季") { choose(season, episode: nil) }
                    .buttonStyle(TVButton(selected: episode == nil))
                    .accessibilityIdentifier("episode.season")
                Spacer()
                Text(filmLine(list.total > 0 ? "共 \(list.total) 集" : nil, list.owned.map { "已入库 \($0) 集" }))
                    .font(.system(size: 27)).foregroundStyle(Cinema.quiet)
            }.focusSection()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 15), count: 4), spacing: 15) {
                ForEach(list.rows) { row in
                    Button { choose(season, episode: row.id) } label: {
                        VStack(alignment: .leading, spacing: 11) {
                            Label("第 \(row.id) 集", systemImage: row.symbol)
                            Text(row.status).font(.system(size: 24)).opacity(0.8).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(21)
                    }
                    .buttonStyle(TVButton(selected: episode == row.id, tile: true))
                    .accessibilityIdentifier("episode.\(row.id)")
                }
            }
            if list.rows.isEmpty && !loading && error == nil {
                Text("暂无单集资料，可以按整季查找资源。").foregroundStyle(Cinema.quiet)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if let episodeLabel {
            HStack(spacing: 22) {
                Text(episodeLabel).font(Cinema.heading(43)).monospacedDigit()
                if let row = episodes.rows.first(where: { $0.id == episode }) {
                    Label(row.status, systemImage: row.symbol).font(.system(size: 28)).foregroundStyle(Cinema.quiet)
                }
            }
        }
        HStack(spacing: 15) {
            if let player {
                Button("在播放器中打开", systemImage: "arrow.up.forward.app") {
                    returnTo = .player
                    nav.push(.player(player))
                }.focused($focused, equals: .player).accessibilityIdentifier("detail.player")
            }
            if session.resourceReview && session.can("资源搜索"), let id = film.mediaID {
                let subject = ResourceSearchSubject(type: film.type, mediaID: id, season: film.isTV ? season : nil,
                                                    episode: film.isTV ? episode : nil)
                let pending = session.resourceSearches.submitting.contains(subject)
                Button(pending ? "正在查找…" : (episode == nil ? "查找资源" : "查找本集"), systemImage: "magnifyingglass") {
                    guard !pending else { return }
                    Task { await find(subject) }
                }.focused($focused, equals: .find).accessibilityIdentifier("detail.find")
            }
            TVWatchLater(film: film, holdings: holdings, season: season, episode: episode, issue: $watchIssue)
            if session.canFavorite, film.favoriteKey != nil { favorite }
        }.buttonStyle(TVButton()).lineLimit(1).minimumScaleFactor(0.85).focusSection()
        if let searchIssue { Text(searchIssue).foregroundStyle(Cinema.accent) }
        if let watchIssue { Text(watchIssue).foregroundStyle(Cinema.accent) }
        if session.canFavorite, film.favoriteKey != nil, let issue = session.favorites.error {
            Text(issue).foregroundStyle(Cinema.accent)
        }
        if let item = activity.task(for: film, season: season, episode: episode, origin: origin) {
            let returning = origin?.id == item.id
            Button(filmLine(returning ? "返回任务" : "任务", item.statusTitle, item.progress.map { "\(Int($0))%" }),
                   systemImage: "arrow.down.circle") {
                if returning { dismiss() }
                else { nav.push(.activity(item.id)) }
            }.buttonStyle(TVButton())
        }
    }

    private var favorite: some View {
        let store = session.favorites
        let selected = store.entry(film) != nil
        let retry = store.error != nil
        return Button {
            Task {
                if retry { await store.reload(session.api) }
                else { await store.toggle(film, api: session.api) }
            }
        } label: {
            Label(retry ? "重新读取收藏" : selected ? "取消收藏" : "收藏",
                  systemImage: retry ? "arrow.clockwise" : selected ? "heart.fill" : "heart")
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("detail.favorite")
        .disabled(!retry && !store.ready)
        .task {
            if !store.ready && !store.loading && !store.saving && !retry { await store.reload(session.api) }
        }
    }

    @ViewBuilder private var versions: some View {
        if film.isTV && episode == nil {
            Button("选择单集查看版本和字幕", systemImage: "rectangle.stack") {
                section = .episodes
                focused = .tab(.episodes)
            }.buttonStyle(TVButton())
        } else if let holdings, holdings.local && !files.isEmpty {
            ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                HStack(spacing: 19) {
                    Button {
                        selectedFile = index
                        returnTo = .file(index)
                        nav.push(.file(film, file, season, episode))
                    } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("版本 \(index + 1)").font(.system(size: 25, weight: .medium))
                                if matchingFile == index {
                                    Text("符合片库筛选").font(.system(size: 25)).foregroundStyle(Cinema.accent)
                                }
                                Spacer()
                                Label("文件详情", systemImage: "chevron.forward").labelStyle(.titleAndIcon)
                                    .font(.system(size: 24))
                            }
                            TVFileLabel(file: file)
                        }.padding(26)
                    }
                    .buttonStyle(TVButton(tile: true))
                    .focused($focused, equals: .file(index))
                    .accessibilityIdentifier("detail.file.\(index)")
                    if session.subtitleManagement,
                       let target = SubtitleTarget(film: film, file: file, season: season, episode: episode) {
                        Button("管理字幕", systemImage: "captions.bubble") {
                            selectedFile = index
                            returnTo = .subtitles(index)
                            nav.push(.subtitles(target, film.title, file.file ?? file.editionSummary))
                        }
                        .buttonStyle(TVButton()).fixedSize()
                        .focused($focused, equals: .subtitles(index))
                        .accessibilityIdentifier(index == 0 ? "detail.subtitles" : "detail.subtitles.\(index)")
                    }
                }.focusSection()
            }
        } else if !loading, let holdings, !holdings.local || holdings.complete {
            Text(holdings.local ? "暂无可查看的文件" : "尚未入库").foregroundStyle(Cinema.quiet)
        }
        if let holdings, holdings.local && !holdings.complete {
            Text("片库信息不完整，请稍后重新核对。").foregroundStyle(Cinema.quiet)
        }
    }

    private func load(_ number: Int) async {
        let ticket = UUID()
        libraryTicket = ticket
        error = nil
        loading = true
        defer { if libraryTicket == ticket && season == number { loading = false } }
        if hasLibrary {
            do {
                let current = try await session.api.holdings(film, season: number, metadata: true)
                guard !Task.isCancelled, season == number, libraryTicket == ticket else { return }
                library = current
                librarySeason = number
                if artwork == nil { artwork = current.metadata?.backdrop }
                selectedFile = nil
            } catch {
                if !Task.isCancelled && season == number && libraryTicket == ticket { self.error = error.displayMessage }
            }
        }
    }

    private func loadCatalog() async {
        let ticket = UUID()
        infoTicket = ticket
        defer { if infoTicket == ticket { readingInfo = false } }
        guard remote == nil, film.catalogID != nil, TVFactRequest.canRead(session.permissions) else { return }
        infoIssue = nil
        readingInfo = true
        do {
            let result = try await session.api.catalog(film)
            guard !Task.isCancelled, infoTicket == ticket else { return }
            remote = result
            if artwork == nil { artwork = result?.backdrop }
        } catch {
            if !Task.isCancelled && infoTicket == ticket { infoIssue = "未能读取在线资料" }
        }
    }

    private func find(_ subject: ResourceSearchSubject) async {
        let origin = nav.path.last?.id
        searchIssue = nil
        do {
            try await session.resourceSearches.submit(subject, film: film, backdrop: artwork, api: session.api)
            guard nav.path.last?.id == origin, !Task.isCancelled, !film.isTV || subject.season == season,
                  subject.episode == episode, let entry = session.resourceSearches.entry(for: subject) else { return }
            nav.push(.versions(entry))
        } catch {
            guard nav.path.last?.id == origin, !Task.isCancelled, !film.isTV || subject.season == season,
                  subject.episode == episode else { return }
            searchIssue = error.displayMessage
        }
    }
}
