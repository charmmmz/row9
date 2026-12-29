import SwiftUI

struct TVCharts: View {
    private enum Filter: String { case title, provider, kind, weekday }
    private enum Stop: Hashable { case filter(Filter), film(String), footer }
    private typealias Query = DiscoveryChartStore.Query

    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var store = DiscoveryChartStore()
    @FocusState private var focus: Stop?
    @State private var previewID: String?
    @State private var cover = CoverStage<TVListFilm>()
    @State private var returnTo: String?

    private let weekdays = ["全部放送日", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    private let base = Color(red: 0.04, green: 0.043, blue: 0.05)

    private var selection: ChartSelection? {
        let options = session.charts
        guard session.can("探索"), !options.isEmpty else { return nil }
        if let current = store.selection, options.contains(current.chart) { return current }
        if let week = options.first(where: { $0.id == "week" && $0.kinds.contains("MOV") }) {
            var initial = ChartSelection(week)
            initial.kind = "MOV"
            return initial
        }
        return store.current(in: options)
    }

    private var providers: [String] {
        var seen = Set<String>()
        return session.charts.map(\.provider).filter { seen.insert($0).inserted }
    }

    var body: some View {
        if let selection {
            let request = selection.query(region: session.tmdbRegion)
            let charts = session.charts.filter { $0.provider == selection.chart.provider }
            let films = store.query == request ? store.films : []
            let film = films.first { $0.id == previewID } ?? films.first
            let preview = film.map { TVListFilm(film: $0) }
            HStack(alignment: .top, spacing: 65) {
                VStack(alignment: .leading, spacing: 24) {
                    header(selection, charts: charts)
                    results(films, selection: selection, request: request)
                        .id(request)
                }
                .frame(width: 785, alignment: .topLeading)
                if let preview {
                    let frame = cover.frame(preview, source: preview.pageCover)
                    CoverLayers(identity: frame.source.identity) {
                        TVDiscoveryInfo(item: frame.value, chart: true)
                    }
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(TVDiscoveryPreview(stage: cover, item: preview,
                                         neighbours: preview?.neighbours(in: films.map { TVListFilm(film: $0) }) ?? [],
                                         chart: true))
            .foregroundStyle(Cinema.ink)
            .tvVerticalMove { direction in
                guard case .charts? = nav.path.last?.screen, store.query == request else { return nil }
                switch (focus, direction) {
                case (.filter, .down):
                    if let first = films.first { return { focus = .film(first.id) } }
                    if store.loading == nil { return { focus = .footer } }
                case (.film(let id), .up) where id == films.first?.id:
                    if let field = firstFilter(selection, charts: charts) { return { focus = .filter(field) } }
                case (.footer, .up):
                    if let last = films.last { return { focus = .film(last.id) } }
                    if let field = firstFilter(selection, charts: charts) { return { focus = .filter(field) } }
                default: break
                }
                return nil
            }
            .onChange(of: focus) { _, next in
                if case .charts? = nav.path.last?.screen, returnTo == nil, case let .film(id) = next {
                    previewID = id
                }
            }
            .onAppear {
                if let returnTo {
                    let id = films.contains { $0.id == returnTo } ? returnTo : films.first?.id
                    previewID = id
                    focus = id.map(Stop.film) ?? .footer
                    self.returnTo = nil
                }
            }
            .task(id: request) {
                let firstVisit = store.query == nil
                let changed = store.query != request
                if changed { previewID = nil }
                await store.load(request, fetch: session.api.discoveryChart)
                guard !Task.isCancelled, case .charts? = nav.path.last?.screen, store.query == request else { return }
                // Keep a restored row or another filter chosen while the first page was loading.
                let initial = firstFilter(selection, charts: charts).map(Stop.filter)
                if changed && (focus == nil || (firstVisit && focus == initial)) {
                    focus = store.films.first.map { .film($0.id) } ?? .footer
                }
            }
        } else {
            TVMessage(text: "当前账号暂无可用榜单")
        }
    }

    private func header(_ current: ChartSelection, charts: [DiscoveryChart]) -> some View {
        let chart = current.chart
        return HStack(spacing: 9) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 38, weight: .bold)).foregroundStyle(Cinema.accent)
                .accessibilityHidden(true)
            menu(.title, value: chart, choices: charts, label: { $0.title }) { next in
                store.selection = ChartSelection(next, previous: current)
            }
            menu(.provider, value: chart.provider, choices: providers, label: { $0 }) { provider in
                if let first = session.charts.first(where: { $0.provider == provider }) {
                    store.selection = ChartSelection(first)
                }
            }
            if chart.id == "bangumi" {
                menu(.weekday, value: current.weekday, choices: Array(weekdays.indices),
                     label: { weekdays[$0] }) { day in
                    var next = current
                    next.weekday = day
                    store.selection = next
                }
            } else {
                menu(.kind, value: current.kind, choices: chart.kinds, label: chart.label(for:)) { kind in
                    var next = current
                    next.kind = kind
                    store.selection = next
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 82)
        .focusSection()
    }

    @ViewBuilder private func menu<T: Hashable>(_ field: Filter, value: T, choices: [T],
                                                label: @escaping (T) -> String, choose: @escaping (T) -> Void) -> some View {
        let tint = field == .title ? Cinema.ink : Cinema.quiet
        let name = Text(label(value))
            .font(field == .title ? .system(size: 43, weight: .bold) : .system(size: 27, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.72)
        if choices.count > 1 {
            Menu {
                ForEach(choices, id: \.self) { option in
                    Button {
                        if option != value { choose(option) }
                    } label: {
                        if option == value { Label(label(option), systemImage: "checkmark") }
                        else { Text(label(option)) }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    name
                    Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                }
                .padding(.horizontal, 10).frame(height: 66)
            }
            .buttonStyle(TVDetailLink(tint: tint))
            .focused($focus, equals: .filter(field))
            .accessibilityIdentifier("charts." + field.rawValue)
        } else {
            name.foregroundStyle(tint).padding(.horizontal, 10)
        }
    }

    private func firstFilter(_ current: ChartSelection, charts: [DiscoveryChart]) -> Filter? {
        if charts.count > 1 { return .title }
        if providers.count > 1 { return .provider }
        if current.chart.id == "bangumi" { return .weekday }
        return current.chart.kinds.count > 1 ? .kind : nil
    }

    private func results(_ films: [CompanionFilm], selection: ChartSelection, request: Query) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(Array(films.enumerated()), id: \.element.id) { index, film in
                    row(TVListFilm(film: film), rank: selection.ranked ? index + 1 : nil)
                        .tvAlignRow(when: focus == .film(film.id))
                }
                if store.query != request || (store.page == 0 && store.failure == nil && store.loading != .refresh) {
                    CinemaLoading("正在读取榜单")
                } else if store.more || store.failure != nil || films.isEmpty {
                    footer(request, empty: films.isEmpty)
                }
            }.padding(.vertical, 5)
        }.scrollIndicators(.hidden)
    }

    private func footer(_ request: Query, empty: Bool) -> some View {
        let retrying = store.failure != nil
        let next = retrying ? store.failedPage > 1 : store.more
        return VStack(spacing: 18) {
            if let failure = store.failure {
                Text(failure).foregroundStyle(Cinema.quiet)
            } else if empty && !next && store.loading == nil {
                Text(request["source"] == "trakt" ? "暂无推荐，请核对 Trakt 授权。" : "暂无内容")
                    .foregroundStyle(Cinema.quiet)
            }
            Button {
                Task {
                    guard store.query == request, store.loading == nil else { return }
                    let count = store.films.count
                    await store.load(request, next ? .next : .refresh, fetch: session.api.discoveryChart)
                    guard case .charts? = nav.path.last?.screen, store.query == request,
                          focus == .footer, store.failure == nil else { return }
                    if store.films.indices.contains(count) {
                        focus = .film(store.films[count].id)
                    } else if !store.more, let last = store.films.last {
                        focus = .film(last.id)
                    }
                }
            } label: {
                if store.loading != nil {
                    CinemaLoading(next ? "正在加载更多" : "正在读取榜单")
                } else {
                    Text(retrying ? "重试" : next ? "加载更多" : "刷新")
                }
            }
            .buttonStyle(TVButton())
            .focused($focus, equals: .footer)
            .accessibilityIdentifier(retrying ? "charts.retry" : next ? "charts.more" : "charts.refresh")
        }.padding(.vertical, 20)
    }

    private func row(_ item: TVListFilm, rank: Int?) -> some View {
        let active = focus == .film(item.id)
        let film = item.film
        return Button {
            returnTo = item.id
            nav.push(.detail(film))
        } label: {
            HStack(spacing: 22) {
                if let rank {
                    Text(String(rank))
                        .font(.system(size: 43, weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.45).frame(width: 65)
                        .foregroundStyle(active ? base : rank <= 3 ? Cinema.accent : Cinema.quiet)
                }
                TVArtwork(path: item.poster ?? item.backdrop, posterFallback: item)
                    .frame(width: 76, height: 114)
                    .clipShape(.rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 10) {
                    Text(film.title).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 18) {
                        if let date = film.weekday?.filmText ?? film.released?.filmText { Text(date) }
                        TVDiscoveryScore(item: item, size: 24)
                        if film.local == true { Image(systemName: "checkmark.circle.fill") }
                    }
                    .font(.system(size: 24, weight: .medium)).lineLimit(1).opacity(0.73)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18).padding(.vertical, 9)
            .foregroundStyle(active ? base : Cinema.ink)
            .background(active ? Cinema.ink : base.opacity(0.75), in: .rect(cornerRadius: 22))
        }
        .buttonStyle(ChartRowStyle())
        .focused($focus, equals: .film(item.id))
        .accessibilityLabel(filmLine(rank.map { "第 \($0) 名" }, item.accessibilityTitle, film.weekday))
        .accessibilityIdentifier("charts.film." + item.id)
    }
}

private struct ChartRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}
