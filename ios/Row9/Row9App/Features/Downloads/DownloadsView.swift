import SwiftUI

struct DownloadsView: View {
    @State private var store: DownloadsStore
    @State private var liveActivityController = LiveActivityController()
    @State private var isShowingLiveActivityMessage = false
    @State private var liveActivityMessage = ""
    @State private var liveActivityMessageIsError = false
    @State private var selectedTask: DownloadTask?
    @State private var selectedMediaDetailItem: MediaDetailItem?
    @State private var selectedDetailDetent: PresentationDetent = .medium
    @State private var detailCache = HomeMediaDetailCache()

    private let imageBaseURL: URL?
    private let detailAPI: (any HomeDetailAPI)?
    private let matchAPI: (any DownloadMediaMatchAPI)?

    let inbox: ReviewInbox?
    @State private var tab = "queue"
    @State private var review: ReviewFile?
    @State private var pendingRemoval: DownloadTask?
    @State private var queueFilter = QueueFilter()
    @State private var filter = ""

    init(api: DownloadsAPI, imageBaseURL: URL? = nil, inbox: ReviewInbox? = nil) {
        self.inbox = inbox
        _store = State(initialValue: DownloadsStore(api: api))
        _liveActivityController = State(initialValue: LiveActivityController(mobilePushAPI: api as? MobilePushAPI))
        self.imageBaseURL = imageBaseURL
        detailAPI = api as? HomeDetailAPI
        matchAPI = api as? DownloadMediaMatchAPI
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionHeading(title: "动态", eyebrow: "任务与文件", detail: "\(store.tasks.count) 项下载")
                Button {
                    Task {
                        if tab == "review" { await inbox?.load() } else { await store.load() }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                        .background(Cinema.wash, in: Circle())
                }.accessibilityLabel("刷新")
            }.padding(18)
            CinemaFilter(items: [("queue", "下载队列"), ("review", "待确认 \(inbox?.files.count ?? 0)"),
                                 ("recent", "最近完成")], selection: $tab)
                .padding(.horizontal, 14)
            if tab == "review" {
                pendingFiles
            } else {
                transfers
            }
        }
        .background(Cinema.paper)
        .task { await store.load() }
        .task(id: tab) {
            if tab == "queue" { store.connectEvents() } else { store.disconnectEvents() }
        }
        .onDisappear { store.disconnectEvents() }
        .sheet(item: $review) { file in
            ReviewFileSheet(file: file, baseURL: imageBaseURL)
                .presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
        }
        .alert("移除下载任务？", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { task in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { Task { await store.remove(task.id) } }
        } message: { Text($0.displayTitle) }
        .alert(
            liveActivityMessageIsError ? "Live Activity Failed" : "Live Activity",
            isPresented: $isShowingLiveActivityMessage
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(liveActivityMessage)
        }
        .sheet(item: $selectedTask) { task in
            DownloadTaskDetailView(
                task: task,
                imageBaseURL: imageBaseURL,
                canOpenMediaDetail: detailAPI != nil,
                matchAPI: matchAPI,
                onTrack: {
                    trackLiveActivity(for: task)
                },
                onToggle: {
                    toggle(task)
                },
                onRemove: {
                    remove(task)
                },
                onOpenMediaDetail: openMediaDetail
            )
            .detailSheet()
        }
        .sheet(item: $selectedMediaDetailItem) { item in
            if let detailAPI {
                HomeMediaDetailView(
                    item: item,
                    api: detailAPI,
                    detailCache: $detailCache,
                    selectedDetent: $selectedDetailDetent
                )
            } else {
                ContentUnavailableView("Media Detail Unavailable", systemImage: "film")
            }
        }
    }

