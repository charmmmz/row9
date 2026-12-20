import SwiftUI

struct SearchView: View {
    @State private var store: SearchStore
    @State private var presentedResult: SearchMediaResult?
    @State private var review: VersionEntry?
    @State private var taskRefreshFailed = false
    private let reviewSession: CompanionSession?
    private let imageBaseURL: URL?

    let isActive: Bool
    let initialFilm: MediaCandidate?
    private let client: NastoolAPIClient?
    @State private var started = false
    @Environment(\.scenePhase) private var scenePhase

    init(api: SearchAPI, imageBaseURL: URL? = nil, isActive: Bool = true,
         initialFilm: MediaCandidate? = nil,
         reviewSession: CompanionSession? = nil) {
        self.initialFilm = initialFilm
        self.reviewSession = reviewSession
        self.client = api as? NastoolAPIClient
        self.isActive = isActive
        _store = State(initialValue: SearchStore(api: api, resourceSearches: reviewSession?.resourceSearches))
        self.imageBaseURL = imageBaseURL
    }

    var body: some View {
        @Bindable var store = store

        VStack(spacing: 0) {
            CompanionField(
                text: $store.query, placeholder: "搜索电影或剧集",
                autofocus: isActive && store.candidates.isEmpty,
                onClear: { store.showHistory() }
            ) {
                guard !store.isSearching else { return }
                Task { await store.submitSearch() }
            }
            results
        }
        .background(Cinema.paper)
    }

