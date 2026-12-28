import SwiftUI

enum DownloadTab: String, CaseIterable {
    case queue = "队列", seed = "做种", history = "历史"
}

@MainActor @Observable
final class DownloadHistory {
    enum Scope: String, CaseIterable {
        case tasks = "任务记录", submissions = "提交记录"
    }
    struct Page: Decodable {
        let items: [QueueTransfer]
        let more: Bool
    }

    private(set) var items: [QueueTransfer] = []
    private(set) var more = false
    private(set) var loading = false
    private(set) var error: String?
    private(set) var loaded = false
    private var scope: Scope?
    private var page = 0
    private var generation = 0

    func load(_ session: CompanionSession, scope target: Scope, next: Bool = false) async {
        guard session.sharedDownloads else { return }
        if next && (loading || !more || scope != target) { return }
        if target != scope {
            scope = target
            items = []
            page = 0
            loaded = false
            more = false
        }
        generation += 1
        let version = generation
        loading = true
        error = nil
        defer { if generation == version { loading = false } }
        let number = next ? page + 1 : 1
        var query = ["page": String(number)]
        if target == .tasks {
            query = ["scope": "tasks"]
            if next, let cursor = items.last?.info?.activity { query["before"] = String(cursor) }
        }
        do {
            let result: Page = try await session.api.companion("downloads/history", query: query)
            guard !Task.isCancelled, version == generation, session.sharedDownloads else { return }
            var seen = Set<String>()
            items = ((next ? items : []) + result.items).filter { seen.insert($0.id).inserted }
            more = result.more && !result.items.isEmpty && (target != .tasks || items.last?.info?.activity != nil)
            page = number
            loaded = true
        } catch {
            guard !Task.isCancelled, version == generation else { return }
            self.error = error.displayMessage
        }
    }
}

#if os(iOS)
struct SharedDownloads<Header: View>: View {
    let session: CompanionSession
    let tab: DownloadTab
    let client: String
    let term: String
    @ViewBuilder let header: () -> Header
    @State private var seeds = ActivityQueue(seeding: true)
    @State private var history = DownloadHistory()
    @State private var scope = DownloadHistory.Scope.tasks
    @State private var selected: String?
    @State private var coverStage = CoverStage<BannerData>()
    @Environment(\.scenePhase) private var phase

