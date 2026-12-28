import SwiftUI

extension CompanionFilm {
    var tvHasEpisodeSource: Bool {
        isTV && (catalogID != nil || item_id?.filmText != nil || spec_episode != nil || subscriptions?.isEmpty == false)
    }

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
    var filenameLineLimit: Int? = 2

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
                Text(name).font(.system(size: 23)).foregroundStyle(Cinema.quiet).lineLimit(filenameLineLimit)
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
    @State private var lastAction: Control?
    @FocusState private var focused: Control?
    @Namespace private var tabIndicator
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expandedCast = false
    @State private var onlyMissing = false
    @State private var pickingVersion = false
    @State private var nearTop = true
    @State private var failedStills: Set<String> = []

    private enum Section: String, CaseIterable {
        case about, episodes, files, tasks

        var label: String {
            switch self {
            case .about: "概览"
            case .episodes: "选集"
            case .files: "版本与文件"
            case .tasks: "任务记录"
            }
        }
    }

    private enum Control: Hashable {
        case player, find, watch, favorite, currentTask, file(Int), subtitles(Int), tab(Section)
        case episode(Int)

        var isAction: Bool {
            switch self {
            case .player, .find, .watch, .favorite: true
            default: false
            }
        }
    }

    init(film: CompanionFilm, episode: Int?, filters: ShelfFilters?, origin: InboxItem? = nil) {
        self.film = film
        self.filters = filters
        self.origin = origin
        _season = State(initialValue: film.seasonNumber)
        let initial = episode ?? film.spec_episode
        _episode = State(initialValue: film.isTV ? initial.flatMap { (1...9999).contains($0) ? $0 : nil } : nil)
        _artwork = State(initialValue: film.art)
        _section = State(initialValue: film.tvHasEpisodeSource ? .episodes : (filters != nil ? .files : .about))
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
    private var viewedIndex: Int? {
        guard let selectedFile, files.count > 1, files.indices.contains(selectedFile) else { return nil }
        return selectedFile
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
    private var titleSource: TVTitleSource {
        TVTitleSource(film: film, canReadLibrary: session.can("我的媒体库"), legacy: session.legacy,
                      local: library?.metadata?.logo, online: remote?.logo,
                      loadingLibrary: hasLibrary && loading && library == nil, loadingCatalog: readingInfo)
    }

    private var hasLibrary: Bool {
        session.can("我的媒体库") && (film.mediaID != nil || film.item_id?.filmText != nil)
    }

    private var player: TVPlayerTarget? {
        guard session.can("我的媒体库"), let holdings else { return nil }
        var target = TVPlayerTarget(film: film, season: season, episode: episode, library: holdings)
        target?.onChange = { [season, episode] updated in
            guard self.season == season, self.episode == episode else { return }
            apply(updated, for: season)
        }
        return target
    }

    var body: some View {
        detail
            .task(id: season) {
                if holdings == nil && error == nil { await load(season) }
                else { loading = false }
            }
            .task(id: infoAttempt) { await loadCatalog() }
            .onAppear {
                if let returnTo {
                    if returnTo == .player && player == nil {
                        lastAction = nil
                        focused = .tab(section)
                    } else { focused = returnTo }
                    self.returnTo = nil
                }
            }
            .onChange(of: focused, navigate)
    }

    private var currentEpisode: FilmHoldings.EpisodeDetail? {
        guard let episode, !files.isEmpty else { return nil }
        return holdings?.episode_details?[String(episode)]
    }

    private var seriesDetails: String {
        guard film.isTV else { return "" }
        if let episode {
            let info = currentEpisode
            let duration = (viewedIndex ?? matchingFile ?? 0) == 0 ? info?.duration : nil
            let row = episodes.rows.first { $0.id == episode }
            let status = row.flatMap { row in
                row.file == nil || row.transfer != nil || info?.title?.filmText == nil
                    ? row.tvState(season: season, lastAired: catalog?.lastAired).status : nil
            }
            return filmLine(info?.title, duration, status)
        }
        let genres = catalog?.genres?.prefix(2).joined(separator: " / ")
        let count = catalog?.seasons?.filter { $0.number > 0 }.count ?? 0
        return filmLine(catalog?.year ?? film.released, genres, count > 0 ? "共 \(count) 季" : nil)
    }

    private var cover: some View {
        TVDetailCover(film: film, catalog: catalog, episodeLabel: episodeLabel, details: seriesDetails,
                      formats: formats, versionNumber: viewedIndex.map { $0 + 1 }, source: titleSource)
    }

    private var detail: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    cover
                        .id("detail.top")
                        .onGeometryChange(for: Bool.self) { frame in
                            frame.frame(in: .scrollView).maxY > frame.size.height / 2
                        } action: { nearTop = $0 }
                    if let note = film.tvCalendarNote(inLibrary: holdings?.local),
                       !film.isTV || (season == film.seasonNumber && episode == film.spec_episode) {
                        Text(note).font(.system(size: 26)).foregroundStyle(Cinema.accent)
                            .lineLimit(2).padding(.bottom, 18)
                    }
                    VStack(alignment: .leading, spacing: 12) { actions }
                    HStack(spacing: 36) {
                        sections
                        TVDetailRatings(film: film, catalog: catalog,
                                        server: holdings?.media_server ?? holdings?.server ?? film.media_server)
                            .frame(maxWidth: 815, alignment: .trailing)
                    }
                    .frame(minHeight: film.isTV ? 86 : 94)
                    .padding(.top, currentTask == nil ? (film.isTV ? 22 : 34) : 10)
                    .overlay(alignment: .bottom) { Rectangle().fill(Cinema.line).frame(height: 1) }
                    if !film.isTV {
                        TVMovieReleases(film: film, inLibrary: holdings?.local, visible: section == .about)
                    }
                    sectionContents.padding(.vertical, film.isTV ? 24 : 28)
                }
                .padding(.horizontal, 24)
            }
            .scrollIndicators(.hidden)
            .onChange(of: onlyMissing) {
                guard !onlyMissing, let episode, section == .episodes else { return }
                proxy.scrollTo(Control.episode(episode), anchor: .center)
                focused = .episode(episode)
            }
            .onChange(of: focused) { previous, next in
                if next?.isAction == true && previous?.isAction != true {
                    proxy.scrollTo("detail.top", anchor: .top)
                }
            }
        }
        .background {
            ZStack {
                Color(white: 0.04)
                if let path = backdrop {
                    TVSpotlightBackdrop(path: path)
                        .opacity(nearTop ? 1 : 0.12)
                        .animation(TVMotion.change(reduced), value: nearTop)
                }
            }.ignoresSafeArea()
        }
    }

    private var backdrop: String? {
        if let still = currentEpisode?.imagePath, !failedStills.contains(still) { return still }
        return artwork ?? catalog?.backdrop ?? film.image ?? catalog?.image
    }

    private var sectionContents: some View {
        VStack(alignment: .leading, spacing: 21) {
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
                               expandedCast: $expandedCast)
            case .episodes:
                episodeControls
            case .files:
                versions
            case .tasks:
                TVFilmTasks(film: film, origin: origin, season: season, episode: episode)
            }
        }
    }

    // The task link is narrower than the action bar. Keep it in the path even
    // under the rightmost buttons, and remember which action led here.
    private func navigate(from previous: Control?, to next: Control?) {
        guard let next else { return }
        if previous?.isAction == true && !next.isAction {
            lastAction = previous
            if currentTask != nil {
                if next != .currentTask { focused = .currentTask }
                return
            }
        }
        if case .tab = previous {
            if next.isAction { focused = currentTask == nil ? lastAction ?? next : .currentTask }
            return
        }
        if previous == .currentTask, next.isAction, let lastAction, next != lastAction {
            focused = lastAction
        }
        if case .tab(let page) = next, page != section { focused = .tab(section) }
    }

    private var sections: some View {
        let editions = TVEditionSummary(files: files)
        return HStack(spacing: 21) {
            ForEach(Section.allCases, id: \.self) { page in
                if page == .about || (page == .episodes && film.tvHasEpisodeSource) || (page == .files && hasLibrary)
                    || (page == .tasks && TVFilmTasks.supports(film, session: session)) {
                    Button {
                        section = page
                    } label: {
                        Group {
                            if page == .files, let editions {
                                ViewThatFits(in: .horizontal) {
                                    Text(editions.title).fixedSize()
                                    Text(editions.count)
                                }
                                .accessibilityLabel(filmLine(page.label, editions.title))
                            } else {
                                Text(page.label)
                            }
                        }
                        .lineLimit(1)
                        .font(.system(size: 29, weight: page == section ? .semibold : .regular))
                        .opacity(page == section || focused == .tab(page) ? 1 : 0.74)
                        .padding(.horizontal, 19)
                        .frame(height: 60)
                    }
                    .buttonStyle(TVDetailLink())
                    .accessibilityAddTraits(page == section ? .isSelected : [])
                    .padding(.bottom, 14)
                    .overlay(alignment: .bottom) {
                        if page == section {
                            Capsule().fill(Cinema.accent).frame(height: 4).padding(.horizontal, 15)
                                .matchedGeometryEffect(id: "selection", in: tabIndicator)
                                .transition(.identity)
                        }
                    }
                    .focused($focused, equals: .tab(page))
                    .accessibilityIdentifier("detail.tab." + page.rawValue)
                }
            }
            Spacer(minLength: 0)
        }
        .focusSection()
        .animation(TVMotion.change(reduced), value: section)
    }

    private var episodeLabel: String? {
        guard film.isTV, let episode else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    private func choose(_ number: Int, episode next: Int?) {
        guard season != number || episode != next else { return }
        if season != number {
            error = nil
            loading = true
            onlyMissing = false
            failedStills.removeAll()
        }
        season = number
        episode = next
        selectedFile = nil
        searchIssue = nil
        watchIssue = nil
    }

    private var episodeControls: some View {
        let list = episodes
        let canFilter = holdings?.complete == true && !list.gaps.isEmpty
        let filtering = canFilter && onlyMissing
        let rows = list.visible(onlyMissing: filtering)
        let wide = !filtering && list.hasStills(in: holdings, excluding: failedStills)
        return VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 22) {
                Menu {
                    ForEach(seasons, id: \.self) { n in
                        Button("第 \(n) 季") { if season != n { choose(n, episode: nil) } }
                    }
                } label: {
                    HStack(spacing: 12) {
                        Text("第 \(season) 季").font(Cinema.heading(36))
                        Image(systemName: "chevron.down").font(.system(size: 22, weight: .semibold))
                    }
                    // Match the adjacent buttons so Down goes to the episodes after switching seasons.
                    .padding(.horizontal, 15).frame(height: 68)
                }
                .buttonStyle(TVDetailLink())
                .accessibilityLabel("第 \(season) 季")
                .accessibilityIdentifier("episode.picker")
                Button("整季") { choose(season, episode: nil) }
                    .buttonStyle(TVButton(selected: episode == nil))
                    .accessibilityIdentifier("episode.season")
                if canFilter {
                    Button(onlyMissing ? "显示全部" : "只看缺集") { onlyMissing.toggle() }
                        .buttonStyle(TVButton(selected: onlyMissing))
                        .accessibilityIdentifier("episode.missing")
                }
                Spacer()
                Text(filtering ? "缺 \(list.gaps.count) 集" : list.tvSummary)
                    .font(.system(size: 26)).foregroundStyle(Cinema.quiet).lineLimit(1).minimumScaleFactor(0.8)
            }.focusSection()
            Group {
                if wide {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 25) {
                                ForEach(rows) { row in
                                    episodeButton(row, wide: true)
                                        .containerRelativeFrame(.horizontal) { width, _ in
                                            // Expose the next card at the edge only when there is more to browse.
                                            let peek: CGFloat = rows.count > 5 ? 34 : 0
                                            return (width - 4 * 25 - peek) / 5
                                        }
                                        .id(Control.episode(row.id))
                                }
                            }.padding(.vertical, 10)
                        }
                        .scrollClipDisabled().scrollIndicators(.hidden)
                        .onAppear {
                            if let episode { proxy.scrollTo(Control.episode(episode), anchor: .center) }
                        }
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: 7), spacing: 16) {
                        ForEach(rows) { row in
                            episodeButton(row, wide: false).id(Control.episode(row.id))
                        }
                    }.padding(.top, 12)
                }
            }
            .focusSection()
            .confirmationDialog("选择版本", isPresented: $pickingVersion) {
                if let episode {
                    ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                        Button(filmLine("版本 \(index + 1)", file.cut?.label, file.spec, file.size)) {
                            inspect(index, from: .episode(episode))
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
            if list.rows.isEmpty && !loading && error == nil {
                Text(searchSubject == nil ? "暂无单集资料" : "暂无单集资料，可以按整季查找资源。")
                    .foregroundStyle(Cinema.quiet)
            }
        }
    }

    private func episodeButton(_ row: FilmEpisodes.Row, wide: Bool) -> some View {
        let info = row.file == nil ? nil : holdings?.episode_details?[String(row.id)]
        let image = info?.imagePath.flatMap { failedStills.contains($0) ? nil : $0 }
        let selected = episode == row.id
        let state = row.tvState(season: season, lastAired: catalog?.lastAired)
        let subject = selected && !loading && files.isEmpty && row.transfer == nil && !state.upcoming ? searchSubject : nil
        let pending = subject.map { session.resourceSearches.submitting.contains($0) } ?? false
        let action = selected && !files.isEmpty ? "看文件" : subject != nil ? (pending ? "查找中…" : "查找本集") : nil
        return Button {
            if !selected {
                choose(season, episode: row.id)
            } else if files.count > 1 {
                pickingVersion = true
            } else if !files.isEmpty {
                inspect(0, from: .episode(row.id))
            } else if let subject, !pending {
                Task { await find(subject, from: .episode(row.id)) }
            }
        } label: {
            TVEpisodeCard(number: row.id, title: row.transfer == nil ? info?.title?.filmText : nil,
                          status: state.status, duration: info?.duration, still: image,
                          wide: wide, selected: selected, action: action) { path in
                failedStills.insert(path)
            }
        }
        .buttonStyle(TVButton(selected: selected, tile: true))
        .focused($focused, equals: .episode(row.id))
        .accessibilityLabel(filmLine("第 \(row.id) 集", info?.title, info?.duration, state.status, action))
        .accessibilityIdentifier("episode.\(row.id)")
    }

    @ViewBuilder private var actions: some View {
        let watch = session.canWatchLater && WatchTarget(film: film, holdings: holdings) != nil
        if player != nil || searchSubject != nil || canFavorite || watch { actionStrip }
        if let searchIssue { Text(searchIssue).foregroundStyle(Cinema.accent) }
        if let watchIssue { Text(watchIssue).foregroundStyle(Cinema.accent) }
        if canFavorite, let issue = session.favorites.error {
            Text(issue).foregroundStyle(Cinema.accent)
        }
        if let item = currentTask {
            let returning = origin?.id == item.id
            Button {
                if returning { dismiss() }
                else { nav.push(.activity(item.id)) }
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: item.watchable == true ? "checkmark.circle" : "arrow.down.circle")
                    Text(returning ? "返回任务" : "当前任务")
                    Text(filmLine(item.statusTitle, item.progress.map { "\(Int($0))%" }))
                        .monospacedDigit().opacity(0.78)
                    Image(systemName: "chevron.right").font(.system(size: 21, weight: .semibold))
                }
                .font(.system(size: 26, weight: .medium))
                .padding(.horizontal, 19).frame(height: 58)
            }
            .buttonStyle(TVDetailLink())
            .focused($focused, equals: .currentTask)
            .accessibilityIdentifier("detail.currentTask")
        }
    }

    private var currentTask: InboxItem? {
        section == .tasks ? nil : activity.task(for: film, season: season, episode: episode, origin: origin)
    }

    private var canFavorite: Bool { session.canFavorite && film.favoriteKey != nil }

    private var searchSubject: ResourceSearchSubject? {
        guard session.resourceReview, session.can("资源搜索"), let id = film.mediaID else { return nil }
        return ResourceSearchSubject(type: film.type, mediaID: id, season: film.isTV ? season : nil,
                                     episode: film.isTV ? episode : nil)
    }

    private var actionStrip: some View {
        HStack(spacing: 18) {
            if let player {
                Button(player.actionTitle, systemImage: "play.rectangle") {
                    returnTo = .player
                    nav.push(.player(player))
                }
                .focused($focused, equals: .player)
                .accessibilityLabel(player.actionTitle)
                .accessibilityIdentifier("detail.player")
            }
            if let subject = searchSubject {
                let pending = session.resourceSearches.submitting.contains(subject)
                Button(pending ? "正在查找…" : (episode == nil ? "查找资源" : "查找本集"), systemImage: "magnifyingglass") {
                    guard !pending else { return }
                    Task { await find(subject) }
                }.focused($focused, equals: .find).accessibilityIdentifier("detail.find")
            }
            TVWatchLater(film: film, holdings: holdings, season: season, episode: episode, issue: $watchIssue)
                .focused($focused, equals: .watch)
            if canFavorite {
                favorite.focused($focused, equals: .favorite)
            }
        }
        .buttonStyle(TVDetailAction(inline: true))
        .focusSection()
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
        .buttonStyle(TVDetailAction(selected: selected && !retry, inline: true))
        .accessibilityIdentifier("detail.favorite")
        .disabled(!retry && !store.ready)
        .task {
            if !store.ready && !store.loading && !store.saving && !retry { await store.reload(session.api) }
        }
    }

    private var updateSubtitles: TVRoute.SubtitleUpdate {
        { [library = $library, librarySeason = $librarySeason] target, listing in
            guard let season = librarySeason.wrappedValue else { return }
            library.wrappedValue?.updateSubtitles(listing, for: target, season: season)
        }
    }

    private func inspect(_ index: Int, from control: Control) {
        guard files.indices.contains(index) else { return }
        selectedFile = index
        returnTo = control
        nav.push(.file(film, files[index], season, episode, backdrop: backdrop, updateSubtitles))
    }

    @ViewBuilder private var versions: some View {
        if film.isTV && episode == nil {
            Button("选择单集查看版本和字幕", systemImage: "rectangle.stack") {
                section = .episodes
                focused = .tab(.episodes)
            }.buttonStyle(TVButton())
        } else if let holdings, holdings.local && !files.isEmpty {
            ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                let viewed = viewedIndex == index
                HStack(spacing: 19) {
                    Button {
                        inspect(index, from: .file(index))
                    } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("版本 \(index + 1)").font(.system(size: 25, weight: .medium))
                                if viewed {
                                    Label("当前查看", systemImage: "checkmark.circle.fill")
                                        .labelStyle(.titleAndIcon)
                                        .font(.system(size: 24, weight: .semibold))
                                        .foregroundStyle(Cinema.accent)
                                }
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
                    .accessibilityAddTraits(viewed ? .isSelected : [])
                    .accessibilityIdentifier("detail.file.\(index)")
                    if session.subtitleManagement,
                       let target = SubtitleTarget(film: film, file: file, season: season, episode: episode) {
                        Button("管理字幕", systemImage: "captions.bubble") {
                            selectedFile = index
                            returnTo = .subtitles(index)
                            nav.push(.subtitles(target, film.title, file.file?.filmText ?? file.editionSummary,
                                                backdrop: backdrop, updateSubtitles))
                        }
                        .buttonStyle(TVDetailAction())
                        .frame(width: 156)
                        .background(Cinema.surface, in: .rect(cornerRadius: 20))
                        .focused($focused, equals: .subtitles(index))
                        .accessibilityIdentifier(index == 0 ? "detail.subtitles" : "detail.subtitles.\(index)")
                    }
                }.focusSection()
            }
        } else if !loading, let holdings, !holdings.local || holdings.complete {
            Text(holdings.local ? "暂无可查看的文件" : "尚未入库").foregroundStyle(Cinema.quiet)
        }
        if let holdings, holdings.local && !holdings.complete {
            if loading {
                CinemaLoading("正在核对片库")
            } else if error == nil {
                TVMessage(text: "片库信息不完整，请稍后重新核对。", action: "重新核对") {
                    Task { await load(season) }
                }
            }
        }
    }

    private func apply(_ current: FilmHoldings, for number: Int) {
        // A refresh can reorder versions. Only keep a selection we can match to the same file.
        let previous = selectedFile.flatMap { index -> LibraryVersionTarget? in
            guard files.indices.contains(index) else { return nil }
            return LibraryVersionTarget(film: film, file: files[index], season: number, episode: episode)
        }
        selectedFile = previous.flatMap { current.files(episode: episode).firstIndex(where: $0.matches) }
        library = current
        librarySeason = number
        if artwork == nil { artwork = current.metadata?.backdrop }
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
                apply(current, for: number)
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

    private func find(_ subject: ResourceSearchSubject, from control: Control = .find) async {
        let origin = nav.path.last?.id
        searchIssue = nil
        do {
            try await session.resourceSearches.submit(subject, film: film, backdrop: artwork, api: session.api)
            guard nav.path.last?.id == origin, !Task.isCancelled, !film.isTV || subject.season == season,
                  subject.episode == episode, let entry = session.resourceSearches.entry(for: subject) else { return }
            if case .episode = control, section != .episodes { return }
            returnTo = control
            nav.push(.versions(entry))
        } catch {
            guard nav.path.last?.id == origin, !Task.isCancelled, !film.isTV || subject.season == season,
                  subject.episode == episode else { return }
            searchIssue = error.displayMessage
        }
    }
}