    private var results: some View {
        let recent = store.submitted
        let empty = !store.isSearching && store.errorMessage == nil && recent.isEmpty
            && store.histories.isEmpty && store.candidates.isEmpty
        let showingHistory = scenePhase == .active && review == nil && store.candidates.isEmpty
        return List {
            if let statusToast {
                SearchStatusBanner(content: statusToast)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if !store.candidates.isEmpty {
                Section("匹配影片") {
                    ForEach(store.candidates) { candidate in
                        Button {
                            Task { await store.searchResources(for: candidate) }
                        } label: {
                            MediaCandidateRow(
                                candidate: candidate,
                                imageBaseURL: imageBaseURL,
                                isDownloaded: store.isDownloaded(candidate)
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }

            if taskRefreshFailed && showingHistory {
                Text("暂时无法更新搜索进度，将自动重试。").font(.footnote).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            if !recent.isEmpty {
                Section("搜索任务") {
                    ForEach(recent) { entry in
                        Button { review = entry } label: {
                            HStack(spacing: 12) {
                                Text(filmLine(entry.title, entry.season.map { "第 \($0) 季" }))
                                    .font(.headline).foregroundStyle(Cinema.ink).lineLimit(2)
                                Spacer()
                                Text("搜索中").font(.subheadline).foregroundStyle(Cinema.accent).fixedSize()
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).listRowBackground(Color.clear)
                    }
                }
            }

            if !store.histories.isEmpty && store.candidates.isEmpty {
                Section {
                    ForEach(store.histories) { history in
                        Button {
                            if reviewSession != nil {
                                review = VersionEntry(title: history.title, backdrop: history.backdropPath,
                                                      poster: history.posterPath, searchID: history.searchID)
                                return
                            }
                            Task {
                                if let result = await store.openHistoryResultCard(history) {
                                    presentedResult = result
                                }
                            }
                        } label: {
                            SearchHistoryRow(
                                history: history,
                                imageBaseURL: imageBaseURL,
                                isDownloaded: store.isDownloaded(history)
                            )
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button {
                                Task { await store.searchAgain(from: history) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .tint(Cinema.accent)
                            .accessibilityLabel("Search Again")
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task {
                                    await store.deleteHistory(history)
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .tint(.red)
                            .accessibilityLabel("Delete History")
                        }
                    }
                }
            }

            if empty {
                if store.isLoadingHistory {
                    CinemaLoading("正在加载搜索记录")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .listRowBackground(Color.clear)
                } else {
                    ContentUnavailableView(emptyTitle, systemImage: "clock.arrow.circlepath")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(.clear)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: statusToast)
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await store.loadHistory()
        }
        .task {
            if let initialFilm, !started {
                started = true
                store.query = initialFilm.title
                await store.searchResources(for: initialFilm)
                if store.errorMessage != nil { return }
            }
            await store.loadHistory()
        }
        .task(id: showingHistory ? recent.map(\.id) : nil) {
            guard showingHistory, let reviewSession else { return }
            await watchSearches(in: reviewSession)
        }
        .task(id: statusToast) {
            guard statusToast?.kind == .success else {
                return
            }
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            store.dismissStatusMessage()
        }
        .fullScreenCover(item: $review, onDismiss: { Task { await store.loadHistory() } }) { entry in
            if let reviewSession { VersionFlow(session: reviewSession, entry: entry) }
        }
        .sheet(item: $presentedResult) { result in
            SearchResourceResultCard(
                result: result,
                imageBaseURL: imageBaseURL,
                isDownloaded: store.isDownloaded(result),
                downloadingIDs: store.downloadingIDs,
                client: client,
                submit: { torrent, directory in
                    if let torrent { await store.download(torrent, directory: directory) }
                    else { await store.download(result, directory: directory) }
                    return store.errorMessage
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func watchSearches(in session: CompanionSession) async {
        let searches = session.resourceSearches
        while !Task.isCancelled && (session.searchTasks || !searches.submitted.isEmpty) {
            do {
                let finished = session.searchTasks
                    ? try await searches.synchronize(api: session.api)
                    : await searches.completed(api: session.api)
                try Task.checkCancellation()
                taskRefreshFailed = false
                if !finished.isEmpty && !store.isLoadingHistory {
                    await store.loadHistory()
                    try Task.checkCancellation()
                    if store.errorMessage == nil {
                        for entry in finished { searches.finish(entry) }
                    }
                }
            } catch {
                if Task.isCancelled { return }
                taskRefreshFailed = true
            }
            try? await Task.sleep(for: .seconds(searches.submitted.isEmpty ? 12 : 3))
        }
    }

    private var emptyTitle: String {
        if !store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "暂无匹配影片"
        }
        return "暂无搜索记录"
    }

    private var statusToast: SearchStatusToastContent? {
        if store.isSearching {
            return SearchStatusToastContent(kind: .loading, message: "正在搜索资源")
        }

        if let errorMessage = store.errorMessage {
            return SearchStatusToastContent(kind: .error, message: errorMessage)
        }

        if let statusMessage = store.statusMessage {
            return SearchStatusToastContent(kind: .success, message: statusMessage)
        }

        return nil
    }
}

private struct SearchStatusToastContent: Equatable {
    enum Kind: Equatable {
        case loading
        case success
        case error
    }

    let kind: Kind
    let message: String
}

private struct SearchStatusBanner: View {
    let content: SearchStatusToastContent

    var body: some View {
        HStack(spacing: 10) {
            if content.kind == .loading {
                CinemaLoading(content.message)
            } else {
                Image(systemName: content.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Text(content.message)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
    }

    private var tint: Color {
        switch content.kind {
        case .loading:
            return Cinema.accent
        case .success:
            return .green
        case .error:
            return .red
        }
    }
}

private struct SearchHistoryRow: View {
    let history: SearchHistoryItem
    let imageBaseURL: URL?
    let isDownloaded: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                PosterThumbnail(path: history.posterPath, baseURL: imageBaseURL, width: 56, height: 84)
                if isDownloaded {
                    DownloadedCornerBadge()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(history.title)
                    .font(.headline)
                    .lineLimit(2)

                Text(historySubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if history.hasResults {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var historySubtitle: String {
        var parts: [String] = []
        if let searchTime = history.searchTime?.trimmingCharacters(in: .whitespacesAndNewlines),
           !searchTime.isEmpty {
            parts.append(searchTime)
        }
        guard history.hasResults else {
            parts.append("未搜索到资源")
            return parts.joined(separator: " / ")
        }
        parts.append("\(history.torrentCount) torrents")
        parts.append("\(history.siteCount) sites")
        return parts.joined(separator: " / ")
    }
}

private struct MediaCandidateRow: View {
    let candidate: MediaCandidate
    let imageBaseURL: URL?
    let isDownloaded: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                PosterThumbnail(path: candidate.posterPath, baseURL: imageBaseURL, width: 64, height: 96)
                if isDownloaded {
                    DownloadedCornerBadge()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(candidate.title)
                    .font(.headline)
                    .lineLimit(2)

                Text(candidateSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let overview = candidate.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var candidateSubtitle: String {
        var parts: [String] = []
        if let year = candidate.year, !year.isEmpty {
            parts.append(year)
        }
        if let mediaType = candidate.mediaType, !mediaType.isEmpty {
            parts.append(mediaType)
        }
        if let vote = candidate.vote, !vote.isEmpty, vote != "0" {
            parts.append("Rating \(vote)")
        }
        return parts.joined(separator: " / ")
    }
}

private struct SearchResourceResultSummary: View {
    let result: SearchMediaResult
    let imageBaseURL: URL?
    let isDownloaded: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                PosterThumbnail(path: result.posterPath, baseURL: imageBaseURL, width: 68, height: 102)
                if isDownloaded {
                    DownloadedCornerBadge()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(result.title)
                    .font(.headline)
                    .lineLimit(2)

                Text(resultSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let overview = result.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var resultSubtitle: String {
        var parts: [String] = []
        if let year = result.year, !year.isEmpty {
            parts.append(year)
        }
        if let mediaType = result.mediaType, !mediaType.isEmpty {
            parts.append(mediaType)
        }
        if !result.torrents.isEmpty {
            parts.append("\(result.torrents.count) torrents")
        }
        return parts.joined(separator: " / ")
    }
}

private struct SearchResourceResultCard: View {
    let result: SearchMediaResult
    let imageBaseURL: URL?
    let isDownloaded: Bool
    let downloadingIDs: Set<String>
    let client: NastoolAPIClient?
    let submit: (SearchTorrent?, String?) async -> String?
    @State private var choice: DownloadChoice?
    @State private var sent = false
    @AppStorage("companion.resource.full") private var full = false
    @State private var groupExpansionState = SearchTorrentGroupExpansionState()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SearchResourceResultSummary(
                    result: result,
                    imageBaseURL: imageBaseURL,
                    isDownloaded: isDownloaded
                )

                Divider()
                if sent {
                    Label("已提交下载，可在动态查看进度", systemImage: "arrow.down.circle")
                        .font(.footnote).foregroundStyle(Cinema.quiet)
                }
                if !result.torrents.isEmpty {
                    Picker("标题格式", selection: $full) {
                        Text("解析规格").tag(false)
                        Text("完整发布名").tag(true)
                    }.pickerStyle(.segmented)
                }

                SearchResourceResultDetailView(
                    result: result,
                    groupExpansionState: groupExpansionState,
                    onToggleGroup: toggleGroup,
                    downloadingIDs: downloadingIDs,
                    onDownloadResult: { choice = DownloadChoice(result: result, torrent: nil) },
                    onDownloadTorrent: { choice = DownloadChoice(result: result, torrent: $0) }
                )
            }
            .padding(16)
        }
        .onAppear {
            seedInitialGroupExpansionState()
        }
        .onChange(of: result.torrentSections) { _, _ in
            seedInitialGroupExpansionState(reset: true)
        }
        .sheet(item: $choice) { request in
            DownloadReview(choice: request, client: client) { directory in
                let failure = await submit(request.torrent, directory)
                if failure == nil { sent = true }
                return failure
            }
        }
    }

    private func seedInitialGroupExpansionState(reset: Bool = false) {
        groupExpansionState.seedInitialGroupExpansionState(
            for: result.id,
            reset: reset
        )
    }

    private func toggleGroup(_ groupID: String) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            groupExpansionState.toggle(groupID)
        }
    }
}

private struct SearchResourceResultDetailView: View {
    let result: SearchMediaResult
    let groupExpansionState: SearchTorrentGroupExpansionState
    let onToggleGroup: (String) -> Void
    let downloadingIDs: Set<String>
    let onDownloadResult: () -> Void
    let onDownloadTorrent: (SearchTorrent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if result.torrents.isEmpty {
                Button(action: onDownloadResult) {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(downloadingIDs.contains(result.id))
            } else if result.torrentSections.isEmpty {
                SearchTorrentQualityGroupView(
                    group: SearchTorrentQualityGroup(
                        groupKey: "all",
                        restype: nil,
                        respix: nil,
                        total: result.torrents.count,
                        torrents: result.torrents
                    ),
                    groupID: fallbackGroupID,
                    isExpanded: groupExpansionState.isExpanded(fallbackGroupID),
                    onToggle: {
                        onToggleGroup(fallbackGroupID)
                    },
                    downloadingIDs: downloadingIDs,
                    onDownloadTorrent: onDownloadTorrent
                )
            } else {
                ForEach(result.torrentSections) { section in
                    SearchTorrentSeasonSectionView(
                        section: section,
                        groupExpansionState: groupExpansionState,
                        onToggleGroup: onToggleGroup,
                        downloadingIDs: downloadingIDs,
                        onDownloadTorrent: onDownloadTorrent
                    )
                }
            }
        }
    }

    private var fallbackGroupID: String {
        SearchTorrentGroupExpansionState.groupID(seasonKey: "ALL", groupKey: "all")
    }
}

struct SearchTorrentGroupExpansionState: Equatable {
    private(set) var expandedGroupIDs: Set<String> = []
    private var seededResultID: String?

    static func groupID(seasonKey: String, groupKey: String) -> String {
        "\(seasonKey)::\(groupKey)"
    }

    func isExpanded(_ groupID: String) -> Bool {
        expandedGroupIDs.contains(groupID)
    }

    mutating func toggle(_ groupID: String) {
        if expandedGroupIDs.contains(groupID) {
            expandedGroupIDs.remove(groupID)
        } else {
            expandedGroupIDs.insert(groupID)
        }
    }

    mutating func seedInitialGroupExpansionState(
        for resultID: String,
        reset: Bool = false
    ) {
        guard reset || seededResultID != resultID else {
            return
        }

        seededResultID = resultID
        expandedGroupIDs = []
    }
}

private struct SearchTorrentSeasonSectionView: View {
    let section: SearchTorrentSeasonSection
    let groupExpansionState: SearchTorrentGroupExpansionState
    let onToggleGroup: (String) -> Void
    let downloadingIDs: Set<String>
    let onDownloadTorrent: (SearchTorrent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !section.isMovieSection {
                Text(section.displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.top, 2)
            }

            ForEach(section.groups) { group in
                let groupID = SearchTorrentGroupExpansionState.groupID(
                    seasonKey: section.seasonKey,
                    groupKey: group.groupKey
                )
                SearchTorrentQualityGroupView(
                    group: group,
                    groupID: groupID,
                    isExpanded: groupExpansionState.isExpanded(groupID),
                    onToggle: {
                        onToggleGroup(groupID)
                    },
                    downloadingIDs: downloadingIDs,
                    onDownloadTorrent: onDownloadTorrent
                )
            }
        }
    }
}

private struct SearchTorrentQualityGroupView: View {
    let group: SearchTorrentQualityGroup
    let groupID: String
    let isExpanded: Bool
    let onToggle: () -> Void
    let downloadingIDs: Set<String>
    let onDownloadTorrent: (SearchTorrent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)

                    Text(group.restypeDisplay)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                    Text("/")
                        .foregroundStyle(.secondary)
                    FilmListFormats(formats: .release(resolution: group.respixDisplay, range: nil, audio: nil))
                    Spacer(minLength: 8)
                    Text("\(group.total) torrents")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.restypeDisplay) \(group.respixDisplay)")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(group.torrents) { torrent in
                        SearchTorrentRow(
                            torrent: torrent,
                            isDownloading: downloadingIDs.contains(torrent.id),
                            onDownload: {
                                onDownloadTorrent(torrent)
                            }
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
        .transaction { transaction in
            transaction.animation = nil
        }
        .id(groupID)
    }
}

private struct SearchTorrentBadgeInfo {
    let text: String
    let color: Color
}

private struct SearchTorrentBadgeCloud: View {
    let torrent: SearchTorrent

    var body: some View {
        WrappingHStack(horizontalSpacing: 5, verticalSpacing: 5) {
            ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                SearchTorrentBadge(text: badge.text, color: badge.color)
            }
        }
    }

    private var badges: [SearchTorrentBadgeInfo] {
        var result: [SearchTorrentBadgeInfo] = []
        append(torrent.site, color: .secondary, to: &result)
        append(torrent.videoEncode, color: .orange, to: &result)
        append(torrent.size, color: .yellow, to: &result)
        append(torrent.releasegroup, color: .cyan, to: &result)
        if let uploadValue = torrent.uploadValue, uploadValue != 1 {
            result.append(SearchTorrentBadgeInfo(text: "\(percentage(uploadValue))%UL", color: .blue))
        }
        if let downloadValue = torrent.downloadValue, downloadValue != 1 {
            let text = downloadValue == 0 ? "FREE" : "\(percentage(downloadValue))%DL"
            result.append(SearchTorrentBadgeInfo(text: text, color: downloadValue == 0 ? .green : .indigo))
        }
        if let seeders = torrent.seeders {
            result.append(SearchTorrentBadgeInfo(text: "\(seeders)↑", color: .green))
        }
        return result
    }

    private func append(_ value: String?, color: Color, to result: inout [SearchTorrentBadgeInfo]) {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty {
            result.append(SearchTorrentBadgeInfo(text: text, color: color))
        }
    }

    private func percentage(_ value: Double) -> Int {
        Int((value * 100).rounded())
    }
}

private struct SearchTorrentBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(0.16))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(color.opacity(0.35), lineWidth: 1)
            )
    }
}

private struct WrappingHStack: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = makeRows(maxWidth: proposal.width, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { partial, row in
            partial + row.height
        } + CGFloat(max(rows.count - 1, 0)) * verticalSpacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = makeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private func makeRows(maxWidth proposedWidth: CGFloat?, subviews: Subviews) -> [Row] {
        let maxWidth = max(proposedWidth ?? 320, 1)
        var rows: [Row] = []
        var currentItems: [RowItem] = []
        var currentWidth: CGFloat = 0
        var currentHeight: CGFloat = 0

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let spacing = currentItems.isEmpty ? 0 : horizontalSpacing
            if !currentItems.isEmpty && currentWidth + spacing + size.width > maxWidth {
                rows.append(Row(items: currentItems, width: currentWidth, height: currentHeight))
                currentItems = []
                currentWidth = 0
                currentHeight = 0
            }

            currentItems.append(RowItem(index: index, size: size))
            currentWidth += (currentItems.count == 1 ? 0 : horizontalSpacing) + size.width
            currentHeight = max(currentHeight, size.height)
        }

        if !currentItems.isEmpty {
            rows.append(Row(items: currentItems, width: currentWidth, height: currentHeight))
        }
        return rows
    }

    private struct Row {
        let items: [RowItem]
        let width: CGFloat
        let height: CGFloat
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
    }
}

private struct SearchTorrentRow: View {
    @AppStorage("companion.resource.full") private var full = false
    let torrent: SearchTorrent
    let isDownloading: Bool
    let onDownload: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(full ? torrent.torrentName : torrent.restype?.filmText ?? torrent.torrentName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(3)

                if let description = torrent.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                let formats = FilmFormats.release(resolution: torrent.respix, range: torrent.reseffect, audio: nil)
                if !formats.isEmpty { FilmListFormats(formats: formats) }
                SearchTorrentBadgeCloud(torrent: torrent)
            }

            Spacer(minLength: 8)

            Button(action: onDownload) {
                if isDownloading {
                    CinemaLoading("正在提交下载", iconOnly: true)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("核对下载")
        }
        .padding(.vertical, 6)
    }

}

private struct DownloadedCornerBadge: View {
    var body: some View {
        Image(systemName: "clock.arrow.circlepath")
            .font(.callout)
            .symbolRenderingMode(.palette)
            .foregroundStyle(Cinema.quiet)
            .background(Circle().fill(.background))
            .offset(x: 5, y: 5)
            .accessibilityLabel("有下载历史")
    }
}

private struct PosterThumbnail: View {
    let path: String?
    let baseURL: URL?
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Group {
            if let url = resolvedURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .failure:
                        placeholder
                    case .empty:
                        CinemaIndicator()
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: width, height: height)
        .background(Color.secondary.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var placeholder: some View {
        Image(systemName: "film")
            .font(.title2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resolvedURL: URL? {
        HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL)
    }
}