    private var seeding: Bool { tab == .seed }
    private var loading: Bool { seeding ? seeds.fetching : history.loading }
    private var loaded: Bool { seeding ? seeds.loaded : history.loaded }
    private var error: String? { seeding ? seeds.error : history.error }
    private var rows: [QueueTransfer] {
        if seeding { return seeds.entries.filter { $0.matches(term) } }
        return history.items.filter {
            term.isEmpty || filmLine($0.title, $0.task.name, $0.task.year, $0.info?.site, $0.info?.client,
                                     $0.info?.date, $0.info?.stage.map(InboxItem.label))
                .localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        let jobs = rows
        CompanionColumns(items: jobs, selected: $selected, compactSheet: true) { current in
            VStack(spacing: 0) {
                header()
                controls
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(jobs) { job in
                            if seeding {
                                TransferRow(job: job, session: session, queue: seeds, selected: current == job.id) {
                                    selected = job.id
                                }
                            } else {
                                historyRow(job, active: current == job.id)
                            }
                        }
                        if loading && (jobs.isEmpty || !seeding) {
                            CinemaLoading(seeding ? "正在读取做种任务" : "正在读取历史").padding()
                        } else if !loading, let error {
                            VStack(alignment: .leading) {
                                Text(error).foregroundStyle(Cinema.quiet)
                                Button("重试") { Task { await refresh() } }.frame(minHeight: 44)
                            }.padding()
                        } else if loaded && jobs.isEmpty && !loading {
                            Text(term.isEmpty ? (seeding ? "暂无做种任务" : "暂无历史记录") : "没有匹配的记录")
                                .foregroundStyle(Cinema.quiet).padding()
                        }
                        if !seeding && history.more && !loading && error == nil {
                            Button("显示更多") {
                                Task { await history.load(session, scope: scope, next: true) }
                            }.frame(maxWidth: .infinity, minHeight: 48)
                        }
                    }.padding(.horizontal, 6).padding(.bottom, 16)
                }
                .id(seeding ? String(seeds.page) + seeds.client : scope.rawValue)
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await refresh() }
            }
        } detail: { job, wide in
            let content = detail(job, wide: wide)
            if wide { content } else { content.detailSheet() }
        }
        .modifier(BannerPreload(session: session, rows: jobs, selected: selected) { .job($0, session: session) })
        .task(id: [tab.rawValue, scope.rawValue, String(phase == .active)]) {
            guard phase == .active else { return }
            if seeding && !seeds.loaded { seeds = ActivityQueue(client: client, seeding: true) }
            await refresh()
        }
        .onChange(of: tab) { selected = nil }
        .onChange(of: scope) { selected = nil }
        .onChange(of: term) { selected = nil }
        .onChange(of: jobs.map(\.id)) { _, ids in
            if let selected, !ids.contains(selected) { self.selected = nil }
        }
    }

    private func refresh() async {
        if seeding { await seeds.refresh(session) }
        else { await history.load(session, scope: scope) }
    }

    @ViewBuilder private var controls: some View {
        if seeding {
            HStack {
                if seeds.clients.count > 1 {
                    Picker("下载器", selection: Binding(get: { seeds.client }, set: { id in
                        selected = nil
                        Task { await seeds.selectClient(id, session: session) }
                    })) {
                        ForEach(seeds.clients) { Text($0.label).tag($0.id) }
                    }.labelsHidden()
                } else {
                    Text(seeds.clients.first?.label ?? "做种任务").font(.subheadline)
                }
                Spacer()
                if seeds.page > 1 || seeds.more {
                    Button { changePage(-1) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("上一页").disabled(seeds.page == 1)
                    Text("第 \(seeds.page) 页").font(.footnote)
                    Button { changePage(1) } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    }.accessibilityLabel("下一页").disabled(!seeds.more)
                }
            }.frame(minHeight: 44).padding(.horizontal, 20).disabled(loading || !seeds.busy.isEmpty)
        } else {
            Picker("历史来源", selection: $scope) {
                ForEach(DownloadHistory.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal, 18).padding(.vertical, 12)
        }
    }

    private func changePage(_ delta: Int) {
        selected = nil
        Task { await seeds.refresh(session, page: seeds.page + delta) }
    }

    private func historyRow(_ job: QueueTransfer, active: Bool) -> some View {
        Button { selected = job.id } label: {
            HStack(spacing: 13) {
                ActivityPoster(api: session.api, path: job.task.imagePath, width: 50)
                VStack(alignment: .leading, spacing: 5) {
                    Text(filmLine(job.title, job.task.year)).font(.body.weight(.semibold)).foregroundStyle(Cinema.ink).lineLimit(2)
                    Text(filmLine(job.info?.stage.map(InboxItem.label), job.info?.client, job.info?.site,
                                  job.info?.resolution)).lineLimit(1)
                    if let date = job.info?.date { Text(date) }
                }.font(.caption).foregroundStyle(Cinema.quiet)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet)
            }.padding(.vertical, 9).padding(.horizontal, 14).contentShape(Rectangle())
                .background(active ? Cinema.wash : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func detail(_ job: QueueTransfer, wide: Bool) -> some View {
        if seeding {
            TransferDetail(session: session, queue: seeds, id: job.id, coverStage: wide ? coverStage : nil) { selected = nil }
        } else {
            HistoryDetail(session: session, job: job, opened: !wide || selected == job.id,
                          coverStage: wide ? coverStage : nil) { selected = nil }
        }
    }
}

private struct HistoryDetail: View {
    let session: CompanionSession
    let job: QueueTransfer
    let opened: Bool
    let coverStage: CoverStage<BannerData>?
    let close: () -> Void
    @State private var record: InboxItem?
    @State private var film: CompanionFilm?
    @State private var error: String?

    var body: some View {
        if let record {
            TaskRecord(session: session, initial: record, backTitle: nil, opened: opened, coverStage: coverStage, close: close)
        } else if let activity = job.info?.activity {
            Group {
                if let error {
                    VStack {
                        Text(error).foregroundStyle(Cinema.quiet)
                        Button("重试") { Task { await load(activity) } }
                    }
                } else {
                    CinemaLoading("正在读取任务记录")
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).task(id: activity) { await load(activity) }
        } else {
            ScrollView {
                let movie = job.task.mediaDetailItem.map(CompanionFilm.init(home:))
                let cover = FilmBanner(session: session, film: movie, image: job.task.imagePath, backdrop: job.info?.backdrop,
                                       original: nil, title: job.title,
                                       subtitle: filmLine(job.task.year, job.info?.site, job.info?.date), stage: coverStage)
                if let movie, session.can("我的媒体库"), session.can("资源搜索") {
                    Button { if !cover.holdingPrevious { film = movie } } label: { cover.contentShape(Rectangle()) }
                        .buttonStyle(.plain).coverInteraction(!cover.holdingPrevious)
                        .accessibilityLabel("\(job.title)，查看影片详情")
                } else {
                    cover
                }
                if let name = job.releaseName {
                    Text(name).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            }.sheet(item: $film) { MovieSheet(session: session, film: $0) }
        }
    }

    private func load(_ id: Int) async {
        error = nil
        do {
            let page: InboxPage = try await session.api.companion("activity", query: ["item": String(id)])
            guard !Task.isCancelled else { return }
            record = page.items.first { $0.id == id }
            if record == nil { error = "找不到这条任务记录" }
        } catch {
            if !Task.isCancelled { self.error = error.displayMessage }
        }
    }
}
#endif
