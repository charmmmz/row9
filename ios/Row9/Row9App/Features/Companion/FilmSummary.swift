import SwiftUI

struct FilmSummary: View {
    let session: CompanionSession
    let film: CompanionFilm
    var originTaskID: Int?
    var detent: Binding<PresentationDetent>?
    var home: MediaDetailItem?
    var detail: HomeMediaDetail?
    var homeStatus: HomeDetailStatus?
    var legacyActions: HomeDetailActions?
    let close: () -> Void

    private enum Section: String {
        case overview = "概览", episodes = "季集", library = "版本与文件", activity = "任务记录"
    }
    private enum Anchor { case tabs }
    private struct LoadKey: Equatable {
        let season: Int
        let permissions: Set<String>?
        let legacy: Bool
    }
    @State private var section: Section = .overview
    @State private var holdingsSeason: Int?
    @State private var tabsPinned = false
    @State private var related: CompanionFilm?
    @State private var online: FilmCatalog?
    @State private var extraRatings: [HomeMediaRating] = []
    @State private var doubanRating: HomeMediaRating?
    @State private var scoreWidth: CGFloat = 0
    @State private var firstBackdrop: String?
    @State private var failedBackdrops = Set<String>()
    @State private var loadedLogo: (url: URL, image: UIImage)?
    @State private var failedLogos = Set<URL>()
    // Keep the series artwork while holdings are refreshed for another season.
    @State private var libraryLogo: String?
    @State private var checkedLibrary = false
    @State private var holdings: FilmHoldings?
    private var libraryInfo: FilmCatalog? {
        session.can("我的媒体库") ? holdings?.metadata : nil
    }
    private var info: FilmCatalog? {
        guard let libraryInfo else { return online }
        return online?.supplementingLibrary(libraryInfo) ?? libraryInfo
    }
    @State private var notice: WatchNotice?
    @Environment(\.dynamicTypeSize) private var typeSize
    private var target: WatchTarget? {
        session.canWatchLater ? WatchTarget(film: film, holdings: holdings) : nil
    }
    @State private var subscriptions: [FilmSubscription]?
    @State private var season: Int?
    @State private var selected: InboxItem?
    @State private var resources = false
    @State private var review: VersionEntry?
    @State private var searchError: String?
    @State private var episode: Int?
    @State private var version = 0
    @State private var pendingCancellation: FilmSubscription?
    @State private var configuringSubscription: SubscriptionRequest?
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var saving = false
    @State private var message: String?
    @State private var fetching = false
    @Environment(\.openURL) private var openURL
    // CompanionColumns keys the detail by film ID. Keep its first image source
    // even when online and library rows for this same film arrive separately.
    private var waitingForArtwork: Bool {
        !checkedLibrary && session.libraryMetadata && session.can("我的媒体库")
            && film.media_server == "jellyfin" && film.item_id != nil
    }

    private var backdrop: String? {
        guard !waitingForArtwork else { return nil }
        let primary = firstBackdrop ?? libraryInfo?.backdrop?.filmText ?? film.art
        return [primary, online?.backdrop, film.backdrop, home?.backdropPath]
            .compactMap { $0?.filmText }.first { !failedBackdrops.contains($0) }
    }

    private var logoURL: URL? {
        FilmCatalog.titleLogo(local: session.can("我的媒体库") ? libraryLogo : nil,
                              online: online?.logo, baseURL: session.api.baseURL, failed: failedLogos)
    }

    private func loadLogo(_ url: URL?) async {
        guard let url, loadedLogo?.url != url else { return }
        let data = try? await session.api.fetchAuthenticatedImage(from: url)
        guard !Task.isCancelled, url == logoURL else { return }
        guard let data, let image = UIImage(data: data), image.size.width > image.size.height else {
            failedLogos.insert(url)
            return
        }
        loadedLogo = (url, image)
    }