    private var transfers: some View {
        List {
            if let message = store.errorMessage { Text(message).foregroundStyle(Cinema.accent).listRowBackground(Color.clear) }
            if store.isLoading && store.tasks.isEmpty && store.completedTasks.isEmpty {
                CinemaLoading("正在读取下载队列")
            } else if tab == "queue" {
                let rows = store.tasks.map(QueueTransfer.init(legacy:))
                let visible = queueFilter.apply(rows, term: "")
                HStack {
                    Text(filmLine(queueFilter.state.filmText ?? "全部", queueFilter.orderTitle))
                        .font(.subheadline).foregroundStyle(Cinema.quiet)
                    Spacer()
                    QueueMenus(filter: $queueFilter, rows: rows, managed: false)
                }.buttonStyle(.borderless).listRowBackground(Color.clear)
                if visible.isEmpty && store.errorMessage == nil {
                    ContentUnavailableView(rows.isEmpty ? "下载队列为空" : "没有匹配的结果", systemImage: "tray")
                }
                ForEach(visible.map(\.task)) { task in
                    DownloadTaskRow(
                        task: task,
                        imageBaseURL: imageBaseURL,
                        onSelect: {
                            selectedTask = task
                        },
                        onTrack: {
                            trackLiveActivity(for: task)
                        },
                        onToggle: {
                            toggle(task)
                        },
                        onRemove: {
                            remove(task)
                        }
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                if store.completedTasks.isEmpty { ContentUnavailableView("暂无已完成任务", systemImage: "checkmark.circle") }
                Section("最近完成") {
                    ForEach(store.completedTasks) { task in
                        CompletedDownloadTaskRow(
                            task: task,
                            imageBaseURL: imageBaseURL,
                            onOpen: task.mediaDetailItem == nil ? nil : {
                                openCompletedTask(task)
                            }
                        )
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .refreshable { await store.load() }
    }

    private var pendingFiles: some View {
        let files = inbox?.files.filter { filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter) } ?? []
        return List {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Cinema.quiet)
                TextField("筛选文件名或路径", text: $filter)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !filter.isEmpty { Button("清空") { filter = "" } }
            }.padding(11).background(Cinema.wash, in: RoundedRectangle(cornerRadius: 10))
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
            if let error = inbox?.error {
                Text(error).foregroundStyle(Cinema.accent)
            } else if files.isEmpty {
                if inbox?.loading == true { CinemaLoading("正在读取文件") }
                else { ContentUnavailableView(filter.isEmpty ? "没有待确认的文件" : "没有匹配文件", systemImage: "tray") }
            }
            ForEach(files) { file in
                Button { review = file } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "questionmark.circle").foregroundStyle(Cinema.accent)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(file.filename).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text(file.syncMode ?? "待确认").font(.caption).foregroundStyle(Cinema.quiet)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet)
                    }.padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain).listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await inbox?.load() }
    }

    private func trackLiveActivity(for task: DownloadTask) {
        Task {
            let result = await liveActivityController.startOrUpdate(task: task, imageBaseURL: imageBaseURL)
            liveActivityMessage = result.message
            liveActivityMessageIsError = result.isError
            isShowingLiveActivityMessage = true
        }
    }

    private func toggle(_ task: DownloadTask) {
        Task {
            if task.isDownloading {
                await store.pause(task.id)
            } else {
                await store.start(task.id)
            }
        }
    }

    private func remove(_ task: DownloadTask) {
        selectedTask = nil
        pendingRemoval = task
    }

    private func openMediaDetail(_ item: MediaDetailItem) {
        guard detailAPI != nil else {
            liveActivityMessage = "Media detail is unavailable for this server."
            liveActivityMessageIsError = true
            isShowingLiveActivityMessage = true
            return
        }

        selectedTask = nil
        selectedDetailDetent = .medium
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            selectedMediaDetailItem = item
        }
    }

    private func openCompletedTask(_ task: CompletedDownloadTask) {
        guard let item = task.mediaDetailItem else {
            return
        }
        openMediaDetail(item)
    }
}

