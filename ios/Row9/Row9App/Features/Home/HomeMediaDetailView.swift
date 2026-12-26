import SwiftUI

struct HomeMediaDetailView: View {
    let item: MediaDetailItem
    let api: any HomeDetailAPI
    @Binding var detailCache: HomeMediaDetailCache
    @Binding var selectedDetent: PresentationDetent

    @Environment(CompanionSession.self) private var companion
    @Environment(\.dismiss) private var dismiss
    @State private var detail: HomeMediaDetail?
    @State private var loadFailed = false
    private var detailKey: HomeMediaDetailCacheKey {
        HomeMediaDetailCacheKey(item: item, language: companion.tmdbPreferences?.effectiveLanguage)
    }
    private var useLibrary: Bool {
        companion.libraryMetadata && companion.can("我的媒体库") && item.libraryItemID != nil
    }

    var body: some View {
        let seed = CompanionFilm(home: item)
        let film = useLibrary ? item : detail.map(item.merged) ?? item
        FilmSummary(
            session: companion, film: seed, detent: $selectedDetent, home: film, detail: detail,
            homeStatus: seed.catalogID == nil || useLibrary ? nil : HomeDetailStatus(
                failed: loadFailed, loading: detail == nil, retry: { Task { await loadDetail() } }),
            legacyActions: companion.legacy && seed.catalogID != nil
                ? HomeDetailActions(film: film, api: api) : nil
        ) { dismiss() }
        .task(id: detailKey) {
            detail = nil
            if !useLibrary { await loadDetail() }
        }
        .detailSheet(detent: $selectedDetent)
    }

    private func loadDetail() async {
        guard CompanionFilm(home: item).catalogID != nil else { return }
        let key = detailKey
        if let cached = detailCache.detail(for: key) {
            detail = cached
            return
        }
        loadFailed = false
        do {
            let response = try await api.fetchHomeMediaDetail(tmdbID: item.tmdbID, mediaType: item.mediaType)
            guard !Task.isCancelled else { return }
            guard response.code == 0, let result = response.data else {
                loadFailed = true
                return
            }
            detailCache.store(result, for: key)
            detail = result
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }
}

struct HomeDetailStatus: View {
    let failed: Bool
    let loading: Bool
    let retry: () -> Void

    var body: some View {
        if failed {
            Button(action: retry) {
                Label("影片资料加载失败，轻点重试", systemImage: "arrow.clockwise")
                    .font(.footnote).foregroundStyle(Cinema.accent).frame(minHeight: 44)
            }.buttonStyle(.plain)
        } else if loading {
            CinemaLoading("正在获取影片资料").frame(maxWidth: .infinity, minHeight: 48)
        } else {
            Text("暂无评分").font(.footnote).foregroundStyle(Cinema.quiet)
        }
    }
}

// Servers without Companion capabilities retain their original command endpoints.
struct HomeDetailActions: View {
    let film: MediaDetailItem
    let api: any HomeDetailAPI
    @State private var searchState: HomeDetailSearchSubmissionState = .idle
    @State private var subscribing = false
    @State private var subscribed = false
    @State private var errorMessage: String?