    private var number: Int { season ?? film.seasonNumber }
    private var subscription: FilmSubscription? {
        subscriptions?.first { !film.isTV || $0.number == number }
    }
    private var total: Int? { info?.seasons?.first { $0.number == number }?.total ?? subscription?.total }
    private var spec: String {
        if let holdings {
            guard holdings.local else { return "未入库" }
            return holdings.label(tv: film.isTV, season: number, total: total).filmText
                ?? (film.isTV && holdings.complete ? String(format: "S%02d · 暂无已收录剧集", number) : "已入库")
        }
        return film.ownedSpec.filmText ?? (film.local == true ? "已入库" : "暂时无法核对")
    }
    private var description: String {
        if let holdings {
            if !holdings.complete { return "未能获取完整版本信息" }
            if film.isTV, let total, (1...9999).contains(total) {
                let missing = (1...total).filter { holdings.episodes[String($0)] == nil }
                if missing.isEmpty { return "本季已收齐" }
                if missing.count <= 5 { return "还缺第 " + missing.map(String.init).joined(separator: "、") + " 集" }
                return "还缺 \(missing.count) 集"
            }
            if let first = holdings.versions.first {
                return filmLine(
                    first.codec, first.size, holdings.versions.count > 1 ? "\(holdings.versions.count) 个版本" : nil)
            }
        }
        return ""
    }
    private var episodeNumbers: [Int] {
        holdings?.episodes.keys.compactMap(Int.init).sorted() ?? []
    }
    private var currentEpisode: Int? { film.isTV ? episode ?? episodeNumbers.first : nil }
    private var currentFile: FilmHoldings.Version? {
        guard let holdings else { return nil }
        let files = currentEpisode.map { holdings.episodes[String($0)] ?? [] } ?? holdings.versions
        return files.indices.contains(version) ? files[version] : nil
    }
    private var playback: URL? {
        guard let value = currentFile?.url?.filmText ?? holdings?.url?.filmText ?? film.media_server_url,
            let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased())
        else { return nil }
        return url
    }

    private var runtime: String? {
        guard let minutes = info?.runtime_minutes, minutes > 0 else { return detail?.runtime }
        if minutes < 60 { return "\(minutes) 分钟" }
        let remainder = minutes % 60
        return "\(minutes / 60) 小时" + (remainder == 0 ? "" : " \(remainder) 分")
    }

    private var scores: FilmDetailScores {
        FilmDetailScores(film: film, home: home, vote: online?.vote, douban: doubanRating,
                         external: extraRatings, libraryRating: libraryInfo?.library_rating)
    }

    private func fetchScores(douban: Bool) async -> [HomeMediaRating] {
        struct Response: Decodable { let ratings: [HomeMediaRating] }
        guard let id = info?.imdb_id, id.wholeMatch(of: /tt[0-9]{7,12}/) != nil else { return [] }
        let data: Response? = try? await session.api.companion(
            "films/\(film.type)/ratings/\(id)", query: douban ? ["source": "douban"] : [:])
        return data?.ratings ?? []
    }

    var body: some View {
        Group {
            if let selected {
                TaskRecord(session: session, initial: selected, backTitle: "影片详情", parentFilm: film) {
                    self.selected = nil
                }
            } else {
                scrollingDetail
                    .background(Cinema.paper).foregroundStyle(Cinema.ink)
                    .onChange(of: home?.backdropPath, initial: true) { _, path in
                        if firstBackdrop == nil && !waitingForArtwork { firstBackdrop = film.art ?? path?.filmText }
                    }
                    .task(id: LoadKey(season: number, permissions: session.permissions, legacy: session.legacy)) { await load() }
                    .task(id: logoURL) { await loadLogo(logoURL) }
                    .task(id: info?.imdb_id) {
                        let values = await fetchScores(douban: false)
                        if !Task.isCancelled { extraRatings = values }
                    }
                    .task(id: info?.imdb_id) {
                        let values = await fetchScores(douban: true)
                        if !Task.isCancelled { doubanRating = values.first { $0.source == "douban" } }
                    }
            }
        }
        .sheet(item: $related) { MovieSheet(session: session, film: $0) }
        .onChange(of: target) { notice = nil }
        .fullScreenCover(isPresented: $resources) {
            ResourceWorkspace(session: session, film: film)
        }
        .fullScreenCover(item: $review) { entry in
            VersionFlow(session: session, entry: entry)
        }
        .alert("搜索未提交", isPresented: Binding(
            get: { searchError != nil }, set: { if !$0 { searchError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(searchError ?? "")
        }
        .alert("取消订阅？", isPresented: Binding(
            get: { pendingCancellation != nil },
            set: { if !$0 { pendingCancellation = nil } }
        ), presenting: pendingCancellation) { existing in
            Button("取消订阅", role: .destructive) { update(existing) }
            Button("保留订阅", role: .cancel) {}
        } message: { existing in
            Text("《\(film.title)》\(film.isTV ? "第 \(existing.number ?? number) 季" : "")")
        }
    }

    @ViewBuilder private var scrollingDetail: some View {
        let scroller = ScrollViewReader { scroll in
            GeometryReader { proxy in
                let wide = proxy.size.width >= 760 && !typeSize.isAccessibilitySize && detent?.wrappedValue != .medium
                ScrollView { content(scroll, sidebar: wide ? min(440, proxy.size.width * 0.4) : nil) }
            }
        }
        if detent != nil {
            // The sheet owns the downward pan gesture in both detents.
            scroller
        } else {
            scroller.refreshable {
                if session.canFavorite { await session.favorites.reload(session.api) }
                if target != nil { await session.watchLater.reload() }
                await load()
            }
        }
    }

    private func content(_ scroll: ScrollViewProxy, sidebar: CGFloat?) -> some View {
        // Preserve view identity, selection and disclosures as the window changes width.
        let layout = sidebar == nil
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        return layout {
            DetailCard(cover: cover, columnWidth: sidebar, close: detent == nil ? nil : close) {
                VStack(alignment: .leading, spacing: 0) {
                    if film.isTV, let seasons = info?.seasons, seasons.count > 1 {
                        Picker("季度", selection: Binding(get: { number }, set: { season = $0 })) {
                            ForEach(seasons, id: \.number) { Text("第 \($0.number) 季").tag($0.number) }
                        }
                        .disabled(saving)
                    }
                    if let legacyActions { legacyActions } else { actions }
                    if let message { Text(message).foregroundStyle(Cinema.accent).font(.footnote) }
                    if sidebar != nil || detent?.wrappedValue == .medium { ratings }
                    if let detent, detent.wrappedValue == .medium {
                        HStack(spacing: 0) {
                            if let url = home?.libraryURL, session.legacy || session.can("我的媒体库") {
                                Link(destination: url) {
                                    HStack(spacing: 5) {
                                        MediaServerBrandLabel(mediaServer: home?.libraryServer?.lowercased())
                                        Image(systemName: "arrow.up.right").accessibilityHidden(true)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                }
                                .accessibilityHint("在媒体服务器中打开")
                                Divider().frame(height: 18)
                            }
                            Button { detent.wrappedValue = .large } label: {
                                Label("完整详情", systemImage: "chevron.up")
                                    .frame(maxWidth: .infinity, minHeight: 46)
                            }
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Cinema.accent)
                        .overlay(alignment: .top) { Divider() }
                        .padding(.top, 12)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { scoreWidth = $0 }
                .padding(.top, 10)
            }
            if detent?.wrappedValue != .medium {
                sections(scroll, wide: sidebar != nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, sidebar == nil ? FilmBanner.inset : 26).padding(.top, 10)
            }
        }
        .padding(.bottom, 24)
    }

    private var cover: some View {
        let art = backdrop
        let poster = libraryInfo?.image ?? film.image?.filmText ?? online?.image ?? home?.posterPath
        return FilmBanner(
            api: session.api, image: waitingForArtwork ? nil : poster, backdrop: art,
            original: nil, title: libraryInfo == nil ? home?.title ?? film.title : info?.title ?? film.title,
            subtitle: filmLine((libraryInfo == nil ? nil : info?.year) ?? film.released ?? home?.year, runtime,
                               HomeDetailSubtitle.genres(info?.genres ?? detail?.genres)),
            kind: film.kind, onBackdropFailure: { if let art { failedBackdrops.insert(art) } },
            fallbackPoster: online?.image, titleLogo: loadedLogo?.url == logoURL ? loadedLogo?.image : nil)
    }

    @ViewBuilder private var ratings: some View {
        let badges = detent?.wrappedValue == .medium ? Array(scores.primary.prefix(4)) : scores.primary
        if !badges.isEmpty, scoreWidth > 0 {
            DetailRatings(badges: badges, width: scoreWidth, showAll: true).padding(.top, 16)
        }
        if let homeStatus, homeStatus.failed || badges.isEmpty { homeStatus }
    }

    private var available: [Section] {
        var result: [Section] = [.overview]
        if session.can("我的媒体库") {
            if film.isTV && (!episodeNumbers.isEmpty || total != nil) { result.append(.episodes) }
            result.append(.library)
        }
        if session.hasInbox && film.mediaID != nil { result.append(.activity) }
        return result
    }

    @ViewBuilder private func sections(_ scroll: ScrollViewProxy, wide: Bool) -> some View {
        let active = available.contains(section) ? section : .overview
        if available.count > 1 {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                SwiftUI.Section {
                    VStack(alignment: .leading, spacing: 0) { sectionContent(active, scroll: scroll, wide: wide) }
                } header: {
                    tabs(active) { target in
                        section = target
                        if tabsPinned { scroll.scrollTo(Anchor.tabs, anchor: .top) }
                    }
                }
            }
            .id(Anchor.tabs)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .scrollView(axis: .vertical)).minY <= 0
            } action: { tabsPinned = $0 }
        } else {
            sectionContent(active, scroll: scroll, wide: wide)
        }
    }

    private func tabs(_ active: Section, select: @escaping (Section) -> Void) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 24) {
                ForEach(available, id: \.self) { target in
                    Button { select(target) } label: {
                        Text(target.rawValue)
                            .font(.subheadline.weight(target == active ? .semibold : .regular))
                            .foregroundStyle(target == active ? Cinema.ink : Cinema.quiet)
                            .frame(minWidth: 44, minHeight: 50)
                            .overlay(alignment: .bottom) {
                                if target == active { Capsule().fill(Cinema.accent).frame(height: 2) }
                            }
                    }.buttonStyle(.plain).accessibilityAddTraits(target == active ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .background(alignment: .bottom) { Divider() }
        .background(Cinema.paper)
    }

    @ViewBuilder private func sectionContent(_ active: Section, scroll: ScrollViewProxy, wide: Bool) -> some View {
        switch active {
        case .overview:
            if !wide { ratings }
            if !film.isTV, session.can("我的媒体库"), let holdings, holdings.local, !holdings.versions.isEmpty {
                DetailSection("馆藏版本") {
                    FilmEditions(holdings: holdings, open: { index in
                        version = index
                        section = .library
                        if !wide { scroll.scrollTo(Anchor.tabs, anchor: .top) }
                    })
                }.padding(.top, 18)
            }
            FilmOverview(session: session, film: film, catalog: info, home: home, detail: libraryInfo == nil ? detail : nil,
                         additionalScores: scores.facts) { related = $0 }
            if !fetching && info == nil && film.catalogID != nil && home == nil && !session.legacy {
                Button("重新获取影片资料") { Task { await load() } }.padding(.vertical)
            }
        case .episodes:
            let count = max(min(total ?? 0, 9999), episodeNumbers.last ?? 0)
            if count > 0 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80))], spacing: 10) {
                    ForEach(1...count, id: \.self) { n in
                        let stored = !(holdings?.episodes[String(n)] ?? []).isEmpty
                        Button {
                            if currentEpisode != n { episode = n; version = 0 }
                            section = .library
                            scroll.scrollTo(Anchor.tabs, anchor: .top)
                        } label: {
                            Text("第 \(n) 集").font(.footnote.monospacedDigit())
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(stored ? Cinema.ink : Cinema.quiet)
                                .background(Cinema.surface, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .disabled(!stored)
                        .accessibilityValue(stored ? "已入库" : "暂无文件")
                    }
                }.padding(.vertical)
            }
        case .library: collection
        case .activity:
            if let mid = film.mediaID {
                let key = film.type + ":" + mid
                FilmTaskList(session: session, filmKey: key, originTaskID: originTaskID) { task in
                    if task.id == originTaskID { close() } else { selected = task }
                }
                .id(key)
            }
        }
    }

    private var collection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                if fetching && holdings == nil {
                    CinemaLoading("正在核对馆藏")
                } else if let holdings, holdings.local, !film.isTV, !holdings.versions.isEmpty {
                    Text("馆藏版本").font(Cinema.heading(22)).accessibilityAddTraits(.isHeader)
                } else {
                    Label(spec, systemImage: "books.vertical").font(.headline)
                }
                Spacer()
                if let playback {
                    Button {
                        openURL(playback)
                    } label: {
                        Label("打开", systemImage: "play.fill").font(.footnote).frame(minHeight: 44)
                    }
                }
            }
            if film.isTV, !description.isEmpty {
                Text(description).font(.caption).foregroundStyle(Cinema.quiet)
            }
            if let currentEpisode {
                Picker("已收录剧集", selection: Binding(get: { currentEpisode }, set: {
                    episode = $0
                    version = 0
                })) {
                    ForEach(episodeNumbers, id: \.self) { n in Text("第 \(n) 集").tag(n) }
                }
                .pickerStyle(.menu).tint(Cinema.accent).accessibilityLabel("已收录剧集")
            }
            if let holdings, let file = currentFile {
                FilmEditions(holdings: holdings, episode: currentEpisode, selection: $version)
                let target = SubtitleTarget(film: film, file: file, season: number, episode: currentEpisode)
                FileStreams(file: file, session: session, title: film.title, target: target) { target, listing in
                    self.holdings?.updateSubtitles(listing, for: target, season: number)
                }
                .id("\(number):\(currentEpisode ?? 0):\(file.item_id ?? ""):\(file.file_key?.filmText ?? String(version))")
                .padding(.top, 6)
            } else if !film.isTV, !description.isEmpty {
                Text(description).font(.caption).foregroundStyle(Cinema.quiet)
            }
        }.padding(.vertical, 15)
    }

    @ViewBuilder private var actions: some View {
        if let target {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 5))
            layout {
                resourceButtons
                WatchLaterButton(store: session.watchLater, target: target, season: number, notice: $notice)
                    .id(target)
                if session.canFavorite, film.favoriteKey != nil {
                    FavoriteHeart(session: session, film: film, stacked: true)
                }
            }
            .buttonStyle(.plain)
            .padding(.vertical, 6)
            WatchFeedback(store: session.watchLater, notice: $notice)
        } else {
            HStack(alignment: .top, spacing: FilmActionMetrics.spacing) {
                FilmActionBar { resourceButtons }
                if session.canFavorite, film.favoriteKey != nil {
                    FavoriteHeart(session: session, film: film)
                }
            }
        }
        if session.canFavorite, film.favoriteKey != nil {
            if let error = session.favorites.error {
                Text(error).font(.footnote).foregroundStyle(Cinema.accent)
            } else if session.favorites.entry(film)?.pending == true {
                Text("已收藏，入库后同步到 Jellyfin").font(.footnote).foregroundStyle(Cinema.quiet)
            }
        }
    }

    @ViewBuilder private var resourceButtons: some View {
        if session.can("资源搜索"), let mediaID = film.mediaID {
            searchButton(ResourceSearchSubject(type: film.type, mediaID: mediaID, season: film.isTV ? number : nil))
            if session.can("订阅管理") {
                Button {
                    if session.subscriptionSettings {
                        configuringSubscription = SubscriptionRequest(film: film, mediaID: mediaID, season: number)
                    } else if let subscription {
                        pendingCancellation = subscription
                    } else {
                        update(nil)
                    }
                } label: {
                    let symbol = subscription == nil ? "bell" : "bell.fill"
                    if target != nil {
                        FilmControlLabel(title: subscriptionTitle, symbol: symbol, selected: subscription != nil)
                    } else {
                        FilmActionLabel(title: subscriptionTitle, systemImage: symbol, selected: subscription != nil)
                    }
                }
                .disabled(subscriptions == nil || fetching || saving)
                .accessibilityAddTraits(subscription != nil ? .isSelected : [])
                .accessibilityIdentifier("detail.subscribe")
                .accessibilityHint(session.subscriptionSettings ? "打开订阅设置" :
                    subscription == nil ? (film.isTV ? "订阅第 \(number) 季" : "订阅这部电影") : "确认是否取消订阅")
                .popover(item: $configuringSubscription) { request in
                    SubscriptionEditor(session: session, request: request, wide: widthClass == .regular) {
                        configuringSubscription = nil
                        session.changed()
                        Task { await load() }
                    }
                }
            }
        } else if session.can("订阅管理"), film.mediaID != nil {
            subscriptionLine
        }
    }

    private func searchButton(_ subject: ResourceSearchSubject) -> some View {
        let searches = session.resourceSearches
        let submitted = searches.entry(for: subject)
        let submitting = searches.submitting.contains(subject)
        return Button {
            if !session.resourceReview {
                resources = true
            } else if let submitted {
                review = submitted
            } else {
                Task { [backdrop] in
                    do { try await searches.submit(subject, film: film, backdrop: backdrop, api: session.api) }
                    catch { searchError = error.localizedDescription }
                }
            }
        } label: {
            let title = submitting ? "提交中…" : submitted == nil ? "查找资源" : "查看结果"
            let symbol = submitted == nil ? "magnifyingglass" : "list.bullet"
            if target != nil {
                FilmControlLabel(title: title, symbol: symbol)
            } else {
                FilmActionLabel(title: title, systemImage: symbol, search: true)
            }
        }
        .disabled(submitting)
        .accessibilityIdentifier("detail.search")
        .accessibilityHint(submitted == nil ? "查找可用资源" : "已提交后台搜索，可在资源搜索历史查看")
    }

    private var subscriptionTitle: String {
        if saving { return "提交中…" }
        if subscriptions == nil { return fetching ? "查询中" : "待核对" }
        return subscription == nil ? "订阅" : "已订阅"
    }

    private var subscriptionLine: some View {
        let label = subscriptions != nil && subscription == nil ? "未订阅" : subscriptionTitle
        return Label(filmLine(label, film.isTV ? "第 \(number) 季" : nil),
                     systemImage: subscription == nil ? "bell" : "bell.fill")
            .font(.subheadline).foregroundStyle(subscription == nil ? Cinema.quiet : Cinema.ink)
            .frame(minHeight: 44)
    }

    private func update(_ existing: FilmSubscription?) {
        guard !saving, !fetching, subscriptions != nil, existing?.id == subscription?.id,
              let id = film.mediaID else { return }
        saving = true
        message = nil
        var body: [String: any Sendable] = [
            "id": id, "title": film.title, "type": film.type, "operation": existing == nil ? "add" : "remove",
        ]
        body["subscription"] = existing?.id
        if film.isTV {
            if let existing { body["season"] = existing.season } else { body["season"] = number }
        }
        Task {
            defer { saving = false }
            do {
                let _: CompanionReply = try await session.api.companion("films/subscription", body: body)
                session.changed()
                await load()
            } catch { message = error.localizedDescription }
        }
    }

    private func load() async {
        let requested = number
        if firstBackdrop == nil && !waitingForArtwork { firstBackdrop = film.art }
        fetching = true
        message = nil
        if holdingsSeason != requested || !session.can("我的媒体库") {
            episode = nil
            version = 0
            holdings = nil
            holdingsSeason = requested
        }
        defer { if !Task.isCancelled { fetching = false } }
        guard !session.legacy else { return }
        async let catalog = try? session.api.catalog(film)
        if session.can("我的媒体库"), film.mediaID != nil || film.item_id?.filmText != nil {
            let result = try? await session.api.holdings(film, season: requested, metadata: true)
            guard !Task.isCancelled else { return }
            checkedLibrary = true
            if let result {
                let selectedKey = currentFile?.file_key?.filmText
                if let episode, result.episodes[String(episode)] == nil { self.episode = nil }
                holdings = result
                libraryLogo = result.metadata?.logo
                if firstBackdrop == nil { firstBackdrop = result.metadata?.backdrop?.filmText }
                let files = currentEpisode.map { result.episodes[String($0)] ?? [] } ?? result.versions
                if let selectedKey {
                    version = files.firstIndex { $0.file_key == selectedKey } ?? 0
                } else if !files.indices.contains(version) { version = 0 }
            }
        }
        if let mid = film.mediaID {
            if session.can("订阅管理") {
                struct Subscriptions: Decodable { let items: [FilmSubscription] }
                let response: Subscriptions? = try? await session.api.companion(
                    "films/\(film.type)/\(mid)/subscriptions")
                guard !Task.isCancelled else { return }
                subscriptions = response?.items
            }
        }
        let data = await catalog
        if !Task.isCancelled, let data {
            online = data
            if firstBackdrop == nil { firstBackdrop = film.art ?? data.backdrop?.filmText }
        }
    }
}

