import SwiftUI

extension InboxItem {
    var summary: String {
        switch state {
        case "running":
            if let time = live?.at, Date().timeIntervalSince1970 - time > 60 { return "等待下载器更新" }
            return filmLine(
                progress.map { "\(Int($0))%" },
                live.map { ByteCountFormatter.string(fromByteCount: Int64($0.speed), countStyle: .file) + "/s" })
        case "awaiting": return "订阅已命中，等待开始下载"
        case "missing" where canHandleMissing == true: return "标记后移出「待处理」，保留记录和文件"
        case "missing": return "任务已离开队列，完成状态待核对"
        case "unlinked": return "下载器未返回可核对的编号"
        case "complete": return delivery == "save" ? "仅下载，文件保留在下载目录" : "等待整理"
        case "sorted": return "等待媒体库确认"
        case "ready": return events.first?.detail?.filmText ?? "媒体库已确认"
        case "conflict": return "目标文件已存在"
        default: return events.first?.detail?.filmText ?? (client ?? "")
        }
    }
}

// Unmount inactive controls after the reveal so hidden text fields cannot keep keyboard focus.
private struct ActivityReveal: ViewModifier {
    let expanded: Bool

    func body(content: Content) -> some View { content.cinemaReveal(expanded) }

    static let transition = AnyTransition.modifier(
        active: ActivityReveal(expanded: false), identity: ActivityReveal(expanded: true))
}

struct ActivityInbox: View {
    let session: CompanionSession
    let review: ReviewInbox
    @State private var queue = ActivityQueue()
    @State private var queueFilter = QueueFilter()
    @State private var section = InboxSection.recent
    @State private var downloadTab = DownloadTab.queue
    @State private var adding = false
    @State private var page: InboxPage?
    @State private var releases: [ReleaseAlert] = []
    @State private var showReleaseSettings = false
    @State private var releaseDetail: CompanionFilm?
    @State private var releaseSubscription: SubscriptionRequest?
    @State private var items: [InboxItem] = []
    @State private var selected: InboxEntry.ID?
    @State private var selectedByCover = false
    @State private var coverStage = CoverStage<BannerData>()
    @State private var filter = RecentFilter.all
    @State private var oldestFirst = false
    @State private var ticketCount: Int?
    @State private var term = ""
    @State private var find = false
    @State private var undo: String?
    private struct Failure {
        let message: String
        var append = false
    }
    @State private var error: Failure?
    @State private var loading: CinemaListLoad?
    @State private var updating = false
    @State private var requestID = UUID()
    @State private var issues = 0
    @Environment(\.cinemaMotion) private var motion
    @Environment(\.scenePhase) private var phase

    private var downloads: Bool { session.can("下载管理") }
    private var organize: Bool { session.can("媒体整理") }
    private var searchTerm: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchPrompt: String {
        if browsingArchive { return downloadTab == .seed ? "搜索本页做种任务" : "搜索已加载的记录" }
        let aliases = session.can("我的媒体库") && (section != .downloads || session.can("资源搜索"))
        if section == .issues { return aliases ? "片名、别名或文件名" : "片名或文件名" }
        return aliases ? "片名、别名、年份或集数" : "片名、年份或集数"
    }
    private var query: [String] {
        [section == .recent ? filter.rawValue : section == .downloads ? "completed" : "issues", searchTerm,
         ticketList && oldestFirst ? "oldest" : "latest"]
    }
    private var ticketList: Bool { section == .recent && filter == .watched && session.movieTickets }
    private var files: [ReviewFile] {
        guard organize else { return [] }
        let word = searchTerm
        return review.files.filter { word.isEmpty || $0.path.localizedCaseInsensitiveContains(word) }
    }
    private var issueCount: Int {
        issues + (organize ? review.files.count : 0) + (downloads ? queue.extraIssues.count : 0)
    }
    private var transfers: [QueueTransfer] {
        guard downloads, section != .recent else { return [] }
        let word = searchTerm
        let keys = page?.queueKeys ?? []
        if section == .downloads { return queueFilter.apply(queue.entries, term: word, filmKeys: keys) }
        return queue.extraIssues.filter { $0.matches(word, filmKeys: keys) }
    }
    private func entries(for transfers: [QueueTransfer]) -> [InboxEntry] {
        let jobs = transfers.map(InboxEntry.transfer)
        let records = items.map(InboxEntry.record)
        return jobs + records + (section == .issues ? files.map(InboxEntry.file) : [])
    }

