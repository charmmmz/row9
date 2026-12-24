import SwiftUI

extension CompanionFilm {
    func logoKey(library: Bool, legacy: Bool) -> String {
        "\(type):\(catalogID ?? id):\(item_id ?? ""):\(library):\(legacy)"
    }
}

struct FilmLogoTarget: Hashable, Sendable {
    let key: String
    let kind, mid, item: String
    var fields: [String] { [kind, mid, item] }
    let library: Bool

    init?(_ film: CompanionFilm, library: Bool) {
        let mid = film.mediaID ?? ""
        let item = film.item_id ?? ""
        guard !mid.isEmpty || !item.isEmpty,
              mid.isEmpty || mid.wholeMatch(of: /[1-9][0-9]{0,15}/) != nil,
              item.isEmpty || item.wholeMatch(of: /[A-Za-z0-9-]{1,128}/) != nil else { return nil }
        self.library = library
        key = film.logoKey(library: library, legacy: false)
        kind = film.type
        self.mid = mid
        self.item = item
    }

    func url(_ path: String, baseURL: URL) -> URL? {
        guard let url = FilmCatalog.titleLogo(local: library ? path : nil, online: path,
                                              baseURL: baseURL, failed: []),
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        if path.hasPrefix("/mediaserver/") {
            guard query.contains(where: { $0.name == "tag" && $0.value?.isEmpty == false }),
                  item.isEmpty || query.contains(URLQueryItem(name: "item_id", value: item))
            else { return nil }
        } else {
            guard query.contains(URLQueryItem(name: "kind", value: kind)),
                  query.contains(URLQueryItem(name: "id", value: mid)) else { return nil }
        }
        return url
    }
}

// One cache per signed-in CompanionSession. Hold decoded images by work and
// selected library copy, and coalesce concurrent reads of the same artwork.
@MainActor
final class FilmLogoCache {
    private final class Entry {
        let url: URL
        let image: UIImage
        let expires = ContinuousClock.now + .seconds(300)
        init(url: URL, image: UIImage) { self.url = url; self.image = image }
    }
    private let images = NSCache<NSString, Entry>()
    private var pending: [String: (url: URL, task: Task<UIImage?, Never>)] = [:]

    init() {
        images.countLimit = 32
        images.totalCostLimit = 16 * 1024 * 1024
    }

    func cached(_ key: String, url: URL? = nil) -> UIImage? {
        guard let entry = images.object(forKey: key as NSString), entry.expires > .now,
              url == nil || url == entry.url else { return nil }
        return entry.image
    }

    func forget(_ key: String) {
        images.removeObject(forKey: key as NSString)
        pending[key] = nil
    }

    func preload(_ targets: [FilmLogoTarget], using api: NastoolAPIClient) async {
        struct Batch: Decodable { let logos: [String?] }
        var seen = Set<String>()
        let items = targets.prefix(16).filter {
            seen.insert($0.key).inserted && cached($0.key) == nil && pending[$0.key] == nil
        }
        guard !items.isEmpty, !Task.isCancelled,
              let batch: Batch = try? await api.companion("discover/logos", body: ["items": items.map(\.fields)]),
              batch.logos.count == items.count else { return }
        let jobs = zip(items, batch.logos).compactMap { item, path -> (String, URL)? in
            guard let path, let url = item.url(path, baseURL: api.baseURL) else { return nil }
            return (item.key, url)
        }
        for index in stride(from: 0, to: jobs.count, by: 2) {
            guard !Task.isCancelled else { return }
            let first = jobs[index]
            async let left = load(first.1, for: first.0, using: api, background: true)
            if index + 1 < jobs.count {
                let second = jobs[index + 1]
                _ = await load(second.1, for: second.0, using: api, background: true)
            }
            _ = await left
        }
    }

    func pendingImage(_ key: String) async -> UIImage? {
        if let image = cached(key) { return image }
        guard let active = pending[key] else { return nil }
        let image = await active.task.value
        return pending[key]?.task == active.task ? image : cached(key)
    }