struct FilmTaskList: View {
    let session: CompanionSession
    let filmKey: String
    let originTaskID: Int?
    let select: (InboxItem) -> Void

    @State private var page = FilmTaskPages()
    @State private var loading = true
    @State private var failed = false
    @State private var before: Int?
    @State private var historyLimit = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !page.tasks.isEmpty && !page.history.isEmpty {
                Text("我的动态").font(.headline).padding(.top, 16)
            }
            ForEach(page.tasks) { task in
                let isOrigin = task.id == originTaskID
                Button {
                    select(task)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                StageMark(state: task.state, progress: task.progress)
                                Text(task.statusTitle)
                            }.font(.subheadline).foregroundStyle(Cinema.quiet)
                            if let episode = task.episode?.filmText { Text(episode).font(.headline) }
                            if let formats = task.listFormats { FilmListFormats(formats: formats) }
                            Text(task.summary).font(.caption).foregroundStyle(Cinema.quiet)
                            Text(task.date, format: .dateTime.year().month().day().hour(.twoDigits(amPM: .omitted)).minute())
                                .font(.caption.monospacedDigit()).foregroundStyle(Cinema.quiet)
                        }
                        Spacer(minLength: 0)
                        Text(isOrigin ? "返回任务" : "查看任务")
                            .font(.footnote).foregroundStyle(Cinema.accent)
                        Image(systemName: isOrigin ? "chevron.left" : "chevron.right").font(.caption).foregroundStyle(
                            Cinema.accent)
                    }.padding(.vertical, 17).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("film.task.\(task.id)")
                Divider()
            }
            if loading {
                CinemaLoading(before == nil ? "正在核对任务" : "正在加载更多").padding(.vertical)
            } else if failed {
                Button("任务记录加载失败，重试") { Task { await load() } }
                    .frame(minHeight: 44)
            } else if let next = page.before {
                Button("更早的记录") { before = next }.frame(minHeight: 44)
            } else if page.tasks.isEmpty && page.history.isEmpty {
                Text("暂无任务记录").font(.callout).foregroundStyle(Cinema.quiet).padding(.vertical)
            }
            if !page.history.isEmpty {
                Text("历史记录").font(.headline).padding(.vertical, 16)
                ActivityTimeline(history: Array(page.history.prefix(historyLimit)))
                if historyLimit < page.history.count {
                    Button("更早的历史记录") { historyLimit += 30 }.frame(minHeight: 44)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: before) { await load() }
    }

    private func load() async {
        loading = true
        failed = false
        var query = ["film": filmKey]
        if let before { query["before"] = String(before) }
        else { query["history"] = "1" }
        do {
            let response: InboxPage = try await session.api.companion("activity", query: query)
            guard !Task.isCancelled else { return }
            page.receive(response, first: before == nil)
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
        loading = false
    }
}
