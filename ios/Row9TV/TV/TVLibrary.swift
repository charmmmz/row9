import SwiftUI

struct TVLibraryQuery: Equatable {
    var filter = ShelfFilters()
    var term = ""
    var browseSort = ShelfSort.added
    var searchSort = ShelfSort.relevance

    var sort: ShelfSort {
        get { term.isEmpty ? browseSort : searchSort }
        set {
            if term.isEmpty { browseSort = newValue }
            else { searchSort = newValue }
        }
    }

    // The shelf endpoint accepts movie / series, while result IDs use MOV: / TV:.
    enum Kind: String, CaseIterable {
        case all, movie, series

        var title: String {
            switch self {
            case .all: "全部"
            case .movie: "电影"
            case .series: "剧集"
            }
        }
    }

    var kind: Kind {
        get { Kind(rawValue: filter.kind) ?? .all }
        set { filter.kind = newValue.rawValue }
    }

    private var editionFilters: String {
        filmLine(filter.resolution.rawValue.filmText, filter.copies ? "多版本" : nil,
                 filter.lossless ? "无损环绕声" : nil)
    }
    private var subtitles: String? { filter.chinese == .missing ? "缺中文字幕" : nil }
    var secondary: String { filmLine(editionFilters, subtitles) }

    var conditions: String {
        filmLine(term.isEmpty ? nil : "「\(term)」", kind == .all ? nil : kind.title,
                 subtitles, editionFilters)
    }

    func parameters(sorting: Bool) -> [String: String] {
        var options = filter.parameters
        if sorting { options["sort"] = sort.rawValue }
        return options
    }
}

struct TVLibrary: View {
    let headerFocused: Bool
    @AppStorage private var list: Bool
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var scale
    @State private var cover = CoverStage<TVListFilm>()
    @State private var query = TVLibraryQuery()
    @State private var input = ""
    @State private var items: [TVListFilm] = []
    @State private var total: Int?
    @State private var pages = 0
    @State private var next: Int?
    @State private var loadingPage: Int?
    @State private var issue: String?
    @State private var failedPage = 1
    @State private var notice: String?
    @State private var request = UUID()
    @State private var applied: TVLibraryQuery?
    @State private var freshness = TVFreshness()
    @State private var selection: String?
    @State private var returning: String?
    @State private var enterAfter: ContinuousClock.Instant?
    @FocusState private var focus: Stop?
    @FocusState private var inControls: Bool
    @State private var returningToMenu = false

    private enum Stop: Hashable {
        case term, clear, kind(TVLibraryQuery.Kind), sort, filters, refresh, film(String), footer, reset

        var isControl: Bool {
            switch self {
            case .term, .clear, .kind, .sort, .filters, .refresh: true
            default: false
            }
        }
    }

    init(api: NastoolAPIClient, headerFocused: Bool) {
        self.headerFocused = headerFocused
        _list = AppStorage(wrappedValue: false, TVListPage.library.storageKey(for: api))
    }

    private var entry: Stop { session.unifiedSearch ? .kind(query.kind) : .term }
    private var canFilter: Bool { session.unifiedSearch && session.streamSpecs }
    private var active: Bool { nav.tab == .library && phase == .active && nav.path.isEmpty }
    private var refreshing: Bool { loadingPage == 1 && !items.isEmpty }
    private var refreshIssue: String? { !items.isEmpty && failedPage == 1 ? issue : nil }
    private var footerIssue: String? { refreshIssue == nil ? issue : nil }
    private var hasFooter: Bool { footerIssue != nil || next != nil || (loadingPage != nil && focus == .footer) }
    private var canReset: Bool { !query.conditions.isEmpty }