    func taskLogo(_ target: FilmLogoTarget, using api: NastoolAPIClient) async -> UIImage? {
        struct Artwork: Decodable { let logo: String? }
        struct Library: Decodable { let metadata: Artwork? }
        let kind = target.kind, mid = target.mid
        guard !mid.isEmpty, kind == "MOV" || kind == "TV" else { return nil }
        if let image = await pendingImage(target.key) { return image }
        guard !Task.isCancelled else { return nil }
        let base = "films/\(kind)/\(mid)"
        if target.library {
            var query = ["metadata": "1", "fields": "logo"]
            query["item"] = target.item.filmText
            let result: Library? = try? await api.companion(base + "/library", query: query)
            if !Task.isCancelled, let path = result?.metadata?.logo, path.hasPrefix("/mediaserver/"),
               let url = target.url(path, baseURL: api.baseURL),
               let image = await load(url, for: target.key, using: api) { return image }
        }
        guard !Task.isCancelled else { return nil }
        let result: Artwork? = try? await api.companion(base + "/info", query: ["fields": "logo"])
        guard !Task.isCancelled, let path = result?.logo, path.hasPrefix("/tmdb/"),
              let url = target.url(path, baseURL: api.baseURL) else { return nil }
        return await load(url, for: target.key, using: api)
    }

    func load(_ url: URL, for key: String, using api: NastoolAPIClient, background: Bool = false) async -> UIImage? {
        if background && (Task.isCancelled || cached(key) != nil || pending[key] != nil) { return nil }
        if let image = cached(key, url: url) { return image }
        if let active = pending[key], active.url == url { return await active.task.value }
        let request = background ? url.appending(queryItems: [URLQueryItem(name: "preload", value: "1")]) : url
        let task = Task<UIImage?, Never>(priority: background ? .utility : .userInitiated) {
            guard let data = try? await api.fetchAuthenticatedImage(from: request),
                  let image = UIImage(data: data), image.size.width > image.size.height else { return nil }
            return await image.byPreparingForDisplay() ?? image
        }
        pending[key] = (url, task)
        let image = await task.value
        // A dismissed sheet can warm the next visit. An obsolete tag cannot.
        guard pending[key]?.task == task else { return image }
        forget(key)
        if let image {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            images.setObject(Entry(url: url, image: image), forKey: key as NSString, cost: cost)
        }
        return image
    }
}

// Opening the sheet starts a single budget, including all fallback requests.
// The displayed choice stays fixed across tab, season and width changes.
struct FilmLogoChoice {
    let key: String
    let deadline: ContinuousClock.Instant
    private(set) var image: UIImage?
    private(set) var ready: Bool

    init(key: String, cached: UIImage?, now: ContinuousClock.Instant = .now) {
        self.key = key
        deadline = now + .milliseconds(800)
        image = cached
        ready = cached != nil
    }

    mutating func finish(_ result: UIImage?, now: ContinuousClock.Instant = .now) {
        guard !ready else { return }
        image = now < deadline ? result : nil
        ready = true
    }
}

struct FilmSummary: View {
    let session: CompanionSession
    let film: CompanionFilm
    var originTaskID: Int?
    var detent: Binding<PresentationDetent>?
    var home: MediaDetailItem?
    var detail: HomeMediaDetail?
    var homeStatus: HomeDetailStatus?
    var legacyActions: HomeDetailActions?
    var shelfFilters: ShelfFilters?
    let close: () -> Void

    private enum Section: String {
        case overview = "概览", episodes = "季集", library = "版本与文件", activity = "任务记录"
    }
    private enum Anchor { case tabs }
    private struct LogoRequest: Equatable {
        let key: String?
        let url: URL?
        let pending: Bool
    }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var logo: FilmLogoChoice?
    @State private var checkedCatalog = false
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
    @State private var version: Int? = 0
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

    private var logoKey: String {
        film.logoKey(library: session.can("我的媒体库"), legacy: session.legacy)
    }

    private var displayedLogo: UIImage? {
        logo?.key == logoKey ? logo?.image : session.filmLogos.cached(logoKey)
    }

    private var checkingLibraryLogo: Bool {
        !checkedLibrary && !session.legacy && session.can("我的媒体库")
            && (film.mediaID != nil || film.item_id?.filmText != nil)
    }

    private var logoURL: URL? {
        guard let logo, logo.key == logoKey, !session.legacy else { return nil }
        return FilmCatalog.titleLogo(local: session.can("我的媒体库") ? libraryLogo : nil,
                                     online: checkingLibraryLogo ? nil : online?.logo,
                                     baseURL: session.api.baseURL, failed: failedLogos)
    }

