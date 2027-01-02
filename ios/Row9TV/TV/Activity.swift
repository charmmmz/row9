import SwiftUI

@MainActor @Observable
final class TVActivityStore {
    let queue = ActivityQueue()
    let recent = TVActivityFeed()
    var records: [InboxItem] { recent.records }
    var section: InboxSection?
    private(set) var queueRequest = 0

    func openDownloads() {
        section = .downloads
        queueRequest += 1
    }

    var summary: TVQueueSummary { TVQueueSummary(queue.entries) }

    func refresh(_ session: CompanionSession, reloadRecentPages: Bool = false) async {
        guard session.hasInbox else { return }
        async let update: Void = updateQueue(session)
        await recent.load(TVActivityQuery(), session: session, mode: reloadRecentPages ? .refreshLoaded : .monitor)
        await update
    }

    private func updateQueue(_ session: CompanionSession) async {
        if session.can("下载管理") { await queue.refresh(session) }
    }

    func monitor(_ session: CompanionSession) async {
        while !Task.isCancelled {
            await refresh(session)
            do { try await Task.sleep(for: .seconds(queue.entries.isEmpty ? 25 : 5)) }
            catch { return }
        }
    }

    func task(for film: CompanionFilm, season: Int, episode: Int?, origin: InboxItem? = nil) -> InboxItem? {
        if let origin, !film.isTV || (season == film.seasonNumber && episode == origin.singleEpisode?.episode) {
            return records.first { $0.id == origin.id && $0.revision >= origin.revision } ?? origin
        }
        guard let id = film.mediaID else { return nil }
        return records.first { item in
            guard let match = CompanionFilm(task: item), match.type == film.type, match.mediaID == id else { return false }
            if !film.isTV { return true }
            guard let single = item.singleEpisode, let episode else { return false }
            return single.season == season && single.episode == episode
        }
    }
}

extension InboxItem {
    var singleEpisode: (season: Int, episode: Int)? {
        guard type == "TV", let match = episode?.uppercased().wholeMatch(of: /S([0-9]{1,3})\s*E([0-9]{1,4})/),
              let s = Int(match.1), s > 0, let e = Int(match.2), e > 0 else { return nil }
        return (s, e)
    }
}

struct TVQueueSummary {
    let fraction: Double?
    let label: String

    init(_ entries: [QueueTransfer]) {
        var known = 0, done = 0.0, total = 0.0
        var speed: Int64 = 0
        for row in entries {
            if row.task.state == "Downloading", let down = row.info?.down, down > 0 {
                speed += min(down, Int64.max - speed)
            }
            guard let size = row.info?.size, size > 0, let progress = row.progress else { continue }
            known += 1
            total += Double(size)
            done += Double(size) * (progress / 100)
        }
        fraction = total > 0 ? min(1, done / total) : nil
        let percent = fraction.map { $0.formatted(.percent.precision(.fractionLength(0...1))) }
        let scope = known < entries.count && known > 0 ? "已知 \(known) 项 " : ""
        label = entries.isEmpty ? "暂无下载任务" : filmLine("下载 \(entries.count) 项",
            scope + (percent ?? "等待进度"), speed > 0 ? QueueTransfer.speed(speed) : nil)
    }
}

