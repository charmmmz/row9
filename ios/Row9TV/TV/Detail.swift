import SwiftUI

struct TVFileLabel: View {
    let file: FilmHoldings.Version

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 26) {
                if !file.formats().isEmpty {
                    FilmListFormats(formats: file.formats(), detail: true, singleLine: true)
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
    @State private var savingWatch = false
    @State private var restorePlayer = false
    @FocusState private var playerFocus: Bool

    init(film: CompanionFilm, episode: Int?, filters: ShelfFilters?) {
        self.film = film
        self.filters = filters
        _season = State(initialValue: film.seasonNumber)
        let initial = episode ?? film.spec_episode
        _episode = State(initialValue: film.isTV ? initial.flatMap { (1...9999).contains($0) ? $0 : nil } : nil)
        _artwork = State(initialValue: film.art)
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
        if filters != nil { return matchingFile.map { files[$0].formats(episode: episode, forList: true) } }
        return files.first?.formats() ?? film.listFormats
    }
    private var seasons: [Int] {
        var numbers = Set(catalog?.seasons?.map(\.number) ?? [])
        numbers.formUnion(film.subscriptions?.compactMap(\.number) ?? [])
        numbers.insert(season)
        return numbers.filter { (1...999).contains($0) }.sorted()
    }
    private var episodes: FilmEpisodes {
        let owned = activity.queue.entries.filter {
            film.mediaID != nil && $0.task.tmdbID == film.mediaID && $0.task.mediaType == film.type
        }
        return FilmEpisodes(season: season, total: catalog?.seasons?.first(where: { $0.number == season })?.total,
                            lastAired: catalog?.lastAired, canCheckLibrary: session.can("我的媒体库"),
                            holdings: holdings, subscription: film.subscriptions?.first { $0.number == season },
                            transfers: owned, requested: episode)
    }
    private var subtitle: String {
        let score = catalog?.vote.map { String(format: "TMDB %.1f", $0) }
        return filmLine(film.released ?? catalog?.year, film.kind, catalog?.runtime_minutes.map { "\($0) 分钟" },
                        score, film.rating?.displayText)
    }
    private var player: TVPlayerTarget? {
        guard session.can("我的媒体库"), let holdings else { return nil }
        return TVPlayerTarget(film: film, season: season, episode: episode, library: holdings)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 58) {
            VStack(alignment: .leading, spacing: 25) {
                TVCover(title: film.title, path: artwork ?? film.image, note: subtitle,
                        formats: formats, height: 534)
                if let original = catalog?.original_title ?? film.original_title, original != film.title {
                    Text(original).lineLimit(1).foregroundStyle(Cinema.quiet)
                }
                if let overview = catalog?.overview {
                    Text(overview).lineLimit(5).lineSpacing(5).font(.system(size: 28))
                }
                if let note = film.calendarNote,
                   !film.isTV || (season == film.seasonNumber && episode == film.spec_episode) {
                    Text(note).font(.system(size: 26)).foregroundStyle(Cinema.accent)
                }
            }.frame(width: 665)
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    TVHeading(title: film.title, note: episodeLabel)
                    if film.isTV { episodeControls }
                    actions
                    if let error { TVMessage(text: error) { Task { await load(season) } } }
                    else if loading && holdings == nil { CinemaLoading("正在核对作品与片库") }
                    versions
                    if let people = catalog?.people, !people.isEmpty {
                        Text("主创与演员").font(Cinema.heading(34))
                        Text(people.prefix(4).map(\.name).joined(separator: "  ·  ")).foregroundStyle(Cinema.quiet)
                    }
                    if let related = catalog?.related, session.can("探索"), !related.isEmpty {
                        TVShelf(title: "相似作品", films: related)
                    }
                }.padding(15)
            }
        }
        .padding(.top, 36)
        .task(id: season) { await load(season) }
        .onAppear {
            if restorePlayer { playerFocus = true; restorePlayer = false }
        }
    }

    private var episodeLabel: String? {
        guard film.isTV else { return nil }
        return String(format: "S%02d", season) + (episode.map { String(format: "E%02d", $0) } ?? "")
    }

    @ViewBuilder private var episodeControls: some View {
        let rows = episodes.rows
        ScrollView(.horizontal) {
            HStack(spacing: 17) {
                Menu("第 \(season) 季") {
                    ForEach(seasons, id: \.self) { n in
                        Button("第 \(n) 季") {
                            if season != n { episode = nil; season = n; searchIssue = nil; watchIssue = nil }
                        }
                    }
                }
                Button("整季") { episode = nil }.buttonStyle(TVButton(selected: episode == nil))
                ForEach(rows) { row in
                    Button("第 \(row.id) 集", systemImage: row.symbol) {
                        episode = row.id
                        searchIssue = nil
                        watchIssue = nil
                    }
                    .buttonStyle(TVButton(selected: episode == row.id))
                    .accessibilityIdentifier("episode.\(row.id)")
                }
            }.padding(10)
        }.focusSection()
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 21) {
            if let player {
                Button("在播放器中打开", systemImage: "arrow.up.forward.app") {
                    restorePlayer = true
                    nav.push(.player(player))
                }.focused($playerFocus).accessibilityIdentifier("detail.player")
            }
            if session.resourceReview && session.can("资源搜索"), let id = film.mediaID {
                let subject = ResourceSearchSubject(type: film.type, mediaID: id, season: film.isTV ? season : nil,
                                                    episode: film.isTV ? episode : nil)
                let pending = session.resourceSearches.submitting.contains(subject)
                Button(pending ? "正在查找…" : (episode == nil ? "查找资源" : "查找本集"), systemImage: "magnifyingglass") {
                    guard !pending else { return }
                    Task { await find(subject) }
                }.accessibilityIdentifier("detail.find")
            }
            watchLater
        }.buttonStyle(TVButton()).focusSection()
        if let message = searchIssue ?? watchIssue { Text(message).foregroundStyle(Cinema.accent) }
        if let item = activity.task(for: film, season: season, episode: episode) {
            Button(filmLine("任务", item.statusTitle, item.progress.map { "\(Int($0))%" }), systemImage: "arrow.down.circle") {
                nav.activity(item.id)
            }.buttonStyle(TVButton())
        }
    }

    @ViewBuilder private var watchLater: some View {
        if session.canWatchLater, let target = WatchTarget(film: film, holdings: holdings),
           let snapshot = session.watchLater.snapshot, let request = snapshot.request(target),
           !request.needsEpisode || episode != nil {
            let added = snapshot.entries(for: target).contains {
                !request.needsEpisode || ($0.episode == episode && $0.season == season)
            }
            Button(added ? "已待播" : savingWatch ? "加入中…" : "加入待播", systemImage: added ? "checkmark" : "plus") {
                guard !added, !savingWatch else { return }
                let chosen = episode
                let number = season
                savingWatch = true
                watchIssue = nil
                Task {
                    defer { savingWatch = false }
                    do {
                        var selected: WatchEpisode?
                        if request.needsEpisode {
                            let matches = try await session.watchLater.episodes(request).filter {
                                $0.canAdd && $0.season == number && $0.episode == chosen
                            }
                            guard matches.count == 1 else { watchIssue = "无法确认这一集，请在媒体库中核对。"; return }
                            selected = matches.first
                        }
                        guard number == season, chosen == episode else { return }
                        if await session.watchLater.add(request, episode: selected) == nil {
                            watchIssue = session.watchLater.error ?? "待播列表已变化，请重新打开详情。"
                        }
                    } catch { watchIssue = error.displayMessage }
                }
            }
        }
    }

    @ViewBuilder private var versions: some View {
        if let holdings, holdings.local && !files.isEmpty {
            TVHeading(title: "版本与文件", note: "\(files.count) 个版本")
            ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                if session.subtitleManagement,
                   let target = SubtitleTarget(film: film, file: file, season: season, episode: episode) {
                    Button {
                        nav.push(.subtitles(target, film.title, file.file ?? file.editionSummary))
                    } label: {
                        HStack(spacing: 20) {
                            VStack(alignment: .leading, spacing: 10) {
                                if matchingFile == index {
                                    Text("符合片库筛选").font(.system(size: 25)).foregroundStyle(Cinema.accent)
                                }
                                TVFileLabel(file: file)
                            }
                            Label("管理字幕", systemImage: "captions.bubble").fixedSize()
                        }.padding(30)
                    }.buttonStyle(TVButton(tile: true)).accessibilityIdentifier("detail.subtitles")
                } else { TVFileLabel(file: file) }
            }
        } else if !loading, let holdings, holdings.complete {
            Text(film.isTV && episode == nil ? "选择单集查看版本和字幕" : "尚未入库").foregroundStyle(Cinema.quiet)
        }
        if holdings?.complete == false { Text("片库信息不完整，请稍后重新核对。").foregroundStyle(Cinema.quiet) }
    }

    private func load(_ number: Int) async {
        error = nil
        loading = true
        defer { if !Task.isCancelled && season == number { loading = false } }
        async let info: Void = loadCatalog()
        if session.can("我的媒体库"), film.mediaID != nil || film.item_id?.filmText != nil {
            do {
                let current = try await session.api.holdings(film, season: number, metadata: true)
                guard !Task.isCancelled, season == number else { return }
                library = current
                librarySeason = number
                if artwork == nil { artwork = current.metadata?.backdrop }
                if session.canWatchLater, current.local { await session.watchLater.reload() }
            } catch {
                if !Task.isCancelled && season == number { self.error = error.displayMessage }
            }
        }
        await info
    }

    private func loadCatalog() async {
        guard remote == nil, session.can("探索") || session.can("资源搜索") else { return }
        let result = try? await session.api.catalog(film)
        guard !Task.isCancelled else { return }
        remote = result
        if artwork == nil { artwork = result?.backdrop }
    }

    private func find(_ subject: ResourceSearchSubject) async {
        let origin = nav.path.last?.id
        searchIssue = nil
        do {
            try await session.resourceSearches.submit(subject, film: film, backdrop: artwork, api: session.api)
            guard nav.path.last?.id == origin, !Task.isCancelled, !film.isTV || subject.season == season,
                  subject.episode == episode, let entry = session.resourceSearches.entry(for: subject) else { return }
            nav.push(.versions(entry))
        } catch { searchIssue = error.displayMessage }
    }
}