    private var logoPending: Bool {
        checkingLibraryLogo || (!session.legacy && !checkedCatalog && film.catalogID != nil)
    }

    private var logoRequest: LogoRequest {
        let url = logoURL
        return LogoRequest(key: logo?.key, url: url, pending: url == nil && logoPending)
    }

    private func startTitle() async {
        if logo?.key != logoKey {
            failedLogos.removeAll()
            logo = FilmLogoChoice(key: logoKey, cached: session.filmLogos.cached(logoKey))
        }
        guard let current = logo, !current.ready else { return }
        do { try await Task.sleep(until: current.deadline, clock: .continuous) } catch { return }
        if current.key == logoKey { logo?.finish(nil) }
    }

    private func loadLogo() async {
        guard let current = logo, current.key == logoKey else { return }
        guard let url = logoURL else {
            if logoPending {
                if !current.ready, let image = await session.filmLogos.pendingImage(current.key),
                   !Task.isCancelled, current.key == logoKey {
                    logo?.finish(image)
                }
            } else {
                session.filmLogos.forget(current.key)
                logo?.finish(nil)
            }
            return
        }
        let image = await session.filmLogos.load(url, for: current.key, using: session.api)
        guard !Task.isCancelled, current.key == logoKey, url == logoURL else { return }
        guard let image else {
            failedLogos.insert(url)
            return
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { logo?.finish(image) }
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
    private var currentEpisode: Int? {
        guard film.isTV else { return nil }
        return episode ?? (shelfFilters == nil ? episodeNumbers.first : nil)
    }

    private func selectEpisode(_ number: Int) {
        guard number != currentEpisode, let holdings else { return }
        episode = number
        if let shelfFilters {
            version = shelfFilters.selection(in: holdings, film: film, season: self.number, episode: number)
        } else {
            version = 0
        }
    }

    private var currentFile: FilmHoldings.Version? {
        guard let holdings, let version else { return nil }
        let files = holdings.files(episode: currentEpisode)
        return files.indices.contains(version) ? files[version] : nil
    }
    private var playback: URL? {
        guard session.legacy || session.can("我的媒体库"),
            shelfFilters == nil || currentFile?.url?.filmText != nil,
            let value = currentFile?.url?.filmText ?? holdings?.url?.filmText ?? film.media_server_url ?? home?.libraryURL?.absoluteString,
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
                    .task(id: logoKey) { await startTitle() }
                    .task(id: logoRequest) { await loadLogo() }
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
                    if let note = film.calendarNote, !film.isTV || number == film.specSeason {
                        Label(note, systemImage: "calendar")
                            .font(.subheadline).foregroundStyle(Cinema.quiet).padding(.vertical, 10)
                    }
                    if typeSize.isAccessibilitySize { actions }
                    if film.isTV, let seasons = info?.seasons, seasons.count > 1 {
                        Picker("季度", selection: Binding(get: { number }, set: { season = $0 })) {
                            ForEach(seasons, id: \.number) { Text("第 \($0.number) 季").tag($0.number) }
                        }
                        .disabled(saving)
                    }
                    feedback
                    if let message { Text(message).foregroundStyle(Cinema.accent).font(.footnote) }
                    if sidebar != nil || detent?.wrappedValue == .medium { ratings }
                    if let detent, detent.wrappedValue == .medium {
                        Button { detent.wrappedValue = .large } label: {
                            Label("完整详情", systemImage: "chevron.up")
                                .frame(maxWidth: .infinity, minHeight: 46)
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
        let genres = (info?.genres ?? detail?.genres ?? []).compactMap(\.filmText).prefix(2)
        return FilmDetailCover(
            api: session.api, image: waitingForArtwork ? nil : poster, backdrop: art,
            title: libraryInfo == nil ? home?.title ?? film.title : info?.title ?? film.title,
            kind: film.kind, year: info?.year?.filmText ?? film.released ?? home?.year,
            genres: genres.joined(separator: " / "), runtime: runtime,
            titleLogo: displayedLogo,
            waitingForLogo: !session.legacy && displayedLogo == nil && (logo?.key != logoKey || logo?.ready != true),
            fallbackPoster: online?.image, onBackdropFailure: { if let art { failedBackdrops.insert(art) } })
            .overlay(alignment: .bottom) {
                if !typeSize.isAccessibilitySize {
                    actions
                        .padding(.horizontal, FilmBanner.inset)
                        .padding(.bottom, 6)
                        .frame(height: StillLayout.detailBarHeight)
                }
            }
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
                            selectEpisode(n)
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
            if let holdings, holdings.local, !film.isTV, !holdings.versions.isEmpty {
                movieHeader(holdings)
            } else {
                HStack {
                    if fetching && holdings == nil {
                        CinemaLoading("正在核对馆藏")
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
            }
            if film.isTV, !description.isEmpty {
                Text(description).font(.caption).foregroundStyle(Cinema.quiet)
            }
            if film.isTV, !episodeNumbers.isEmpty {
                Picker("已收录剧集", selection: Binding(get: { currentEpisode }, set: {
                    if let number = $0 { selectEpisode(number) }
                })) {
                    if currentEpisode == nil { Text("请选择分集").tag(nil as Int?) }
                    ForEach(episodeNumbers, id: \.self) { n in Text("第 \(n) 集").tag(Optional(n)) }
                }
                .pickerStyle(.menu).tint(Cinema.accent).accessibilityLabel("已收录剧集")
            }
            if let holdings, let file = currentFile, let selection = Binding($version) {
                FilmEditions(holdings: holdings, episode: currentEpisode, selection: selection, filters: shelfFilters)
                let target = SubtitleTarget(film: film, file: file, season: number, episode: currentEpisode)
                FileStreams(file: file, movie: !film.isTV, session: session, title: film.title, target: target) { target, listing in
                    self.holdings?.updateSubtitles(listing, for: target, season: number)
                }
                .id("\(number):\(currentEpisode ?? 0):\(file.item_id ?? ""):\(file.file_key?.filmText ?? String(selection.wrappedValue))")
                .padding(.top, 6)
            } else if shelfFilters != nil, holdings == nil, !fetching, checkedLibrary {
                Button("重新核对馆藏") { Task { await load() } }
            } else if let shelfFilters, let holdings, holdings.local {
                if film.isTV && currentEpisode == nil {
                    Text(episodeNumbers.isEmpty ? "本季暂无可选分集" : "未能定位筛选结果中的分集，请重新选择。")
                        .font(.subheadline).foregroundStyle(Cinema.quiet)
                } else {
                    let files = holdings.files(episode: currentEpisode)
                    Text(files.filter(shelfFilters.matches).count > 1
                         ? "多个版本符合筛选，请选择要管理字幕的文件。"
                         : "未能确认匹配的版本，请核对文件。")
                        .font(.subheadline).foregroundStyle(Cinema.quiet)
                    FilmEditions(holdings: holdings, episode: currentEpisode, filters: shelfFilters) { version = $0 }
                }
            } else if !film.isTV, !description.isEmpty {
                Text(description).font(.caption).foregroundStyle(Cinema.quiet)
            }
        }.padding(.vertical, 15)
    }

    private func movieHeader(_ holdings: FilmHoldings) -> some View {
        let server = (holdings.media_server ?? holdings.server ?? film.media_server)?.lowercased()
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 9))
        return layout {
            Text("馆藏版本").font(Cinema.heading(22)).accessibilityAddTraits(.isHeader)
            let brand = ["emby": "Emby", "jellyfin": "Jellyfin", "plex": "Plex"][server ?? ""] ?? "媒体库"
            let label = MediaServerBrandLabel(mediaServer: server, title: brand, iconSize: 14)
                .font(.caption.weight(.semibold)).foregroundStyle(Cinema.quiet)
            if let playback {
                Button { openURL(playback) } label: { label.frame(minHeight: 44) }
                    .buttonStyle(.plain).accessibilityHint("打开所选版本")
            } else {
                label
            }
            Rectangle().stroke(Cinema.quiet.opacity(0.3), style: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                .frame(height: 1).layoutPriority(-1).accessibilityHidden(true)
            if legacyActions == nil, session.can("资源搜索"), let mediaID = film.mediaID {
                searchButton(ResourceSearchSubject(type: film.type, mediaID: mediaID, season: nil), inFiles: true)
            }
        }
    }

    private var actions: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            if let playback {
                FilmServerLink(url: playback, server: holdings?.media_server ?? film.media_server ?? holdings?.server)
            }
            if let legacyActions {
                legacyActions
            } else {
                resourceButtons
                if let target {
                    WatchLaterButton(store: session.watchLater, target: target, season: number, notice: $notice,
                                     inProgress: home?.inProgress == true && !film.isTV)
                        .id(target)
                }
                if session.canFavorite, film.favoriteKey != nil {
                    FavoriteHeart(session: session, film: film)
                }
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .overlay(alignment: .top) {
            if !typeSize.isAccessibilitySize {
                LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.11)],
                               startPoint: .leading, endPoint: .trailing).frame(height: 1)
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if target != nil { WatchFeedback(store: session.watchLater, notice: $notice) }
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
                    FilmControlLabel(title: subscriptionTitle, symbol: symbol, selected: subscription != nil)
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

    private func searchButton(_ subject: ResourceSearchSubject, inFiles: Bool = false) -> some View {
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
            let title = submitting ? "提交中…" : submitted == nil ? (inFiles ? "查找版本" : "查找资源") : "查看结果"
            let symbol = submitted == nil ? "magnifyingglass" : "list.bullet"
            if inFiles {
                Label(title, systemImage: symbol).font(.footnote).foregroundStyle(Cinema.accent).frame(minHeight: 44)
            } else {
                FilmControlLabel(title: title, symbol: symbol)
            }
        }
        .disabled(submitting)
        .accessibilityIdentifier(inFiles ? "detail.findVersion" : "detail.search")
        .accessibilityHint(submitted == nil ? "查找可用资源" : "已提交后台搜索，可在资源搜索历史查看")
    }

    private var subscriptionTitle: String {
        if saving { return "提交中…" }
        if subscriptions == nil { return fetching ? "查询中" : "待核对" }
        return subscription == nil ? "订阅" : "已订阅"
    }

    private var subscriptionLine: some View {
        let label = subscriptions != nil && subscription == nil ? "未订阅" : subscriptionTitle
        return FilmControlLabel(title: filmLine(label, film.isTV ? "第 \(number) 季" : nil),
                                symbol: subscription == nil ? "bell" : "bell.fill", selected: subscription != nil)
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
        if holdingsSeason == nil, shelfFilters != nil { section = .library }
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
        async let catalog: Void = loadCatalog()
        if session.can("我的媒体库"), film.mediaID != nil || film.item_id?.filmText != nil {
            let result = try? await session.api.holdings(film, season: requested, metadata: true)
            guard !Task.isCancelled else { return }
            checkedLibrary = true
            if let result {
                let previous = currentFile
                if let shelfFilters {
                    let target = previous.flatMap {
                        SubtitleTarget(film: film, file: $0, season: requested, episode: currentEpisode)
                    }
                    if holdings == nil {
                        episode = shelfFilters.initialEpisode(for: film, season: requested, in: result)
                    } else if let episode, result.episodes[String(episode)]?.isEmpty != false {
                        self.episode = nil
                    }
                    version = shelfFilters.selection(in: result, film: film, season: requested,
                                                     episode: episode, keeping: target)
                } else {
                    if holdings == nil, requested == film.specSeason, let selected = film.spec_episode,
                       result.episodes[String(selected)]?.isEmpty == false {
                        episode = selected
                    } else if let episode, result.episodes[String(episode)] == nil { self.episode = nil }
                    let number = film.isTV ? episode ?? result.episodes.keys.compactMap(Int.init).min() : nil
                    let files = result.files(episode: number)
                    if let key = previous?.file_key?.filmText {
                        version = files.firstIndex { $0.file_key == key && $0.item_id == previous?.item_id } ?? 0
                    } else if !files.indices.contains(version ?? 0) { version = 0 }
                }
                holdings = result
                libraryLogo = result.metadata?.logo
                if firstBackdrop == nil { firstBackdrop = result.metadata?.backdrop?.filmText }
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
        await catalog
    }

    private func loadCatalog() async {
        let data = try? await session.api.catalog(film)
        guard !Task.isCancelled else { return }
        checkedCatalog = true
        if let data {
            online = data
            if !waitingForArtwork && firstBackdrop == nil { firstBackdrop = film.art ?? data.backdrop?.filmText }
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
