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

    var progress: Double { knownProgress ?? 0 }
    var progressLabel: String {
        knownProgress.map { "按已知大小计算，已下载 \($0.formatted(.percent.precision(.fractionLength(0...1))))" } ?? ""
    }

    private var knownProgress: Double? {
        var bytes = 0.0, total = 0.0
        for row in queue.entries {
            guard let size = row.info?.size, size > 0, let progress = row.progress else { continue }
            total += Double(size)
            bytes += Double(size) * progress / 100
        }
        return total > 0 ? min(1, max(0, bytes / total)) : nil
    }

    func refresh(_ session: CompanionSession, keepTail: Bool = false) async {
        guard session.hasInbox else { return }
        async let update: Void = updateQueue(session)
        await recent.load(TVActivityQuery(), session: session, keepTail: keepTail)
        await update
    }

    private func updateQueue(_ session: CompanionSession) async {
        if session.can("下载管理") { await queue.refresh(session) }
    }

    func monitor(_ session: CompanionSession) async {
        while !Task.isCancelled {
            await refresh(session, keepTail: true)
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

struct TVActivity: View {
    var target: Int? = nil
    var headerFocused = false
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(TVActivityStore.self) private var activity
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var filtered = TVActivityFeed()
    @State private var filter: RecentFilter = .all
    @State private var download: TVDownloadView = .queue
    @State private var sorting = QueueFilter()
    @State private var seeds = ActivityQueue(seeding: true)
    @State private var history = DownloadHistory()
    @State private var files: [ReviewFile] = []
    @State private var fileError: String?
    @State private var searching = false
    @State private var term = ""
    @State private var selected: TVActivityEntry.Selection?
    @State private var marking = false
    @State private var markError: String?
    @State private var undo: String?
    @State private var fetching = false
    @State private var request = UUID()
    @FocusState private var focus: String?
    @Namespace private var segment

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
        (activity.recent.page?.issues ?? 0) + (organize ? files.count : 0) + (downloads ? queue.extraIssues.count : 0)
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
            return history.items.filter { $0.matches(word) }.map(TVActivityEntry.history)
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
        if section == .issues && organize {
            entries += files.filter { word.isEmpty || $0.path.localizedCaseInsensitiveContains(word) }.map(TVActivityEntry.file)
        }
        return entries
    }

    private var waiting: Bool {
        if archive { return download == .seed ? !seeds.loaded && seeds.fetching : history.loading && !history.loaded }
        let needQueue = downloads && (target != nil || section != .recent) && !queue.loaded && queue.error == nil
        let needFeed = usesRecords && (feed.query != query || (feed.page == nil && feed.error == nil))
        return fetching || needQueue || needFeed
    }

    private var issue: String? {
        if let markError { return markError }
        if archive { return download == .seed ? seeds.error : history.error }
        if usesRecords, feed.query == query, let error = feed.error { return error }
        if downloads, target != nil || section != .recent, let error = queue.error { return error }
        return section == .issues ? fileError : nil
    }

    private var empty: String {
        if target != nil { return "暂未找到这条任务，请稍后刷新。" }
        if !word.isEmpty || (section == .downloads && sorting.state != "") { return "没有匹配的结果" }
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

    var body: some View {
        let items = rows
        let chosen = selected == nil ? items.first : selected?.resolve(in: items)
        VStack(alignment: .leading, spacing: 16) {
            toolbar
            if let issue, !items.isEmpty {
                Text(issue).font(.system(size: 25)).foregroundStyle(Cinema.accent)
            } else if usesRecords, feed.query == query, !word.isEmpty, let notice = feed.page?.searchNotice {
                Text(notice).font(.system(size: 25)).foregroundStyle(Cinema.quiet)
            }
            if items.isEmpty && !hasMore {
                if let issue { TVMessage(text: issue) { Task { await refresh() } } }
                else if waiting { CinemaLoading(target != nil ? "正在核对任务" : "正在读取动态") }
                else { TVMessage(text: empty) }
            } else {
                HStack(alignment: .top, spacing: 40) {
                    list(items, selectedID: chosen?.id)
                        .frame(width: 762)
                    if let chosen {
                        TVActivityDetail(entry: chosen, linked: matchingRecord(chosen), queue: liveQueue,
                                         mark: mark, marking: marking, open: open)
                            .id(chosen.id)
                    } else {
                        TVMessage(text: "这条任务的状态已更新，请重新选择。")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: headerFocused) {
            // The toolbar's search and filter buttons are directly below the main tab.
            // Enter the selected section first so a second Down reaches its records.
            if active, target == nil, !headerFocused { focus = "section.\(section)" }
        }
        .onChange(of: focus) {
            if active, let focus, let row = items.first(where: { $0.id == focus }) { selected = row.selection }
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
        .onChange(of: items.first?.id, initial: true) {
            if target != nil, active, let row = items.first {
                selected = row.selection
                focus = row.id
            }
        }
        .task(id: active ? requestVisit : nil) {
            guard active else { return }
            if target != nil { await refresh() }
            else { await loadSection() }
            guard usesRecords, feed === filtered else { return }
            let current = query
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(target == nil ? 25 : 8)) } catch { return }
                guard active, current == query else { return }
                await filtered.load(current, session: session, keepTail: true)
            }
        }
        .onChange(of: queue.entries.compactMap { $0.info?.activity }) { previous, current in
            guard active, !archive else { return }
            if let target {
                guard previous.contains(target), !current.contains(target) else { return }
            } else {
                guard section == .downloads, !Set(previous).isSubset(of: current) else { return }
            }
            let request = query
            Task { await filtered.load(request, session: session, keepTail: true) }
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
            if let id = entry.taskID, target == nil { nav.push(.activity(id)) }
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
        async let refresh: Void = activity.refresh(session)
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
                await history.load(session, scope: scope)
            } else {
                if !seeds.loaded && queue.client != seeds.client { seeds = ActivityQueue(client: queue.client, seeding: true) }
                await seeds.refresh(session)
            }
        } else {
            async let files: Void = loadFiles()
            if usesRecords && feed !== activity.recent {
                await filtered.load(query, session: session)
            }
            await files
        }
    }

    private func loadFiles() async {
        guard target == nil, organize, word.isEmpty else { return }
        do {
            let result: ReviewResponse.Payload = try await session.api.companion("activity/unmatched")
            guard !Task.isCancelled, organize else { return }
            files = result.items
            fileError = nil
        } catch {
            if !Task.isCancelled { fileError = error.displayMessage }
        }
    }

    private func mark(_ entry: TVActivityEntry? = nil) {
        guard !marking else { return }
        let source = feed
        let filter = query
        marking = true
        markError = nil
        Task {
            defer { marking = false }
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
                await activity.recent.load(TVActivityQuery(), session: session)
                if source !== activity.recent && source.query == filter {
                    await source.load(filter, session: session)
                }
                if filter == query, let selected, selected.resolve(in: rows) == nil { self.selected = nil }
            } catch { markError = error.displayMessage }
        }
    }
}

private extension TVActivity {
    var toolbar: some View {
        HStack(spacing: 18) {
            if target != nil {
                TVHeading(title: "任务详情")
            } else {
                HStack(spacing: 8) {
                    ForEach(InboxSection.available(downloads: downloads), id: \.self) { option in
                        let number = option == .recent ? session.unread : option == .downloads ? queue.entries.count : issueCount
                        Button {
                            guard section != option else { return }
                            resetFilters()
                            activity.section = option
                        } label: {
                            HStack(spacing: 10) {
                                Text(option.rawValue)
                                if number > 0 {
                                    Text(String(number)).font(.system(size: 23, weight: .medium)).monospacedDigit()
                                        .contentTransition(reduced ? .identity : .numericText())
                                        .animation(TVMotion.change(reduced), value: number)
                                }
                            }
                        }
                        .buttonStyle(TVActivityTab(active: section == option, namespace: segment))
                        .focused($focus, equals: "section.\(option)")
                        .accessibilityIdentifier("activity.section.\(option)")
                        .accessibilityValue(option == .recent ? "\(number) 条未读" : "\(number) 项")
                    }
                }
                .animation(TVMotion.change(reduced), value: section)
                .focusSection()
                Spacer(minLength: 8)
                if searching {
                    TextField(archive ? "搜索已加载的记录" : "搜索动态", text: $term)
                        .focused($focus, equals: "search").frame(maxWidth: 520).accessibilityIdentifier("activity.term")
                } else {
                    tools
                }
                Button(searching ? "关闭搜索" : "搜索动态", systemImage: searching ? "xmark" : "magnifyingglass") {
                    searching.toggle()
                    term = ""
                    if searching { focus = "search" }
                }
                .labelStyle(.iconOnly).buttonStyle(TVButton(zoom: false))
                .accessibilityIdentifier("activity.search")
            }
            Button {
                Task { await refresh() }
            } label: {
                if fetching && !rows.isEmpty { CinemaLoading("正在刷新", iconOnly: true) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(TVButton(zoom: false)).accessibilityLabel("刷新动态")
            .accessibilityIdentifier("activity.refresh")
        }
        .frame(minHeight: 72)
        .padding(.horizontal, 12)
    }

    @ViewBuilder var tools: some View {
        if section == .recent {
            Menu {
                ForEach(RecentFilter.allCases.filter { $0 != .watchable || session.watchableActivity }, id: \.self) { value in
                    Button(value.title) { filter = value }
                }
            } label: { Label(filter.title, systemImage: "line.3.horizontal.decrease") }
            .accessibilityIdentifier("activity.filter")
            if undo != nil || (session.unread > 0 && feed.page != nil) {
                Button(undo == nil ? "全部已读" : "撤销已读", systemImage: undo == nil ? "checkmark.circle" : "arrow.uturn.backward") {
                    mark()
                }.buttonStyle(TVButton(zoom: false))
                    .accessibilityIdentifier("activity.markAll")
            }
        } else if section == .downloads {
            if session.sharedDownloads {
                Menu {
                    ForEach(TVDownloadView.allCases, id: \.self) { view in
                        Button(view.rawValue) {
                            guard download != view else { return }
                            selected = nil
                            download = view
                        }
                    }
                } label: { Label(download.rawValue, systemImage: "tray.full") }
                .accessibilityIdentifier("activity.archive")
            }
            if !archive && (!queue.entries.isEmpty || !sorting.state.isEmpty || sorting.orderTitle != nil) {
                Menu {
                    Button("全部状态") { sorting.state = ""; selected = nil }
                    ForEach(Array(Set(queue.entries.map(\.stateText))).sorted(), id: \.self) { title in
                        Button(title) { sorting.state = title; selected = nil }
                    }
                    Section("排序") {
                        ForEach(QueueFilter.Sort.allCases, id: \.self) { key in
                            Button(sorting.sort == key ? sorting.orderTitle ?? key.rawValue : key.rawValue) {
                                sorting.order(by: key)
                            }
                        }
                    }
                } label: {
                    Label(sorting.state.filmText ?? sorting.orderTitle ?? "筛选与排序", systemImage: "arrow.up.arrow.down")
                }.accessibilityIdentifier("activity.sort")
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
                    Text(liveQueue.clients.first { $0.id == liveQueue.client }?.label ?? "下载器").lineLimit(1)
                }
            }
        }
    }

    var hasMore: Bool {
        guard target == nil else { return false }
        if archive { return download == .seed ? seeds.page > 1 || seeds.more : history.more }
        return usesRecords && feed.query == query && feed.before != nil && (section != .downloads || sorting.state.isEmpty)
    }

    func heading(_ item: TVActivityEntry) -> String? {
        guard target == nil else { return nil }
        switch item {
        case .release: return "热门上线"
        case .file: return "待识别文件"
        case .history: return download.rawValue
        case .transfer:
            if section == .issues { return "下载异常" }
            if archive { return "做种 · 第 \(seeds.page) 页" }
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

    func list(_ items: [TVActivityEntry], selectedID: String?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if let heading = heading(item), index == 0 || heading != self.heading(items[index - 1]) {
                        Text(heading).font(Cinema.heading(30)).foregroundStyle(Cinema.quiet)
                            .padding(.top, index == 0 ? 0 : 16).padding(.leading, 16)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Button {
                        selected = item.selection
                        open(item)
                    } label: {
                        TVActivityRow(entry: item, selected: item.id == selectedID)
                    }
                    .buttonStyle(TVActivityRowStyle(selected: selectedID == item.id))
                    .focused($focus, equals: item.id)
                    .accessibilityIdentifier("activity." + item.id)
                    .accessibilityValue(item.unread ? "未读" : "")
                }
                if hasMore { moreButton }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .id(visit)
        .focusSection()
    }

    @ViewBuilder var moreButton: some View {
        if archive && download == .seed {
            HStack {
                if seeds.page > 1 { Button("上一页") { changeSeedPage(-1) } }
                if seeds.more { Button("下一页") { changeSeedPage(1) } }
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
                        await feed.load(query, session: session, next: true)
                    }
                    if active, current == visit, let added = rows.first(where: { !previous.contains($0.id) }) {
                        focus = added.id
                    }
                }
            } label: {
                if archive ? history.loading : feed.appending && feed.loading {
                    CinemaLoading("正在加载更多")
                } else {
                    Text(!archive && feed.pageError != nil ? "加载失败，重试本页" : "更早的记录")
                }
            }.buttonStyle(TVButton(zoom: false)).accessibilityIdentifier("activity.more")
        }
    }

    func changeSeedPage(_ offset: Int) {
        guard !seeds.fetching else { return }
        Task {
            await seeds.refresh(session, page: seeds.page + offset)
            if seeds.error == nil && active && download == .seed {
                selected = nil
                focus = rows.first?.id
            }
        }
    }
}