    var body: some View {
        let visit = active ? TVVisit(query: query, revision: nav.libraryRevision) : nil
        let current = items.first { $0.id == selection } ?? items.first
        let target = current.map { Stop.film($0.id) } ?? emptyTarget
        VStack(alignment: .leading, spacing: 0) {
            controls
                .onMoveCommand { if $0 == .down, let target { focus = target } }
            if let refreshIssue {
                Text(refreshIssue).font(.system(size: 25)).foregroundStyle(Cinema.accent).lineLimit(2)
                    .padding(.top, 14)
                    .accessibilityIdentifier("library.refresh.error")
            } else if let notice, issue == nil {
                Text(notice).font(.system(size: 25)).foregroundStyle(Cinema.quiet).lineLimit(2)
                    .padding(.top, 14)
            }
            if let current {
                results(current)
            } else {
                empty
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvCover(cover, value: current, source: current?.pageCover, neighbours: current?.neighbours(in: items) ?? [],
                 pixels: nav.coverPixels(activity: false, scale: scale), session: session, active: active)
        .onChange(of: headerFocused) { if headerFocused { enterAfter = nil } }
        .onChange(of: focus) { previous, stop in
            if case .film(let id) = stop {
                // A down swipe from the toolbar can first land on the nearest column.
                if previous?.isControl == true, let current, current.id != id {
                    focus = .film(current.id)
                    return
                }
                selection = id
            }
            if let stop, stop != .term { enterAfter = nil }
            if previous == .term && stop != nil { input = query.term }
        }
        .onAppear {
            if let returning {
                focus = items.contains(where: { $0.id == returning }) ? .film(returning) : target
                self.returning = nil
            }
        }
        .task(id: visit) {
            guard let visit else { enterAfter = nil; return }
            if applied != query || freshness.isStale(visit.revision) { await load() }
        }
        .task(id: active && !headerFocused && enterAfter != nil && (applied == query || issue != nil) ? target : nil) {
            guard active, !headerFocused, let enterAfter, let target, applied == query || issue != nil else { return }
            // Wait for the native keyboard to hand focus back to its field, as in Search.
            try? await Task.sleep(until: enterAfter, clock: .continuous)
            guard !Task.isCancelled, self.enterAfter == enterAfter else { return }
            focus = target
            self.enterAfter = nil
        }
    }

    private var emptyTarget: Stop? {
        if hasFooter { return .footer }
        return loadingPage == nil && canReset ? .reset : nil
    }

    private var empty: some View {
        VStack(spacing: 24) {
            if hasFooter {
                footer
            } else if loadingPage != nil || applied != query {
                CinemaLoading("正在读取片库")
            } else if canReset {
                Text("暂无符合条件的作品").font(Cinema.heading(39))
                Text(query.conditions).foregroundStyle(Cinema.quiet).lineLimit(2)
                Button("清空筛选", systemImage: "xmark.circle") {
                    query.filter = ShelfFilters()
                    clearSearch()
                    focus = entry
                }
                .buttonStyle(TVButton()).focused($focus, equals: .reset)
                .accessibilityIdentifier("library.reset")
            } else {
                TVMessage(text: "片库暂无作品")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
        .onMoveCommand { if $0 == .up { focus = entry } }
    }

    private var footer: some View {
        VStack(spacing: 18) {
            if let footerIssue { Text(footerIssue).foregroundStyle(Cinema.quiet).lineLimit(3) }
            Button {
                guard loadingPage == nil else { return }
                let page = footerIssue == nil ? next : failedPage
                if let page { Task { await load(page: page) } }
            } label: {
                if loadingPage != nil && !refreshing {
                    CinemaLoading(loadingPage == 1 ? "正在重试" : "正在加载更多")
                } else {
                    Text(footerIssue == nil ? "加载更多" : "重试")
                }
            }
            .buttonStyle(TVButton()).focused($focus, equals: .footer)
            .accessibilityIdentifier(footerIssue == nil ? "library.more" : "library.retry")
            .onMoveCommand { direction in
                guard direction == .up else { return }
                focus = selection.map(Stop.film) ?? items.last.map { .film($0.id) } ?? entry
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }
}

extension TVLibrary {
    static let columns = Array(repeating: GridItem(.flexible(), spacing: 27, alignment: .top), count: 7)
}

private extension TVLibrary {
    @ViewBuilder func results(_ item: TVListFilm) -> some View {
        let frame = cover.frame(item, source: item.pageCover)
        let preview = CoverLayers(identity: frame.source.identity) {
            TVLibraryPreview(item: frame.value, list: list)
        }
        if list {
            HStack(alignment: .bottom, spacing: 68) {
                scroll.frame(width: 777)
                preview.padding(.bottom, 52)
            }.padding(.top, 33).focusSection()
        } else {
            preview
                .frame(width: 1040, height: 222, alignment: .leading)
            scroll.focusSection()
        }
    }

    var scroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if list {
                    LazyVStack(spacing: 11) { cells }.padding(.vertical, 5)
                } else {
                    LazyVGrid(columns: Self.columns, spacing: 30) { cells }.padding(.vertical, 14)
                }
                if hasFooter { footer }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("films.scroll")
            .onAppear {
                if let selection, selection != items.first?.id { proxy.scrollTo(selection, anchor: .center) }
            }
        }
    }

    var cells: some View {
        ForEach(items) { item in
            Button {
                returning = item.id
                nav.push(.detail(item.film, filters: query.filter.filtersEditions ? query.filter : nil))
            } label: {
                TVLibraryFilm(item: item, list: list, focused: focus == .film(item.id))
            }
            .buttonStyle(TVMediaButton())
            .focused($focus, equals: .film(item.id))
            .accessibilityIdentifier("library." + item.id)
            .accessibilityLabel(item.accessibilityTitle)
            .accessibilityHint("按确定查看作品详情")
            .onMoveCommand { direction in
                let columns = list ? 1 : Self.columns.count
                if direction == .up && items.prefix(columns).contains(where: { $0.id == item.id }) {
                    focus = entry
                } else if direction == .down && items.suffix(columns).contains(where: { $0.id == item.id }) {
                    let lastCount = (items.count - 1) % columns + 1
                    if !items.suffix(lastCount).contains(where: { $0.id == item.id }), let last = items.last {
                        focus = .film(last.id)
                    } else if hasFooter {
                        focus = .footer
                    }
                }
            }
        }
    }
}

private extension TVLibrary {
    var controls: some View {
        HStack(spacing: 16) {
            search
            if let total, total > 0 {
                Text(total.formatted(.number.locale(Locale(identifier: "zh_CN"))) + " 部")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Cinema.ink.opacity(0.84))
                    .padding(.leading, 12).fixedSize()
                    .accessibilityIdentifier("library.total")
            }
            Spacer(minLength: 18)
            if session.unifiedSearch { kinds }
            if canFilter {
                sorting
                filters
            }
            Button {
                if loadingPage == nil { Task { await load() } }
            } label: {
                Group {
                    if refreshing { CinemaLoading("正在刷新片库", iconOnly: true) }
                    else { Image(systemName: "arrow.clockwise").font(.system(size: 29, weight: .medium)) }
                }
                .frame(width: 71, height: 71)
                .background(.black.opacity(0.52), in: .circle).background(.thinMaterial, in: .circle)
            }
            .buttonStyle(TVMastButton())
            .focused($focus, equals: .refresh)
            .accessibilityLabel(refreshing ? "正在刷新片库" : refreshIssue == nil ? "刷新" : "重试")
            .accessibilityIdentifier("library.refresh")
        }
        .frame(height: 74)
        .focusSection().focused($inControls)
        .onChange(of: inControls) { _, entered in
            guard entered, enterAfter == nil, focus != .term else { return }
            if returningToMenu { returningToMenu = false }
            else { focus = entry }
        }
    }

    var search: some View {
        let focused = focus == .term
        return HStack(spacing: 18) {
            Image(systemName: "magnifyingglass").font(.system(size: 27, weight: .medium)).accessibilityHidden(true)
            TextField("搜索片库", text: $input, prompt: Text("搜索片库")
                .foregroundStyle(focused ? Cinema.paper.opacity(0.74) : Cinema.ink.opacity(0.85)))
                .textFieldStyle(.plain).submitLabel(.search)
                .font(.system(size: 28, weight: .medium))
                .focused($focus, equals: .term).accessibilityIdentifier("library.term")
                .onSubmit {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    input = text
                    query.term = text
                    selection = nil
                    enterAfter = .now + .milliseconds(850)
                }
            if !input.isEmpty || !query.term.isEmpty {
                Button {
                    clearSearch()
                    focus = .term
                } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }
                .buttonStyle(TVMastButton()).focused($focus, equals: .clear)
                .accessibilityLabel("清空搜索").accessibilityIdentifier("library.clear")
            }
        }
        .padding(.horizontal, 28).frame(width: query.term.isEmpty && input.isEmpty ? 360 : 480, height: 72)
        .foregroundStyle(focused ? Cinema.paper : Cinema.ink.opacity(0.84))
        .background(focused ? Cinema.ink : .black.opacity(0.48), in: .capsule)
        .background(.thinMaterial, in: .capsule)
        .overlay(Capsule().strokeBorder(focused ? Cinema.accent : .clear, lineWidth: 4))
    }

    func clearSearch() {
        enterAfter = nil
        query.term = ""
        input = ""
    }

    var kinds: some View {
        HStack(spacing: 0) {
            ForEach(TVLibraryQuery.Kind.allCases, id: \.self) { kind in
                let selected = query.kind == kind
                Button { query.kind = kind } label: {
                    Text(kind.title)
                        .font(.system(size: 29, weight: .medium)).frame(width: 105, height: 59)
                        .foregroundStyle(selected ? Cinema.paper : Cinema.ink)
                        .background(selected ? Cinema.ink : .clear, in: .capsule)
                }
                .buttonStyle(TVMastButton()).focused($focus, equals: .kind(kind))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("library.kind." + kind.rawValue)
            }
        }
        .padding(6).background(.black.opacity(0.52), in: .capsule).background(.thinMaterial, in: .capsule)
    }

    var sorting: some View {
        Menu {
            ForEach(ShelfSort.allCases.filter { $0 != .relevance || !query.term.isEmpty }, id: \.self) { option in
                optionButton(option.label, selected: query.sort == option) { query.sort = option }
            }
        } label: {
            menuLabel(query.sort.label, icon: "arrow.up.arrow.down")
        }
        .buttonStyle(TVMastButton()).focused($focus, equals: .sort)
        .accessibilityIdentifier("library.sort").accessibilityLabel("排序").accessibilityValue(query.sort.label)
    }

    var filters: some View {
        let labels = query.secondary
        let title = labels.filmText ?? "筛选"
        return Menu {
            ForEach([ShelfFilters.Resolution.uhd, .fhd], id: \.self) { resolution in
                optionButton(resolution.rawValue, selected: query.filter.resolution == resolution) {
                    query.filter.resolution = query.filter.resolution == resolution ? .all : resolution
                }
            }
            optionButton("多版本", selected: query.filter.copies) { query.filter.copies.toggle() }
            optionButton("无损环绕声", selected: query.filter.lossless) { query.filter.lossless.toggle() }
            if session.subtitleCenter {
                optionButton("缺中文字幕", selected: query.filter.chinese == .missing) {
                    query.filter.chinese = query.filter.chinese == .missing ? .all : .missing
                }
            }
            if !labels.isEmpty {
                Button("清空更多筛选") {
                    returningToMenu = true
                    query.filter = ShelfFilters(kind: query.filter.kind)
                }
            }
        } label: {
            menuLabel(title, icon: "line.3.horizontal.decrease", selected: !labels.isEmpty)
        }
        .buttonStyle(TVMastButton()).focused($focus, equals: .filters)
        .accessibilityIdentifier("library.filters").accessibilityLabel("筛选").accessibilityValue(title)
    }

    func menuLabel(_ title: String, icon: String, selected: Bool = false) -> some View {
        HStack(spacing: 15) {
            Image(systemName: icon).font(.system(size: 25, weight: .semibold))
            ViewThatFits(in: .horizontal) {
                Text(title).fixedSize()
                Text("筛选 · \(title.components(separatedBy: " · ").count)").fixedSize()
            }.font(.system(size: 28, weight: .medium))
        }
        .foregroundStyle(selected ? Cinema.accent : Cinema.ink)
        .padding(.horizontal, 24).frame(height: 71)
        .background(.black.opacity(0.52), in: .capsule).background(.thinMaterial, in: .capsule)
    }

    func optionButton(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            returningToMenu = true
            action()
        } label: {
            if selected { Label(name, systemImage: "checkmark") }
            else { Text(name) }
        }
    }

    func load(page: Int = 1) async {
        let ticket = UUID()
        request = ticket
        let criteria = query
        let revision = nav.libraryRevision
        if applied != criteria {
            items = []
            next = nil
            total = nil
            notice = nil
            applied = nil
            selection = nil
            pages = 0
        }
        loadingPage = page
        issue = nil
        defer { if ticket == request { loadingPage = nil } }
        do {
            var updated = page == 1 ? [] : items
            let previousCount = updated.count
            var keys = Set(updated.map(\.id))
            var more = false
            var message: String?
            var count = page == 1 ? nil : total
            var last = page
            // Publish a consistent snapshot after replaying the visible pages.
            for number in page...max(pages, page) {
                let result = try await session.filmPage(criteria.term, library: true, page: number,
                                                        filters: criteria.parameters(sorting: canFilter))
                guard !Task.isCancelled, criteria == query, ticket == request else { return }
                for film in result.items where keys.insert(film.id).inserted {
                    updated.append(TVListFilm(film: film, showsLibraryStatus: false))
                }
                count = result.total ?? count
                message = result.notice ?? message
                last = number
                more = result.more ?? (number < (result.pages ?? 1))
                if !more { break }
            }
            let lostSelection = selection.map { !keys.contains($0) } ?? false
            items = updated
            nav.layoutSamples.library = Array(updated.prefix(14))
            applied = criteria
            pages = last
            total = count ?? (more ? nil : items.count)
            notice = message
            next = more ? last + 1 : nil
            freshness = TVFreshness(loaded: .now, revision: revision)
            if lostSelection { selection = nil }
            if active && !headerFocused {
                if focus == .footer && (updated.indices.contains(previousCount) || !more) {
                    let item = updated.indices.contains(previousCount) ? updated[previousCount] : updated.last
                    focus = item.map { .film($0.id) } ?? (canReset ? .reset : entry)
                } else if lostSelection, case .film = focus {
                    focus = items.first.map { .film($0.id) } ?? (canReset ? .reset : entry)
                }
            }
        } catch {
            if !Task.isCancelled && criteria == query && request == ticket {
                failedPage = page
                issue = error.displayMessage
            }
        }
    }
}