    var body: some View {
        let hasSubscription = subscribed || film.rssID != nil
        HStack(spacing: 4) {
            Button {
                Task { await search(film) }
            } label: {
                FilmControlLabel(
                    title: HomeDetailSearchActionPresentation.title(for: searchState),
                    symbol: HomeDetailSearchActionPresentation.systemImageName(for: searchState))
            }
            .disabled(HomeDetailSearchActionPresentation.isDisabled(state: searchState))
            .accessibilityIdentifier("detail.search")
            Button {
                Task { await subscribe(film) }
            } label: {
                FilmControlLabel(title: subscribing ? "订阅中…" : hasSubscription ? "已订阅" : "订阅",
                                 symbol: hasSubscription ? "bell.fill" : "bell", selected: hasSubscription)
            }
            .disabled(subscribing || hasSubscription)
            .accessibilityIdentifier("detail.subscribe")
        }
        .alert("操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func search(_ film: MediaDetailItem) async {
        guard searchState == .idle else { return }
        searchState = .submitting
        do {
            let response = try await api.searchKeyword(
                film.title, quickMode: false, tmdbID: film.tmdbID, mediaType: film.mediaType, searchID: nil)
            searchState = response.isSuccess ? .submitted : .idle
            if !response.isSuccess { showError(response) }
        } catch {
            searchState = .idle
            errorMessage = error.localizedDescription
        }
    }

    private func subscribe(_ film: MediaDetailItem) async {
        guard !subscribing, !subscribed, film.rssID == nil else { return }
        guard let mediaType = AddSubscriptionRequest.MediaType(homeType: film.mediaType) else {
            errorMessage = "暂不支持订阅此类型。"
            return
        }
        subscribing = true
        defer { subscribing = false }
        do {
            let response = try await api.addSubscription(
                AddSubscriptionRequest(
                    name: film.title, mediaType: mediaType, year: film.year, keyword: nil,
                    season: mediaType == .tv ? 1 : nil, mediaID: film.tmdbID
                )
            )
            if response.isSuccess {
                subscribed = true
            } else {
                showError(response)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func showError(_ response: NastoolCommandResponse) {
        errorMessage = response.message ?? response.msg ?? response.retmsg ?? "服务器未接受请求，请稍后重试。"
    }
}

struct FilmByline: View {
    let kind: String
    let metadata: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(kind)
                .tracking(1.2).fontWeight(.bold).foregroundStyle(Cinema.accent)
                .fixedSize()
            if !metadata.isEmpty {
                Rectangle().fill(Cinema.vermilion).frame(width: 20, height: 1)
                    .alignmentGuide(.firstTextBaseline) { _ in 5 }
                Text(metadata).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.92))
        .accessibilityElement(children: .combine)
            .environment(\.colorScheme, .dark)
    }
}

struct DetailRatings: View {
    let badges: [HomeDetailRatingBadge]
    let width: CGFloat
    var showAll = false
    @ScaledMetric(relativeTo: .caption) private var columnWidth: CGFloat = 86
    @State private var expanded = false

    var body: some View {
        let hasMore = !showAll && width < 500 && badges.count > 4
        let gridWidth = max(0, width - (hasMore ? 44 : 0))
        let slots = HomeDetailLayout.ratingColumns(count: badges.count, width: gridWidth, minimum: columnWidth * 0.8)
        let cellWidth = min(205, gridWidth / CGFloat(slots))
        let columns = Array(repeating: GridItem(.fixed(cellWidth), spacing: 0), count: slots)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                grid(hasMore ? badges.prefix(4) : badges[...], columns: columns)
                if hasMore {
                    CinemaDisclosureButton(
                        expanded: $expanded,
                        title: expanded ? "收起 \(badges.count) 项评分" : "全部 \(badges.count) 项评分",
                        iconOnly: true
                    )
                    .frame(width: 44).accessibilityIdentifier("detail.moreRatings")
                }
            }
            if hasMore {
                grid(badges.dropFirst(4), columns: columns)
                    .frame(width: gridWidth)
                    .padding(.top, 17)
                    .cinemaReveal(expanded)
            }
        }
        .frame(width: max(0, width))
    }

    private func grid(_ items: ArraySlice<HomeDetailRatingBadge>, columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 17) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, badge in
                DetailScore(badge: badge)
                    .overlay(alignment: .leading) {
                        if !index.isMultiple(of: columns.count) {
                            Cinema.line.frame(width: 1).padding(.vertical, 7).allowsHitTesting(false)
                        }
                    }
            }
        }
    }
}

private struct DetailScore: View {
    let badge: HomeDetailRatingBadge

    // Match the visible height of marks with different canvas padding.
    private var markSize: CGFloat {
        switch badge.logoAssetName {
        case "rating-douban": 17
        case "rating-tmdb": 24
        case "rating-rotten_popcorn": 21
        case "rating-letterboxd", "rating-myanimelist": 28
        case "rating-imdb": 16
        default: 18
        }
    }

    var body: some View {
        RatingLink(badge: badge) { score }.buttonStyle(.plain)
    }

    private var score: some View {
        VStack(spacing: 4) {
            Text(badge.displayText).font(.system(.title2, design: .serif, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.76)
                .foregroundStyle(Cinema.ink)
            if badge.logoAssetName != nil {
                HomeRatingMark(badge: badge, size: markSize)
                    .frame(height: 18)
                    .foregroundStyle(Cinema.mark)
            } else {
                Text(badge.label).font(.caption2.weight(.medium)).lineLimit(2)
                    .minimumScaleFactor(0.84).multilineTextAlignment(.center)
                    .foregroundStyle(Cinema.quiet)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(badge.label) \(badge.displayText)")
        .accessibilityIdentifier("detail.rating.\(badge.source)")
    }
}

struct DetailSection<Content: View>: View {
    let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(title).font(Cinema.heading(22)).accessibilityAddTraits(.isHeader)
                GeometryReader { proxy in
                    Path { path in
                        path.move(to: .zero)
                        path.addLine(to: CGPoint(x: proxy.size.width, y: 0))
                    }.stroke(Cinema.quiet.opacity(0.36), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }.frame(height: 1).accessibilityHidden(true)
            }
            content
        }
    }
}