private struct DownloadTaskRow: View {
    let task: DownloadTask
    let imageBaseURL: URL?
    let onSelect: () -> Void
    let onTrack: () -> Void
    let onToggle: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HomeRemoteImage(
                path: task.imagePath,
                baseURL: imageBaseURL,
                contentMode: .fit
            )
            .aspectRatio(HomePosterLayout.posterAspectRatio, contentMode: .fit)
            .frame(width: 56)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.displayTitle)
                            .font(.headline)
                            .lineLimit(2)
                        Text(task.speedText.isEmpty ? task.state : task.speedText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    Text("\(Int(task.progress.rounded()))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: clampedProgress, total: 100)

                HStack {
                    Button(action: onTrack) {
                        Image(systemName: "livephoto")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Track Live Activity")

                    Button(action: onToggle) {
                        Image(systemName: task.isDownloading ? "pause.circle" : "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(task.isDownloading ? "Pause Download" : "Start Download")

                    Spacer()

                    Button(role: .destructive, action: onRemove) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove Download")
                }
                .font(.title3)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button("Open Details", action: onSelect)
            Button("Track Live Activity", action: onTrack)
            Button(task.isDownloading ? "Pause" : "Start", action: onToggle)
            Button("Remove", role: .destructive, action: onRemove)
        }
    }

    private var clampedProgress: Double {
        min(max(task.progress, 0), 100)
    }
}

private struct CompletedDownloadTaskRow: View {
    let task: CompletedDownloadTask
    let imageBaseURL: URL?
    let onOpen: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                HomeRemoteImage(
                    path: task.imagePath,
                    baseURL: imageBaseURL,
                    contentMode: .fit
                )
                .aspectRatio(HomePosterLayout.posterAspectRatio, contentMode: .fit)
                .frame(width: 48)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Image(systemName: "checkmark.circle.fill")
                    .font(.callout)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .green)
                    .background(Circle().fill(.background))
                    .offset(x: 4, y: 4)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(task.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)

                    Spacer(minLength: 8)

                    if onOpen != nil {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let detailText {
                    Text(detailText)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen?()
        }
        .contextMenu {
            if let onOpen {
                Button("Open Details", action: onOpen)
            }
        }
    }

    private var subtitleText: String {
        let parts = [task.year?.nilIfEmpty, task.site?.nilIfEmpty, task.date?.nilIfEmpty]
            .compactMap { $0 }
        if parts.isEmpty {
            return "Completed"
        }
        return parts.joined(separator: " / ")
    }

    private var detailText: String? {
        task.torrent?.nilIfEmpty ?? task.overview?.nilIfEmpty
    }
}

private struct DownloadTaskDetailView: View {
    @Environment(\.dismiss) private var dismiss

    let task: DownloadTask
    let imageBaseURL: URL?
    let canOpenMediaDetail: Bool
    let matchAPI: (any DownloadMediaMatchAPI)?
    let onTrack: () -> Void
    let onToggle: () -> Void
    let onRemove: () -> Void
    let onOpenMediaDetail: (MediaDetailItem) -> Void

    @State private var isMatching = false
    @State private var matchMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    HomeRemoteImage(
                        path: task.imagePath,
                        baseURL: imageBaseURL,
                        contentMode: .fit
                    )
                    .aspectRatio(HomePosterLayout.posterAspectRatio, contentMode: .fit)
                    .frame(maxWidth: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .detailSheetCover()

                    Text(task.displayTitle)
                        .font(.title2.weight(.bold))
                        .lineLimit(3)

                    ProgressView(value: clampedProgress, total: 100)
                        .padding(.top, 6)

                    HStack {
                        Text("\(Int(task.progress.rounded()))%")
                            .font(.headline.monospacedDigit())
                        Spacer()
                        Text(task.state.isEmpty ? "Unknown" : task.state)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    detailRows

                    mediaActionSection

                    taskActionButtons
                }
                .padding()
            }
            .navigationTitle("Download")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var detailRows: some View {
        VStack(spacing: 0) {
            DownloadTaskInfoRow(title: "Speed", value: task.speedText.isEmpty ? "Unavailable" : task.speedText)
            Divider()
            DownloadTaskInfoRow(title: "ID", value: task.id)

            if let name = task.name?.nilIfEmpty, name != task.displayTitle {
                Divider()
                DownloadTaskInfoRow(title: "Raw Name", value: name)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var mediaActionSection: some View {
        if let mediaDetailItem = task.mediaDetailItem {
            Button {
                dismiss()
                onOpenMediaDetail(mediaDetailItem)
            } label: {
                Label("查看媒体详情", systemImage: "film")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canOpenMediaDetail)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    Task {
                        await matchMediaDetail()
                    }
                } label: {
                    if isMatching {
                        CinemaLoading("正在匹配文件", iconOnly: true)
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("尝试匹配媒体详情", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(matchAPI == nil || !canOpenMediaDetail || isMatching)

                Text(matchMessage ?? "下载任务没有提供 TMDB 身份时，会用任务标题做一次唯一匹配。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var taskActionButtons: some View {
        HStack(spacing: 12) {
            Button(action: onTrack) {
                Label("Live", systemImage: "livephoto")
            }
            .buttonStyle(.bordered)

            Button(action: onToggle) {
                Label(task.isDownloading ? "Pause" : "Start", systemImage: task.isDownloading ? "pause.circle" : "play.circle")
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                onRemove()
                dismiss()
            } label: {
                Label("Remove", systemImage: "trash")
            }
            .buttonStyle(.bordered)
        }
        .labelStyle(.iconOnly)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor
    private func matchMediaDetail() async {
        guard let matchAPI else {
            matchMessage = "当前连接不支持媒体匹配。"
            return
        }

        isMatching = true
        defer { isMatching = false }

        do {
            let response = try await matchAPI.fetchMediaCandidates(keyword: task.displayTitle, source: "tmdb")
            let items = response.result.compactMap(DownloadMediaMatcher.detailItem)
            if items.count == 1, let item = items.first {
                dismiss()
                onOpenMediaDetail(item)
            } else if items.isEmpty {
                matchMessage = "没有找到可用的媒体匹配。"
            } else {
                matchMessage = "找到多个候选结果，请先从搜索页选择准确媒体。"
            }
        } catch {
            matchMessage = error.localizedDescription
        }
    }

    private var clampedProgress: Double {
        min(max(task.progress, 0), 100)
    }
}

private struct DownloadTaskInfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)

            Text(value)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
    }
}

private enum DownloadMediaMatcher {
    static func detailItem(from candidate: MediaCandidate) -> MediaDetailItem? {
        let tmdbID = candidate.tmdbID?.nilIfEmpty ?? candidate.id.nilIfEmpty
        guard let tmdbID,
              let mediaType = normalizedMediaType(candidate.mediaType) else {
            return nil
        }

        return MediaDetailItem(
            tmdbID: tmdbID,
            mediaType: mediaType,
            title: candidate.title,
            year: candidate.year,
            posterPath: candidate.posterPath,
            backdropPath: nil,
            overview: candidate.overview,
            voteText: candidate.vote,
            ratings: [],
            isFavorite: false,
            rssID: nil
        )
    }

    private static func normalizedMediaType(_ value: String?) -> String? {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mov", "movie", "movies", "电影":
            return "MOV"
        case "tv", "show", "shows", "series", "电视剧", "剧集":
            return "TV"
        default:
            return nil
        }
    }
}

#Preview {
    NavigationStack {
        DownloadsView(api: PreviewDownloadsAPI(), imageBaseURL: URL(string: "https://nas.example.com"))
    }
}

private struct PreviewDownloadsAPI: DownloadsAPI, DownloadMediaMatchAPI {
    func fetchDownloading() async throws -> NastoolResultResponse<[DownloadTask]> {
        NastoolResultResponse(
            code: 0,
            success: true,
            message: nil,
            msg: nil,
            total: 1,
            result: [
                DownloadTask(
                    id: "preview",
                    name: "Preview",
                    title: "Example Movie",
                    speedText: "down 1.2MB/s up 30KB/s 10m",
                    state: "Downloading",
                    progress: 42,
                    imagePath: "/poster.jpg",
                    tmdbID: "278",
                    mediaType: "MOV",
                    year: "1994"
                )
            ]
        )
    }

    func fetchDownloadHistory(page: Int) async throws -> DownloadHistoryResponse {
        DownloadHistoryResponse(
            code: 0,
            items: [
                CompletedDownloadTask(
                    id: "278",
                    title: "The Shawshank Redemption",
                    mediaType: "MOV",
                    year: "1994",
                    imagePath: "/poster.jpg",
                    date: "2026-06-29 16:40:00",
                    site: "Example",
                    torrent: "Example.Movie.1994.1080p",
                    tmdbID: "278"
                )
            ]
        )
    }

    func startDownload(id: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func stopDownload(id: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func removeDownload(id: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func fetchMediaCandidates(keyword: String, source: String?) async throws -> NastoolResultResponse<[MediaCandidate]> {
        NastoolResultResponse(code: 0, success: true, message: nil, msg: nil, total: 0, result: [])
    }
}