struct TVActivity: View {
    var target: Int? = nil
    var headerFocused = false
    @Environment(\.dismiss) private var dismiss
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(TVActivityStore.self) private var activity
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.displayScale) private var scale
    @State private var cover = CoverStage<TVActivityCaption>()
    @State private var filtered = TVActivityFeed()
    @State private var filter: RecentFilter = .all
    @State private var download: TVDownloadView = .queue
    @State private var sorting = QueueFilter()
    @State private var seeds = ActivityQueue(seeding: true)
    @State private var history = DownloadHistory()
    @State private var historyScope: DownloadHistory.Scope?
    @State private var supplementalArt: [String: String] = [:]
    @State private var seasonPreview: TVActivitySeasonPreview?
    @State private var files: [ReviewFile]?
    @State private var fileError: String?
    @State private var searching = false
    @State private var term = ""
    @State private var selected: TVActivityEntry.Selection?
    @State private var enteringPreview: String?
    private enum Marking { case individual, batch }
    @State private var marking: Marking?
    @State private var markError: String?
    @State private var undo: String?
    @State private var fetching = false
    @State private var request = UUID()
    @FocusState private var focus: String?
    @FocusState private var episodeFocus: String?

    private var downloads: Bool { session.can("下载管理") }
    private var organize: Bool { session.can("媒体整理") && session.activityTools }
    private var queue: ActivityQueue { activity.queue }
    private var section: InboxSection {
        activity.section ?? (!session.activityTools && downloads ? .downloads : .recent)
    }
    private var archive: Bool { section == .downloads && session.sharedDownloads && download != .queue && target == nil }
    private var word: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var query: TVActivityQuery {
        if let target { return TVActivityQuery(item: target) }
        let tab = section == .recent ? filter.rawValue : section == .issues ? "issues" : "completed"
        let aliases = !word.isEmpty && section != .recent && downloads && session.can("我的媒体库") && session.can("资源搜索")
        return TVActivityQuery(tab: tab, term: word, aliases: aliases)
    }
    private var feed: TVActivityFeed { query == TVActivityQuery() ? activity.recent : filtered }
    private var usesRecords: Bool {
        !archive && (target != nil || section != .downloads || session.activityTools)
    }
    private var active: Bool {
        guard phase == .active else { return false }
        if let target {
            if case .activity(let id) = nav.path.last?.screen { return id == target }
            return false
        }
        return nav.tab == .activity && nav.path.isEmpty
    }
    private var liveQueue: ActivityQueue { archive && download == .seed ? seeds : queue }
    private var issueCount: Int {
        (activity.recent.page?.issues ?? 0) + (organize ? files?.count ?? 0 : 0) + (downloads ? queue.extraIssues.count : 0)
    }

    private struct Visit: Hashable {
        let query: TVActivityQuery
        let archive: TVDownloadView?
    }

    private var visit: Visit { Visit(query: query, archive: archive ? download : nil) }
    private var requestVisit: Visit {
        // Archive search filters the pages already loaded on this device.
        archive ? Visit(query: TVActivityQuery(), archive: download) : visit
    }

    private var rows: [TVActivityEntry] {
        let current = feed.query == query
        let records = usesRecords && current ? feed.records : []
        if let target {
            return TVActivityEntry.forReceipt(target, transfers: downloads ? queue.entries : [],
                                              records: activity.records + records)
        }
        if archive {
            if download == .seed { return seeds.entries.filter { $0.matches(word) }.map(TVActivityEntry.transfer) }
            guard historyScope == download.history else { return [] }
            return history.items.map(TVActivityEntry.history).filter {
                word.isEmpty || TVArchiveItem($0, view: download)?.matchesHistory(word) == true
            }
        }
        let keys = current ? feed.page?.queueKeys ?? [] : []
        var entries: [TVActivityEntry] = []
        switch section {
        case .recent:
            if current, session.releaseAlerts {
                entries = (feed.page?.releases ?? []).map(TVActivityEntry.release)
            }
        case .downloads:
            entries = sorting.apply(queue.entries, term: word, filmKeys: keys).map(TVActivityEntry.transfer)
        case .issues:
            if downloads {
                entries = queue.extraIssues.filter { $0.matches(word, filmKeys: keys) }.map(TVActivityEntry.transfer)
            }
        }
        let live = Set(entries.compactMap(\.taskID))
        if section != .downloads || sorting.state.isEmpty {
            entries += records.filter { !live.contains($0.id) }.map(TVActivityEntry.record)
        }
        if section == .issues, organize, let files {
            entries += files.filter { word.isEmpty || $0.path.localizedCaseInsensitiveContains(word) }.map(TVActivityEntry.file)
        }
        return entries
    }

    private var waiting: Bool {
        if archive {
            return download == .seed ? !seeds.loaded && seeds.error == nil
                : historyScope != download.history || !history.loaded && history.error == nil
        }
        let needQueue = downloads && (target != nil || section != .recent) && !queue.loaded && queue.error == nil
        let needFeed = usesRecords && (feed.query != query || (feed.page == nil && feed.error == nil))
        return fetching || needQueue || needFeed
    }

    private var issue: String? {
        if let markError { return markError }
        if archive { return download == .seed ? seeds.error : historyScope == download.history ? history.error : nil }
        if usesRecords, feed.query == query, let error = feed.error { return error }
        if downloads, target != nil || section != .recent, let error = queue.error { return error }
        return section == .issues ? fileError : nil
    }

    private var archiveSummary: String {
        if download == .seed {
            return seeds.more || seeds.page > 1 ? "第 \(seeds.page) 页 · 本页 \(seeds.entries.count) 项"
                : "做种 · \(seeds.entries.count) 项"
        }
        return "已加载 \(history.items.count) 条"
    }

    private var empty: String {
        if target != nil { return "暂未找到这条任务，请稍后刷新。" }
        if !word.isEmpty || (section == .downloads && !archive && !sorting.state.isEmpty) { return "没有匹配的结果" }
        switch section {
        case .issues: return "没有待处理事项"
        case .downloads: return archive ? "暂无\(download.rawValue)" : "暂无下载任务"
        case .recent:
            switch filter {
            case .all: return "暂无动态"
            case .unread: return "没有未读动态"
            case .active: return "没有进行中的任务"
            case .watchable: return "暂无可观看的影片或剧集"
            }
        }
    }

    private func grouped(_ entries: [TVActivityEntry]) -> [TVActivityGroup] {
        TVActivityGroup.collect(entries, bySeason: target == nil && section == .recent)
    }

    var body: some View {
        panel
            .onChange(of: session.sharedDownloads) {
                if !session.sharedDownloads {
                    resetFilters()
                    seeds.clear()
                    history = DownloadHistory()
                    historyScope = nil
                    supplementalArt = [:]
                }
            }
            .onChange(of: session.watchableActivity) {
                if !session.watchableActivity && filter == .watchable { filter = .all }
            }
            .onChange(of: visit) {
                selected = nil
                markError = nil
            }
            .onChange(of: activity.queueRequest) {
                if target == nil { resetFilters() }
            }
            .onAppear {
                if target != nil { focus = "return" }
            }
            .task(id: active ? requestVisit : nil) { await monitor() }
            .onChange(of: queue.entries.compactMap { $0.info?.activity }) { previous, current in
                guard active, !archive else { return }
                if let target {
                    guard previous.contains(target), !current.contains(target) else { return }
                } else {
                    guard section == .downloads, !Set(previous).isSubset(of: current) else { return }
                }
                let request = query
                Task { await filtered.load(request, session: session, mode: .monitor) }
            }
    }

    private func monitor() async {
        guard active else { return }
        if target != nil { await refresh() }
        else { await loadSection() }
        guard usesRecords, feed === filtered else { return }
        let current = query
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(target == nil ? 25 : 8)) } catch { return }
            guard active, current == query else { return }
            await filtered.load(current, session: session, mode: .monitor)
        }
    }

    private var panel: some View {
        let items = rows
        let groups = grouped(items)
        let chosen = target != nil || selected == nil ? items.first : selected?.resolve(in: items)
        let current = chosen.flatMap { entry in groups.first { $0.contains(entry.id) } }
        let listEntry = current?.id ?? groups.first?.id
        let canDial = active && !headerFocused && current?.acceptsDial(
            rowFocused: focus == current?.id, episodeFocus: episodeFocus
        ) == true
        let series = canDial && canReadStills ? current?.previewSeries : nil
        let episode = current?.isSeason == true && canReadStills ? chosen.flatMap { seasonPreview?.episode(for: $0) } : nil
        let caption = chosen.map {
            TVActivityCaption(entry: $0, linked: matchingRecord($0), group: current,
                              archive: archive ? download : nil, episodeTitle: episode?.title?.filmText)
        }
        let source = chosen.map { artwork($0, still: episode?.imagePath) }
        let info = chosen.flatMap { artworkInfo($0) }
        let index = groups.firstIndex { $0.id == current?.id } ?? 0
        // Batch the next few available title marks. Only two neighbouring stills are decoded.
        let neighbours = [1, -1, 2, 3, 4, 5, 6].compactMap { offset -> CoverSource? in
            let i = index + offset
            guard groups.indices.contains(i) else { return nil }
            return artwork(groups[i].first)
        }
        return VStack(alignment: .leading, spacing: 16) {
            toolbar
                .onMoveCommand { direction in
                    // With no actions in the preview, tvOS may find nothing below
                    // the right-hand tabs. Never replay a release after leaving them.
                    guard direction == .down, let id = toolbarDestination(listEntry) else { return }
                    focus = id
                }
            if let issue, !items.isEmpty {
                Text(issue).font(.system(size: 25)).foregroundStyle(Cinema.accent)
            } else if usesRecords, feed.query == query, !word.isEmpty, let notice = feed.page?.searchNotice {
                Text(notice).font(.system(size: 25)).foregroundStyle(Cinema.quiet)
            }
            if archive && (searching || items.isEmpty) {
                archiveHeader(count: items.count)
            } else if target == nil, section == .recent, !items.isEmpty, issue == nil, filter != .all || !word.isEmpty {
                Text("已加载 \(items.count) 条匹配记录").font(.system(size: 25)).foregroundStyle(Cinema.quiet)
            }
            if items.isEmpty {
                if let issue { TVMessage(text: issue) { Task { await refresh() } } }
                else if waiting { CinemaLoading(archive ? "正在读取" + download.rawValue : target != nil ? "正在核对任务" : "正在读取动态") }
                else {
                    VStack(spacing: 22) {
                        if section == .issues, word.isEmpty, target == nil {
                            Image(systemName: "checkmark.circle").font(.system(size: 72, weight: .light))
                                .foregroundStyle(Cinema.quiet)
                        }
                        Text(empty).font(.system(size: 35, weight: .medium))
                        HStack(spacing: 20) {
                            if hasMore { moreButton }
                            if !word.isEmpty {
                                Button("清空搜索", systemImage: "xmark") {
                                    term = ""
                                    focus = "search"
                                }.buttonStyle(TVButton()).focused($focus, equals: "clear")
                                    .accessibilityIdentifier("activity.clear")
                            }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 95)
                        .focusSection()
                }
            } else {
                HStack(alignment: .top, spacing: archive ? 66 : 53) {
                    if target == nil {
                        VStack(alignment: .leading, spacing: 16) {
                            if archive && !searching { archiveHeader(count: items.count) }
                            list(groups, chosen: chosen)
                        }.frame(width: archive ? 780 : 766)
                    }
                    if let chosen, let caption, let source {
                        let frame = previewFrame(caption, source: source)
                        // Keep the caption, episode strip, progress and actions on one task.
                        // A held frame cannot accept a command for the newly focused row.
                        let identity = frame.value.group?.id ?? frame.value.entry.id
                        let holding = frame.value.entry.id != chosen.id
                        TVActivityDetail(frame: frame, queue: liveQueue, mark: mark, marking: marking != nil,
                                         open: open, listFocus: $focus, episodeFocus: $episodeFocus, entering: $enteringPreview,
                                         solo: target != nil)
                            .disabled(holding)
                            .accessibilityHidden(holding)
                            .id(identity)
                            .transition(.identity)
                            .focused($focus, equals: "preview")
                    } else {
                        TVMessage(text: "这条任务的状态已更新，请重新选择。")
                    }
                }.padding(.top, target == nil && !(archive && searching) ? 13 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, target == nil ? 24 : 0)
        .tvCover(cover, value: caption, source: source, neighbours: neighbours,
                 pixels: nav.coverPixels(activity: true, scale: scale), session: session,
                 active: active, inline: target != nil, awaitingBackdrop: info != nil && source?.path == nil)
        .prefetchPosters(active && target == nil ? neighbours.map(\.poster) : [],
                         cache: nav.artwork.cards, api: session.api)
        .task(id: active ? info : nil) {
            if active, let info { await loadArtwork(info) }
        }
        .task(id: series.map(TVActivitySeasonPreview.key)) {
            if let series { await loadSeasonPreview(series) }
        }
        .tvDial(active: canDial, steps: 5) { delta in
            guard let current, let next = current.dialEntry(from: selected?.id ?? current.first.id, by: delta) else { return }
            selected = next.selection
            if episodeFocus != nil { episodeFocus = next.id }
        }
        .tvVerticalMove { direction in
            guard active, target == nil else { return nil }
            if direction == .down {
                if headerFocused { return { focus = "section.\(section)" } }
                if let id = toolbarDestination(listEntry) { return { focus = id } }
                if focus == "search", archive, items.isEmpty, !waiting, issue == nil {
                    if !hasMore { return { focus = "clear" } }
                    if download != .seed { return { focus = "more" } }
                    return { focus = seeds.more ? "next" : "previous" }
                }
            } else if let first = groups.first, focus == first.id {
                return { focus = archive ? (searching ? "search" : download.focusID) : "section.\(section)" }
            }
            return nil
        }
        .tvHorizontalMove { direction in
            guard active, target == nil, direction == .right, let current, let chosen,
                  focus == current.id else { return nil }
            // Enter the chosen episode or primary action, independent of the row's height.
            switch chosen {
            case .record, .release: return { enterPreview(current, entry: chosen) }
            default: return nil
            }
        }
        .onChange(of: focus) { previous, next in
            guard active, let next, let group = groups.first(where: { $0.id == next }) else { return }
            // Directional focus can choose the row nearest to an action in the preview.
            if previous == "preview", let current, current.id != next {
                focus = current.id
            } else if selected == nil || current?.id != next {
                selected = group.first.selection
            }
        }
        .onChange(of: episodeFocus) { previous, id in
            guard active, let id, let current else { return }
            // Moving right can land on the nearest chip instead of the episode being previewed.
            if previous == nil, let chosen, chosen.id != id {
                episodeFocus = chosen.id
            } else if let episode = current.members.first(where: { $0.id == id }) {
                selected = episode.selection
            }
        }
        .onChange(of: current?.id) { previous, next in
            if active, let previous, focus == previous, let next { focus = next }
        }
    }

    private func toolbarDestination(_ listEntry: String?) -> String? {
        guard active, target == nil, let focus, focus.hasPrefix("section.") || focus.hasPrefix("archive.") else {
            return nil
        }
        return searching ? "search" : listEntry
    }

    private func artworkInfo(_ entry: TVActivityEntry) -> String? {
        guard !session.legacy, TVFactRequest.canRead(session.permissions) else { return nil }
        if archive { return TVArchiveItem(entry, view: download)?.infoPath }
        guard entry.backdrop == nil, let target = entry.coverSource(session: session).target,
              !target.mid.isEmpty, target.kind == "MOV" || target.kind == "TV" else { return nil }
        return "films/\(target.kind)/\(target.mid)/info"
    }

    private var canReadStills: Bool { !session.legacy && session.can("我的媒体库") }

    private func loadSeasonPreview(_ film: CompanionFilm) async {
        guard canReadStills, seasonPreview?.key != TVActivitySeasonPreview.key(film) else { return }
        do {
            try await Task.sleep(for: .milliseconds(350))
            let library = try await session.api.holdings(film, season: film.seasonNumber, metadata: true)
            guard !Task.isCancelled, canReadStills else { return }
            seasonPreview = TVActivitySeasonPreview(film: film, library: library)
        } catch {
            // The task remains usable with the original series artwork.
        }
    }

    private func previewFrame(_ caption: TVActivityCaption, source: CoverSource) -> CoverFrame<TVActivityCaption> {
        let frame = cover.frame(caption, source: source)
        guard let group = caption.group, group.isSeason, group.contains(frame.value.entry.id) else { return frame }
        // Keep the strip interactive within the same season while the next still loads.
        return CoverFrame(source: frame.source, value: caption, still: frame.still, logo: frame.logo, settled: frame.settled)
    }

    private func artwork(_ entry: TVActivityEntry, still: String? = nil) -> CoverSource {
        let source = entry.coverSource(session: session)
        let backdrop = source.path ?? artworkInfo(entry).flatMap { supplementalArt[$0] }
        if let still {
            return CoverSource(path: still, poster: source.poster, target: source.target, alternate: backdrop)
        }
        guard source.path == nil, let backdrop else { return source }
        return CoverSource(path: backdrop, poster: source.poster, target: source.target)
    }

    // Older activity records and submissions may have only a poster. Look up a still for a settled selection
    // with a confirmed catalog ID, without inspecting files or matching on the release name.
    private func loadArtwork(_ info: String) async {
        struct Metadata: Decodable { let backdrop: String? }
        guard supplementalArt[info] == nil else { return }
        do {
            try await Task.sleep(for: .milliseconds(330))
            let value: Metadata = try await session.api.companion(info)
            if !Task.isCancelled, let still = value.backdrop?.filmText {
                supplementalArt[info] = still
            }
        } catch {
            // Keep the poster fallback.
        }
    }

    private func matchingRecord(_ item: TVActivityEntry) -> InboxItem? {
        guard let id = item.taskID else { return nil }
        if case .record(let record) = item { return record }
        let scoped = feed.query == query ? feed.records.first { $0.id == id } : nil
        let latest = activity.records.first { $0.id == id }
        if let latest, latest.revision >= (scoped?.revision ?? 0) { return latest }
        return scoped
    }

    private func open(_ entry: TVActivityEntry) {
        switch entry {
        case .release(let alert):
            guard session.releaseAlerts else { return }
            if alert.unread { mark(entry) }
            nav.push(.detail(alert.film))
        case .record(let item):
            if item.unread { mark(entry) }
            if let film = CompanionFilm(task: item), session.can("探索") || session.can("我的媒体库") {
                nav.push(.detail(film, episode: item.singleEpisode?.episode, origin: item))
            } else if target == nil { nav.push(.activity(item.id)) }
        case .transfer, .history:
            if let id = entry.taskID, id > 0, target == nil { nav.push(.activity(id)) }
        case .file: break
        }
    }

    private func resetFilters() {
        selected = nil
        searching = false
        term = ""
        download = .queue
        sorting = QueueFilter()
    }

    private func refresh() async {
        guard !fetching else { return }
        markError = nil
        // Only replay the visible feed. Keep the background unread count and queue current.
        let reloadRecent = usesRecords && feed === activity.recent
        async let refresh: Void = activity.refresh(session, reloadRecentPages: reloadRecent)
        await loadSection(manual: true)
        await refresh
    }

    private func loadSection(manual: Bool = false) async {
        let id = UUID()
        request = id
        fetching = true
        defer { if request == id { fetching = false } }
        if !manual && !archive && !word.isEmpty {
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        if archive {
            if let scope = download.history {
                // Returning from a task must not discard older, already loaded pages.
                if manual || historyScope != scope || !history.loaded {
                    historyScope = scope
                    await history.load(session, scope: scope)
                }
            } else {
                if !seeds.loaded && queue.client != seeds.client { seeds = ActivityQueue(client: queue.client, seeding: true) }
                await seeds.refresh(session)
            }
        } else {
            async let files: Void = loadFiles(manual: manual, requestID: id)
            if usesRecords && feed !== activity.recent {
                await filtered.load(query, session: session, mode: manual ? .refreshLoaded : .monitor)
            }
            await files
        }
    }

    private func loadFiles(manual: Bool, requestID: UUID) async {
        guard active, target == nil, organize, !archive else { return }
        // Search locally, but let a failed or cancelled first load recover without clearing the term.
        guard word.isEmpty || (section == .issues && (manual || files == nil || fileError != nil)) else { return }
        do {
            let result: ReviewResponse.Payload = try await session.api.companion("activity/unmatched")
            guard !Task.isCancelled, request == requestID, organize else { return }
            files = result.items
            fileError = nil
        } catch {
            if !Task.isCancelled, request == requestID, organize { fileError = error.displayMessage }
        }
    }

    private func mark(_ entry: TVActivityEntry? = nil) {
        guard marking == nil else { return }
        let source = feed
        let filter = query
        marking = entry == nil ? .batch : .individual
        markError = nil
        Task {
            defer { marking = nil }
            do {
                switch entry {
                case .record(let item):
                    _ = try await session.mark(item.unread ? "read" : "unread", item: item)
                case .release(let alert) where session.releaseAlerts:
                    _ = try await session.mark("release", releases: [alert.id])
                case nil:
                    guard let page = source.page, source.query == filter else { return }
                    undo = try await session.mark(undo == nil ? "all" : "undo", at: page.revision, batch: undo,
                                                  releases: undo == nil && session.releaseAlerts ? page.releaseUnread : nil)
                default: return
                }
                await activity.recent.load(TVActivityQuery(), session: session, mode: .refreshLoaded)
                if source !== activity.recent && source.query == filter {
                    await source.load(filter, session: session, mode: .refreshLoaded)
                }
                if filter == query, let selected, selected.resolve(in: rows) == nil { self.selected = nil }
            } catch { markError = error.displayMessage }
        }
    }
}

private extension TVActivity {
    var compactQueue: Bool {
        section == .downloads && session.sharedDownloads && !archive && queue.clients.count > 1
    }

    var toolbar: some View {
        HStack(spacing: compactQueue ? 12 : 16) {
            if target != nil {
                Button("返回", systemImage: "chevron.left") { dismiss() }
                    .buttonStyle(TVButton()).focused($focus, equals: "return")
                    .accessibilityIdentifier("task.back")
                TVHeading(title: "任务详情")
            } else {
                HStack(spacing: 0) {
                    ForEach(InboxSection.available(downloads: downloads), id: \.self) { option in
                        let number = option == .recent ? session.unread : option == .downloads ? queue.entries.count : issueCount
                        Button {
                            guard section != option else { return }
                            resetFilters()
                            activity.section = option
                        } label: {
                            HStack(spacing: 13) {
                                Text(option.rawValue).fixedSize()
                                if number > 0 && !(option == .downloads && archive) {
                                    Text(option == .recent ? "\(number) 未读" : String(number))
                                        .font(.system(size: 24, weight: .medium)).fixedSize().monospacedDigit().opacity(0.74)
                                        .contentTransition(reduced ? .identity : .numericText())
                                        .animation(TVMotion.change(reduced), value: number)
                                }
                            }.font(.system(size: 29, weight: .medium))
                                .padding(.horizontal, 25).frame(height: 60)
                        }
                        .buttonStyle(TVSegmentButton(selected: section == option))
                        .focused($focus, equals: "section.\(option)")
                        .accessibilityIdentifier("activity.section.\(option)")
                        .accessibilityValue(option == .downloads && archive ? download.rawValue
                                             : option == .recent ? "\(number) 条未读" : "\(number) 项")
                    }
                }
                .padding(6).background(.black.opacity(0.49), in: .capsule).background(.thinMaterial, in: .capsule)
                .animation(TVMotion.change(reduced), value: section)
                .focusSection()
                Spacer(minLength: 8)
                if searching && !archive {
                    TextField("搜索动态", text: $term)
                        .focused($focus, equals: "search").frame(maxWidth: 520).accessibilityIdentifier("activity.term")
                } else {
                    tools
                }
                Button(searching ? "关闭搜索" : archive ? archiveSearch : "搜索动态",
                       systemImage: searching ? "xmark" : "magnifyingglass") {
                    searching.toggle()
                    term = ""
                    if searching { focus = "search" }
                }
                .labelStyle(.iconOnly).buttonStyle(TVActivityTool(iconOnly: true))
                .accessibilityIdentifier("activity.search")
            }
            Button {
                Task { await refresh() }
            } label: {
                if fetching && !rows.isEmpty { CinemaLoading("正在刷新", iconOnly: true) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(TVActivityTool(iconOnly: true)).accessibilityLabel("刷新动态")
            .accessibilityIdentifier("activity.refresh")
        }
        .frame(minHeight: 74)
    }

    @ViewBuilder var tools: some View {
        if section == .recent {
            Menu {
                ForEach(RecentFilter.allCases.filter { $0 != .watchable || session.watchableActivity }, id: \.self) { value in
                    Button(value.title) { filter = value }
                }
            } label: { Label(filter.title, systemImage: "line.3.horizontal.decrease") }
            .buttonStyle(TVActivityTool())
            .accessibilityIdentifier("activity.filter")
            // The unread badge can reach zero one render before the undo token arrives.
            // Do not unmount the focused button in between.
            if undo != nil || marking == .batch || (session.unread > 0 && feed.page != nil) {
                Button(undo == nil ? "全部已读" : "撤销已读", systemImage: undo == nil ? "checkmark.circle" : "arrow.uturn.backward") {
                    mark()
                }.buttonStyle(TVActivityTool())
                    .accessibilityIdentifier("activity.markAll")
            }
        } else if section == .downloads {
            if session.sharedDownloads {
                TVArchiveTabs(selection: download, compact: compactQueue, focus: $focus) { view in
                    guard download != view else { return }
                    selected = nil
                    term = ""
                    searching = false
                    download = view
                }
            }
            if !archive && (!queue.entries.isEmpty || !sorting.state.isEmpty || sorting.orderTitle != nil) {
                Menu {
                    let states = Set(queue.entries.map(\.stateText) + ["", sorting.state]).sorted()
                    ForEach(states, id: \.self) { state in
                        Button {
                            sorting.state = state
                            selected = nil
                        } label: {
                            let name = state.isEmpty ? "全部状态" : state
                            if sorting.state == state { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                    Section("排序") {
                        ForEach(QueueFilter.Sort.allCases, id: \.self) { key in
                            Button { sorting.order(by: key) } label: {
                                if sorting.sort == key {
                                    Label(sorting.orderTitle ?? key.rawValue, systemImage: "checkmark")
                                } else { Text(key.rawValue) }
                            }
                        }
                    }
                    if !sorting.state.isEmpty || sorting.sort != .original {
                        Button("重置筛选与排序") { sorting = QueueFilter(); selected = nil }
                    }
                } label: {
                    let order = sorting.sort == .original ? nil : sorting.sort.rawValue + (sorting.ascending ? " ↑" : " ↓")
                    let title = filmLine(sorting.state, order).filmText ?? "筛选与排序"
                    if compactQueue { Text(title) }
                    else { Label(title, systemImage: "arrow.up.arrow.down") }
                }
                .buttonStyle(TVActivityTool())
                .accessibilityIdentifier("activity.sort")
            }
            if liveQueue.clients.count > 1 && (!archive || download == .seed) {
                Menu {
                    ForEach(liveQueue.clients) { client in
                        Button(client.label) {
                            let current = liveQueue
                            selected = nil
                            Task { await current.selectClient(client.id, session: session) }
                        }
                    }
                } label: {
                    Text(liveQueue.clients.first { $0.id == liveQueue.client }?.label ?? "下载器")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: compactQueue ? 154 : 182)
                }
                .buttonStyle(TVActivityTool())
                .accessibilityIdentifier("activity.client")
            }
        }
    }

    var archiveSearch: String { download == .seed ? "搜索本页做种任务" : "搜索已加载的记录" }

    func archiveHeader(count: Int) -> some View {
        HStack(spacing: 18) {
            if searching {
                TextField(archiveSearch, text: $term)
                    .font(.system(size: 27)).frame(width: 340)
                    .focused($focus, equals: "search").accessibilityIdentifier("activity.term")
            }
            if !waiting && issue == nil && (count > 0 || hasMore) {
                Text(filmLine(archiveSummary, word.isEmpty || count == 0 ? nil : "匹配 \(count) 条"))
                    .font(.system(size: 26, weight: .medium)).foregroundStyle(Cinema.quiet)
                    .accessibilityIdentifier("activity.archive.count")
            }
        }.padding(.leading, 6)
    }

    var hasMore: Bool {
        guard target == nil else { return false }
        if archive { return download == .seed ? seeds.page > 1 || seeds.more : historyScope == download.history && history.more }
        return usesRecords && feed.query == query && feed.before != nil && (section != .downloads || sorting.state.isEmpty)
    }

    func heading(_ item: TVActivityEntry) -> String? {
        guard target == nil, !archive else { return nil }
        switch item {
        case .release: return "热门上线"
        case .file: return "待识别文件"
        case .history: return nil
        case .transfer:
            if section == .issues { return "下载异常" }
            return filmLine("下载队列", queue.totalSpeed > 0 ? QueueTransfer.speed(queue.totalSpeed) : nil)
        case .record(let item):
            if section == .downloads { return "最近完成" }
            if section == .issues { return "待处理任务" }
            guard item.date.timeIntervalSince1970 > 0 else { return "最近动态" }
            if Calendar.current.isDateInToday(item.date) { return "今天" }
            if Calendar.current.isDateInYesterday(item.date) { return "昨天" }
            return item.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day())
        }
    }

    func enterPreview(_ group: TVActivityGroup, entry: TVActivityEntry) {
        if group.isSeason, let shown = cover.shown, group.contains(shown.value.entry.id) {
            episodeFocus = entry.id
        } else {
            cover.releasePrevious(for: artwork(entry))
            enteringPreview = entry.id
        }
    }

    func list(_ groups: [TVActivityGroup], chosen: TVActivityEntry?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 11) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    let current = chosen.flatMap { group.contains($0.id) ? $0 : nil }
                    VStack(alignment: .leading, spacing: 13) {
                        if let heading = heading(group.first),
                           index == 0 || heading != self.heading(groups[index - 1].first) {
                            Text(heading).font(.system(size: 27, weight: .semibold)).foregroundStyle(Cinema.quiet)
                                .padding(.top, index == 0 ? 0 : 18).padding(.leading, 3)
                                .accessibilityAddTraits(.isHeader)
                        }
                        Group {
                            if archive, let item = TVArchiveItem(group.first, view: download) {
                                TVArchiveRow(item: item, focused: focus == group.id, selected: current != nil) {
                                    open(group.first)
                                }
                            } else {
                                TVActivityRow(group: group, selected: current != nil, focused: focus == group.id,
                                              compactTransfer: section == .downloads) {
                                    if group.isSeason { enterPreview(group, entry: current ?? group.first) }
                                    else { open(group.first) }
                                }
                            }
                        }
                        .focused($focus, equals: group.id)
                        .tvAlignRow(when: focus == group.id)
                        .onMoveCommand { direction in
                            // During a slow cover swap the preview can still be disabled,
                            // leaving UIKit without a candidate for a directional update.
                            if direction == .right, focus == group.id, let current,
                               cover.releasePrevious(for: artwork(current)) {
                                enteringPreview = current.id
                            }
                        }
                        .accessibilityIdentifier("activity." + group.id)
                    }
                }
                if hasMore { moreButton }
            }
            .padding(.vertical, 7)
        }
        .id(visit)
        .scrollIndicators(.hidden)
        .focusSection()
    }

    @ViewBuilder var moreButton: some View {
        if archive && download == .seed {
            HStack {
                if seeds.page > 1 {
                    Button("上一页") { changeSeedPage(-1) }
                        .focused($focus, equals: "previous").accessibilityIdentifier("activity.previous")
                }
                if seeds.more {
                    Button("下一页") { changeSeedPage(1) }
                        .focused($focus, equals: "next").accessibilityIdentifier("activity.next")
                }
            }.buttonStyle(TVButton())
        } else {
            Button {
                guard !fetching else { return }
                let previous = Set(rows.map(\.id))
                let current = visit
                Task {
                    if archive, let scope = download.history {
                        await history.load(session, scope: scope, next: true)
                    } else {
                        await feed.load(query, session: session, mode: .next)
                    }
                    guard active, current == visit else { return }
                    // An older page can add episodes to a group without adding a visible row.
                    let updated = grouped(rows)
                    if let added = updated.first(where: { !previous.contains($0.id) }) {
                        focus = added.id
                    } else if let extended = updated.first(where: { group in
                        group.members.contains { !previous.contains($0.id) }
                    }) {
                        focus = extended.id
                    }
                }
            } label: {
                if archive ? history.loading && !fetching : feed.appending && feed.loading {
                    CinemaLoading("正在加载更多")
                        .environment(\.colorScheme, focus == "more" ? .light : .dark)
                } else {
                    Text(!archive && feed.pageError != nil ? "加载失败，重试本页" : "更早的记录")
                }
            }.buttonStyle(TVButton(zoom: false)).focused($focus, equals: "more")
                .accessibilityIdentifier("activity.more")
        }
    }

    func changeSeedPage(_ offset: Int) {
        guard !seeds.fetching else { return }
        Task {
            await seeds.refresh(session, page: seeds.page + offset)
            if seeds.error == nil && active && download == .seed {
                selected = nil
                focus = rows.first?.id ?? (searching ? "search" : "section.downloads")
            }
        }
    }
}

private struct TVActivityTool: ButtonStyle {
    var iconOnly = false

    func makeBody(configuration: Configuration) -> some View {
        Face(iconOnly: iconOnly, configuration: configuration)
    }

    private struct Face: View {
        let iconOnly: Bool
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduced

        var body: some View {
            configuration.label
                .font(.system(size: 28, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.76)
                .padding(.horizontal, iconOnly ? 0 : 24)
                .frame(minWidth: 70, minHeight: 70)
                .background(.black.opacity(0.52), in: .capsule)
                .background(.thinMaterial, in: .capsule)
                .contentShape(Capsule())
                .overlay(Capsule().stroke(Cinema.accent, lineWidth: 5).padding(-4).opacity(focused ? 1 : 0))
                .opacity(configuration.isPressed ? 0.75 : 1)
                .animation(TVMotion.focus(reduced), value: focused)
        }
    }
}