    private var browsingArchive: Bool {
        section == .downloads && session.sharedDownloads && downloadTab != .queue
    }

    var body: some View {
        Group {
            if browsingArchive {
                SharedDownloads(session: session, tab: downloadTab, client: queue.client, term: searchTerm) {
                    navigation
                }
            } else {
                inbox
            }
        }
        .sheet(isPresented: $adding) {
            if session.sharedDownloads {
                ManualDownload(session: session) { client in
                    adding = false
                    downloadTab = .queue
                    queueFilter = QueueFilter()
                    find = false
                    term = ""
                    selected = nil
                    if queue.client != client { queue = ActivityQueue(client: client) }
                    Task { await queue.refresh(session) }
                }
            }
        }
        // Keep sheets alive when reading the last notice removes it from the unread list.
        .sheet(item: $releaseDetail) { MovieSheet(session: session, film: $0) }
        .sheet(item: $releaseSubscription) { request in
            SubscriptionEditor(session: session, request: request, wide: false) {
                releaseSubscription = nil
                session.changed()
            }
        }
        .sheet(isPresented: $showReleaseSettings) {
            NavigationStack {
                ScrollView {
                    ActivitySettings(session: session).padding(20)
                }
                .background(Cinema.paper)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showReleaseSettings = false }
                    }
                }
            }.presentationDetents([.medium, .large])
        }
        .onChange(of: session.sharedDownloads) {
            if !session.sharedDownloads { downloadTab = .queue; adding = false }
        }
        .onChange(of: downloadTab) {
            selected = nil
            find = false
            term = ""
        }
    }

    @ViewBuilder private var navigation: some View {
        header
        sections
        VStack(spacing: 0) {
            if section == .downloads && session.sharedDownloads {
                FilmFilters(entries: DownloadTab.allCases.map { ($0.rawValue, $0.rawValue) },
                            selection: Binding(get: { downloadTab.rawValue },
                                               set: { downloadTab = DownloadTab(rawValue: $0) ?? .queue }))
                    .transition(ActivityReveal.transition)
            }
        }
        .animation(CinemaDisclosure.motion(reduceMotion: motion.reduced), value: section == .downloads)
    }

    private var inbox: some View {
        let jobs = transfers
        let entries = entries(for: jobs)
        return CompanionColumns(items: entries, selected: $selected, compactSheet: true,
                                fullWidthWhenEmpty: !releases.isEmpty) { current in
            VStack(spacing: 0) {
                navigation
                ZStack(alignment: .top) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if section == .recent { recentFilter }
                            if let notice = page?.searchNotice, !searchTerm.isEmpty, error == nil {
                                Text(notice).font(.footnote).foregroundStyle(Cinema.quiet).padding(.horizontal, 14)
                            }
                            if section != .recent && downloads { queueRows(jobs, current: current) }
                            if section == .recent, session.releaseAlerts, !releases.isEmpty {
                                ReleaseAlertList(session: session, alerts: releases, open: openRelease)
                                    .id(query)
                                if let first = items.first { heading(day(first)) }
                            }
                            records(current)
                            if section == .issues && organize { fileRows(current) }
                            if entries.isEmpty && releases.isEmpty { feedback }
                        }.padding(.horizontal, 6).padding(.bottom, 16)
                    }
                    .id(section)
                    .scrollDismissesKeyboard(.interactively)
                    .refreshable { await refresh(pulled: true) }
                    .transition(.identity)
                }
                .clipped()
            }
        } detail: { entry, wide in
            let content = detail(entry, wide: wide)
            if wide {
                content
            } else if case .record(let item) = entry, item.ticket != nil {
                content.presentationBackground(Cinema.paper)
                    .presentationDragIndicator(.visible).presentationDetents([.large])
            } else if case .file = entry {
                content.presentationBackground(Cinema.paper)
                    .presentationDragIndicator(.visible).presentationDetents([.large])
            } else {
                content.detailSheet()
            }
        }
        .modifier(BannerPreload(session: session, rows: entries, selected: selected) { entry in
            switch entry {
            case .record(let item): .record(item, session: session)
            case .transfer(let job): .job(job, session: session)
            case .file: nil
            }
        })
        .task(id: query + [String(session.activityTools), String(session.releaseAlerts), String(session.watchedActivity)]) {
            page = nil
            ticketCount = nil
            releases = []
            items = []
            error = nil
            requestID = UUID()
            loading = .initial
            if !searchTerm.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { await load() }
        }
        .task(id: [phase == .active, downloads, organize, session.activityTools, section == .downloads, section == .issues]) {
            guard phase == .active else { return }
            if !downloads {
                queue.clear()
                if section == .downloads { switchTo(.recent) }
            }
            await refreshTools()
            var ticks = 0
            while !Task.isCancelled {
                let interval = section == .downloads ? 4 : 15
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                ticks += interval
                if downloads && !queue.fetching && queue.busy.isEmpty { await queue.refresh(session) }
                if ticks >= 15 {
                    ticks = 0
                    if organize && !review.loading { await loadFiles() }
                    if loading == nil && !updating && (selected == nil || section == .downloads) && items.count <= 50 {
                        await load()
                    }
                }
            }
        }
        .onChange(of: session.revision) { Task { await load(keep: true) } }
        .onChange(of: session.changes) {
            Task {
                await load(keep: section == .recent)
                if organize && section == .issues { await loadFiles() }
            }
        }
        .onChange(of: selected) { old, new in
            if case .record = old, new == nil { Task { await load() } }
        }
        .onChange(of: queueFilter.state) {
            if section == .downloads, case .transfer(let id) = selected, !jobs.contains(where: { $0.id == id }) {
                selected = nil
            }
        }
        .onChange(of: queue.entries.map(\.id)) { old, new in
            if case .transfer(let id) = selected, !new.contains(id) { selected = nil }
            // Only the server can say whether a vanished transfer actually finished.
            if section == .downloads, !Set(old).isSubset(of: new), loading == nil {
                Task { await load(keep: true) }
            }
        }
    }

    @ViewBuilder private func detail(_ entry: InboxEntry, wide: Bool) -> some View {
        switch entry {
        case .record(let item):
            let linked = downloads ? queue.entries.first { $0.info?.activity == item.id } : nil
            TaskRecord(
                session: session, initial: item, backTitle: nil,
                opened: !wide || (selected == entry.id && !selectedByCover),
                onOpenFilm: {
                    if selected != entry.id {
                        selectedByCover = true
                        selected = entry.id
                    }
                },
                showTransfer: linked.map { job in { switchTo(.downloads, job: job) } },
                coverStage: wide ? coverStage : nil
            ) { selected = nil }
        case .transfer(let task):
            if downloads {
                TransferDetail(session: session, queue: queue, id: task.id, coverStage: wide ? coverStage : nil) { selected = nil }
            }
        case .file(let file):
            if organize { ReviewFileSheet(file: file, baseURL: session.api.baseURL, embedded: wide) }
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            CompanionHeader(title: "动态") {
                if section == .recent && (session.releaseAlerts || session.watchedActivity) {
                    Button { showReleaseSettings = true } label: {
                        Image(systemName: "bell").frame(width: 44, height: 44)
                    }.accessibilityLabel("动态通知设置")
                }
                if section == .downloads && session.sharedDownloads && !queue.readOnly {
                    Button { adding = true } label: {
                        Image(systemName: "plus").frame(width: 44, height: 44)
                    }.accessibilityLabel("添加下载任务").disabled(!queue.busy.isEmpty)
                }
                if section == .downloads && downloads && !browsingArchive {
                    QueueMenus(filter: $queueFilter, rows: queue.entries, managed: session.activityTools,
                               sortable: !queue.readOnly)
                }
                if section == .recent, undo != nil || (page?.unread ?? 0) > 0 {
                    Button { Task { await markAll() } } label: {
                        Image(systemName: undo == nil ? "checkmark.circle" : "arrow.uturn.backward")
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel(undo == nil ? "全部已读" : "撤销已读")
                        .disabled(updating || page == nil)
                }
                Button {
                    find.toggle()
                    term = ""
                } label: {
                    Image(systemName: find ? "xmark" : "magnifyingglass")
                        .contentTransition(motion.text)
                        .animation(motion.change, value: find)
                        .frame(width: 36, height: 36).background(Cinema.wash, in: Circle())
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(find ? "取消搜索" : "搜索动态")
            }
            VStack(spacing: 0) {
                if find {
                    CompanionField(text: $term, placeholder: searchPrompt, autofocus: true)
                        .transition(ActivityReveal.transition)
                }
            }
            .animation(CinemaDisclosure.motion(reduceMotion: motion.reduced), value: find)
        }
        .onChange(of: term) {
            if find { selected = nil }
        }
    }

    private var sections: some View {
        Picker("动态栏目", selection: Binding(get: { section }, set: { switchTo($0) })) {
            ForEach(InboxSection.available(downloads: downloads), id: \.self) { value in
                let count = value == .issues ? issueCount : value == .downloads ? queue.entries.count : 0
                let suffix = value == .recent && session.unread > 0 ? " •" : (count > 0 ? " \(count)" : "")
                Text(value.rawValue + suffix).tag(value)
                    .accessibilityIdentifier("activity.section.\(value)")
            }
        }.pickerStyle(.segmented).padding(.horizontal, 18).padding(.vertical, 7)
    }

    private func switchTo(_ value: InboxSection, job: QueueTransfer? = nil) {
        guard section != value || job != nil else { return }
        if job != nil { queueFilter.state = "" }
        selected = job.map { .transfer($0.id) }
        selectedByCover = false
        section = value
        downloadTab = .queue
        items = []
        page = nil
        find = false
        term = ""
    }

    private var options: [RecentFilter] {
        RecentFilter.allCases.filter {
            ($0 != .watchable || session.watchableActivity) && ($0 != .watched || session.watchedActivity)
        }
    }

    @ViewBuilder private var recentFilter: some View {
        if session.movieTickets {
            CinemaFilter(items: options.map { ($0, $0 == .all ? "全部" : $0 == .unread ? "未读" : $0.title) },
                         selection: $filter)
            .padding(.horizontal, 10)
        }
        HStack {
            if ticketList {
                Text("观影票根").font(Cinema.heading(22))
                if let ticketCount { Text("\(ticketCount) 张").font(.caption).foregroundStyle(Cinema.quiet) }
            } else if let first = items.first { Text(day(first)).font(Cinema.heading(20)) }
            Spacer()
            if ticketList {
                Button("观看时间", systemImage: oldestFirst ? "arrow.up" : "arrow.down") {
                    selected = nil
                    oldestFirst.toggle()
                }
                .font(.footnote).foregroundStyle(Cinema.quiet).frame(minHeight: 44)
                .accessibilityValue(oldestFirst ? "最早在前" : "最新在前")
            } else if !session.movieTickets {
                Menu {
                    Picker("筛选动态", selection: $filter) {
                        ForEach(options, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(filter.title)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(.subheadline).foregroundStyle(Cinema.quiet).frame(minHeight: 44)
                }.accessibilityLabel("筛选动态").accessibilityValue(filter.title)
            }
        }.padding(.horizontal, 14).padding(.top, 6)
            .onChange(of: filter) { selected = nil }
            .onChange(of: session.watchableActivity) {
                if !session.watchableActivity && filter == .watchable { filter = .all }
            }
            .onChange(of: session.watchedActivity) {
                if !session.watchedActivity && filter == .watched { filter = .all }
            }
    }

    private func day(_ item: InboxItem) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(item.date) { return "今天" }
        if cal.isDateInYesterday(item.date) { return "昨天" }
        return item.date.formatted(.dateTime.month().day())
    }

    private func heading(_ name: String) -> some View {
        Text(name).font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
            .padding(.leading, 14).padding(.top, 17).padding(.bottom, 5)
    }

    @ViewBuilder private func queueRows(_ jobs: [QueueTransfer], current: InboxEntry.ID?) -> some View {
        if section == .downloads {
            HStack {
                if queue.clients.count > 1 {
                    Menu {
                        Picker("下载器", selection: Binding(get: { queue.client }, set: { id in
                            selected = nil
                            queueFilter = QueueFilter()
                            Task { await queue.selectClient(id, session: session) }
                        })) {
                            ForEach(queue.clients) { Text($0.label).tag($0.id) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(queue.clients.first { $0.id == queue.client }?.label ?? "下载队列")
                                .font(Cinema.heading(21))
                            Image(systemName: "chevron.down").font(.caption)
                        }.frame(minHeight: 44)
                    }.disabled(!queue.busy.isEmpty).accessibilityLabel("切换下载器")
                } else {
                    Text("下载队列").font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if queue.totalSpeed > 0 && searchTerm.isEmpty && queueFilter.state.isEmpty {
                    Label(QueueTransfer.speed(queue.totalSpeed), systemImage: "arrow.down")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Cinema.mark)
                }
            }.padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 5)
            if !queueFilter.state.isEmpty || queueFilter.sort != .original {
                HStack {
                    Text(filmLine(queueFilter.state, queueFilter.orderTitle, "\(jobs.count) 项"))
                        .foregroundStyle(Cinema.quiet)
                    Spacer()
                    Button("重置") { queueFilter = QueueFilter() }
                        .foregroundStyle(Cinema.accent).frame(minHeight: 44)
                }.font(.subheadline).padding(.horizontal, 14)
            }
        } else if !jobs.isEmpty { heading("下载异常") }
        if let message = queue.error, !queue.fetching {
            retry(message) { await queue.refresh(session) }
        } else if jobs.isEmpty && section == .downloads && queue.loaded && !items.isEmpty {
            Text(queueFilter.state.isEmpty && searchTerm.isEmpty ? "暂无下载任务" : "没有匹配的下载任务")
                .font(.subheadline).foregroundStyle(Cinema.quiet).padding()
        }
        ForEach(jobs) { job in
            TransferRow(job: job, session: session, queue: queue, selected: current == .transfer(job.id)) {
                selected = .transfer(job.id)
            }
            .overlay(alignment: .top) {
                if job.id != jobs.first?.id && current != .transfer(job.id) {
                    Divider().padding(.leading, 77).padding(.trailing, 14)
                }
            }
        }
    }

    @ViewBuilder private func records(_ current: InboxEntry.ID?) -> some View {
        if section == .downloads && !items.isEmpty { heading("最近完成") }
        if section == .issues && !items.isEmpty { heading("待核对任务") }
        let days = dayChanges
        ForEach(items) { item in
            if ticketList, item.ticket != nil {
                MovieTicketRow(session: session, item: item) {
                    selectedByCover = false
                    selected = .record(item.id)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if let date = days[item.id] { heading(date) }
                    HStack(spacing: 0) {
                        Button {
                            selectedByCover = false
                            selected = .record(item.id)
                        } label: {
                            ActivityRow(item: item, api: session.api, selected: current == .record(item.id),
                                        completed: section == .downloads)
                        }.buttonStyle(.plain).accessibilityIdentifier("activity.\(item.id)")
                        if section == .issues, downloads,
                           let job = queue.entries.first(where: { $0.info?.activity == item.id && $0.action == "retry" }) {
                            Button("重试") { Task { await queue.perform(job, session: session) } }
                                .frame(minWidth: 44, minHeight: 44).font(.subheadline)
                                .disabled(queue.busy.contains(job.id))
                                .accessibilityLabel("重试下载，" + item.title)
                        }
                    }
                }
            }
        }
        if loading == .more {
            CinemaLoading("正在加载更多").frame(maxWidth: .infinity).padding()
        } else if let error {
            if loading == nil {
                retry(error.message) { await load(next: error.append, retrying: true) }
            } else if loading == .initial && !items.isEmpty {
                CinemaLoading("正在加载动态").frame(maxWidth: .infinity).padding()
            }
        } else if page?.more == true && section != .downloads {
            Button("载入更多") { Task { await load(next: true) } }.padding().disabled(loading != nil)
        }
    }

    private var dayChanges: [Int: String] {
        guard section == .recent else { return [:] }
        var result: [Int: String] = [:]
        for (last, item) in zip(items, items.dropFirst()) where !Calendar.current.isDate(last.date, inSameDayAs: item.date) {
            result[item.id] = day(item)
        }
        return result
    }

    @ViewBuilder private func fileRows(_ current: InboxEntry.ID?) -> some View {
        if !files.isEmpty { heading("待确认文件") }
        if let message = review.error, !review.loading { retry(message) { await loadFiles() } }
        ForEach(files) { file in
            Button { selected = .file(file.id) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass").foregroundStyle(Cinema.accent)
                    Text(file.filename).font(.subheadline.weight(.medium)).lineLimit(3)
                    Spacer()
                    Text("核对").font(.footnote).foregroundStyle(Cinema.accent)
                }.padding(14).contentShape(Rectangle())
                    .background(current == .file(file.id) ? Cinema.wash : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var feedback: some View {
        let showQueue = section != .recent && downloads
        let showFiles = section == .issues && organize
        let failed = (error != nil && loading == nil) || (showQueue && queue.error != nil) || (showFiles && review.error != nil)
        if !failed {
            if loading == .initial || (showQueue && !queue.loaded) || (showFiles && review.loading) {
                CinemaLoading(section == .downloads ? "正在读取下载队列" : "正在加载动态")
                    .frame(maxWidth: .infinity).padding()
            } else if loading == nil && (page != nil || (section == .downloads && !session.activityTools))
                        && (searchTerm.isEmpty || page?.searchNotice == nil) {
                let empty = section == .issues ? "没有待处理事项" : section == .downloads ? "暂无下载任务"
                    : filter == .watchable ? "暂无可观看的影片或剧集"
                    : filter == .watched ? "暂无已看完的电影" : "暂无相关动态"
                let filtered = !searchTerm.isEmpty || (section == .downloads && !queueFilter.state.isEmpty)
                ContentUnavailableView(filtered ? "没有匹配的结果" : empty, systemImage: "tray")
                if section == .recent && filter == .watched && !filtered {
                    Button("观影动态设置") { showReleaseSettings = true }
                        .foregroundStyle(Cinema.accent).frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
    }

    private func retry(_ text: String, work: @escaping @MainActor () async -> Void) -> some View {
        ServerNotice(message: text, retry: work).padding()
    }

    private func loadFiles() async {
        if organize { await review.load(personal: session.activityTools ? session.api : nil) }
    }

    private func refreshTools() async {
        async let transfers: Void = queue.refresh(session)
        async let files: Void = loadFiles()
        _ = await (transfers, files)
    }

    private func refresh(pulled: Bool) async {
        async let tools: Void = refreshTools()
        await load(pulled: pulled)
        await tools
    }

    private func openRelease(_ alert: ReleaseAlert, subscribe: Bool) {
        let film = alert.film
        if subscribe, let mid = film.mediaID {
            releaseSubscription = SubscriptionRequest(film: film, mediaID: mid, season: film.seasonNumber)
        } else {
            releaseDetail = film
        }
        guard alert.unread else { return }
        Task {
            do { _ = try await session.mark("release", releases: [alert.id]) }
            catch { self.error = Failure(message: error.displayMessage) }
        }
    }

    private func markAll() async {
        guard let page, !updating else { return }
        updating = true
        defer { updating = false }
        do {
            undo = try await session.mark(undo == nil ? "all" : "undo", at: page.revision, batch: undo,
                                          releases: undo == nil ? page.releaseUnread : nil)
            selected = nil
            await load()
        } catch { self.error = Failure(message: error.displayMessage) }
    }

    private func load(next: Bool = false, keep: Bool = false, pulled: Bool = false, retrying: Bool = false) async {
        let id = UUID()
        requestID = id
        let key = query
        var fields = ["tab": key[0], "q": key[1]]
        if key[2] == "oldest" { fields["oldest"] = "1" }
        if !key[1].isEmpty, section != .recent, downloads, session.can("我的媒体库"), session.can("资源搜索") {
            fields["queue"] = "1"
        }
        if next, let last = items.last { fields["before"] = String(last.revision) }
        loading = CinemaListLoad(next: next, refreshing: pulled || (!retrying && page != nil))
        defer { if requestID == id { loading = nil } }
        if section == .downloads && (!session.activityTools || !downloads) { return }
        do {
            let result: InboxPage = try await session.api.companion("activity", query: session.activityQuery(fields))
            guard !Task.isCancelled, requestID == id, key == query else { return }
            var updated = next ? items : []
            var keys = Set(updated.map(\.id))
            updated.append(contentsOf: result.items.filter { keys.insert($0.id).inserted })
            if keep, case .record(let recordID) = selected, !keys.contains(recordID),
                let item = items.first(where: { $0.id == recordID }) {
                updated.insert(item, at: 0)
            }
            items = updated
            if !next { releases = result.releases ?? []; ticketCount = result.ticketCount }
            page = result
            issues = result.issues
            session.observe(result)
            error = nil
        } catch {
            if !Task.isCancelled, !error.isRequestCancellation, requestID == id, key == query {
                self.error = Failure(message: error.listMessage, append: next)
            }
        }
    }
}

private struct ReleaseAlertList: View {
    let session: CompanionSession
    let alerts: [ReleaseAlert]
    let open: (ReleaseAlert, Bool) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("热门上线").font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                .padding(.top, 17).padding(.bottom, 5)
            ForEach(alerts.prefix(3)) { row($0) }
            if alerts.count > 3 {
                CinemaDisclosureButton(expanded: $expanded, title: expanded ? "收起" : "查看其余 \(alerts.count - 3) 部",
                                       alignment: .leading)
                VStack(spacing: 0) {
                    ForEach(alerts.dropFirst(3)) { row($0) }
                }.cinemaReveal(expanded)
            }
        }
        .padding(.horizontal, 14)
    }

    private func row(_ alert: ReleaseAlert) -> some View {
        let film = alert.film
        return HStack(spacing: 10) {
            Button {
                open(alert, false)
            } label: {
                HStack(spacing: 12) {
                    ActivityPoster(api: session.api, path: film.image, width: 40)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(film.title).font(.headline)
                        Text(alert.subtitle).font(.subheadline).foregroundStyle(Cinema.quiet)
                    }.multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .leading) {
                    if alert.unread { Circle().fill(Cinema.vermilion).frame(width: 6, height: 6).offset(x: -11) }
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(alert.unread ? "未读" : "已读")
            if film.mediaID != nil {
                Button {
                    open(alert, true)
                } label: {
                    Text("订阅").font(.subheadline.weight(.medium)).frame(minWidth: 44, minHeight: 44)
                }.foregroundStyle(Cinema.accent).accessibilityLabel("订阅" + film.title)
            }
        }.padding(.vertical, 10)
    }

}

struct QueueMenus: View {
    @Binding var filter: QueueFilter
    let rows: [QueueTransfer]
    let managed: Bool
    var sortable = true

    private var states: [String] {
        var values = Set(rows.map(\.stateText))
        if !filter.state.isEmpty { values.insert(filter.state) }
        return values.sorted()
    }

    private var keys: [QueueFilter.Sort] {
        guard managed else { return [.original, .progress] }
        return QueueFilter.Sort.allCases.filter { key in
            key != .position || filter.sort == key || rows.contains { $0.info?.queuePosition != nil }
        }
    }

    var body: some View {
        Menu {
            Picker("筛选状态", selection: $filter.state) {
                Text("全部").tag("")
                ForEach(states, id: \.self) { Text($0).tag($0) }
            }
        } label: {
            icon("line.3.horizontal.decrease", active: !filter.state.isEmpty)
        }.accessibilityLabel("筛选状态").accessibilityValue(filter.state.filmText ?? "全部")
            .accessibilityIdentifier("queue.filter")
        if sortable { sortMenu }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(keys, id: \.self) { key in
                Button { filter.order(by: key) } label: {
                    if key == filter.sort {
                        Label(key.rawValue, systemImage: key == .original ? "checkmark" :
                                filter.ascending ? "arrow.up" : "arrow.down")
                    } else { Text(key.rawValue) }
                }
            }
        } label: {
            icon("arrow.up.arrow.down", active: filter.sort != .original)
        }.accessibilityLabel("任务排序").accessibilityValue(filter.orderTitle ?? "默认")
            .accessibilityHint("再次选择同一项可切换升序或降序")
            .accessibilityIdentifier("queue.sort")
    }

    private func icon(_ name: String, active: Bool) -> some View {
        Image(systemName: name).foregroundStyle(active ? Cinema.accent : Cinema.quiet)
            .frame(width: 36, height: 36).background(Cinema.wash, in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

struct ActivityPoster: View {
    let api: NastoolAPIClient
    let path: String?
    let width: CGFloat

    var body: some View {
        Group {
            if let image = path?.filmText {
                HomeAuthenticatedRemoteImage(path: image, baseURL: api.baseURL, api: api)
            } else {
                ZStack {
                    Cinema.wash
                    Image(systemName: "film").font(.body).foregroundStyle(Cinema.quiet)
                }
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
    }
}

struct ActivityRow: View {
    @Environment(\.cinemaMotion) private var motion
    let item: InboxItem
    let api: NastoolAPIClient
    let selected: Bool
    let completed: Bool
    var inset: CGFloat = 14

    var body: some View {
        HStack(spacing: 13) {
            ActivityPoster(api: api, path: item.image, width: 50)
            VStack(alignment: .leading, spacing: 6) {
                MediaRowTitle(title: item.title)
                metadata
                if let formats = item.listFormats { FilmListFormats(formats: formats) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Cinema.quiet).accessibilityHidden(true)
        }.padding(.vertical, 10).padding(.horizontal, inset)
            .background { MediaRowSelection(selected: selected) }
            .overlay(alignment: .leading) {
                Circle().fill(Cinema.vermilion).frame(width: 6, height: 6).padding(.leading, 2)
                    .opacity(item.unread ? 1 : 0)
                    .animation(motion.change, value: item.unread)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle()).accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(item.unread ? "未读" : "已读")
    }

    private var metadata: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                reference
                status
                Spacer(minLength: 0)
                timestamp
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    reference
                    Spacer(minLength: 6)
                    timestamp
                }
                status
            }
        }.font(.footnote.monospacedDigit()).foregroundStyle(Cinema.quiet)
    }

    @ViewBuilder private var reference: some View {
        if let reference = item.episode?.filmText ?? item.year?.filmText { Text(reference) }
    }

    @ViewBuilder private var timestamp: some View {
        if item.ticket != nil {
            Text("查看票根").foregroundStyle(Cinema.accent)
        } else if completed && !Calendar.current.isDateInToday(item.date) {
            Text(item.date, format: .dateTime.month().day().locale(Locale(identifier: "zh_CN")))
        } else {
            Text(item.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
    }

    private var status: some View {
        HStack(spacing: 5) {
            StageMark(state: item.state, progress: item.progress).accessibilityHidden(true)
            Text(filmLine(item.statusTitle, item.torrentChoices != nil ? "下载识别" : item.shared == true ? "共享订阅" : nil))
                .foregroundStyle(StageMark.isFailure(item.state) ? Cinema.failure : Cinema.quiet)
                .contentTransition(motion.text)
                .animation(motion.change, value: item.statusTitle)
            if item.ticket != nil {
                Text(item.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            }
        }
    }
}
