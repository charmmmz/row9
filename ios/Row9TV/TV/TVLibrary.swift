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
    @State private var firstPage = 1
    @State private var pages = 0
    @State private var pageCount: Int?
    @State private var years = TVLibraryYearPages()
    @State private var dial: TVLibraryDialTarget?
    @State private var dialLanding: String?
    @State private var locating = false
    @State private var loadingBefore = false
    @State private var beforeIssue: String?
    @State private var next: Int?
    @State private var loadingPage: Int?
    @State private var issue: String?
    @State private var failedPage = 1
    @State private var notice: String?
    @State private var request = UUID()
    @State private var applied: TVLibraryQuery?
    @State private var freshness = TVFreshness()
    @State private var selection: String?
    @State private var gridColumn: Int?
    @State private var returning: String?
    @State private var enterAfter: ContinuousClock.Instant?
    @FocusState private var focus: Stop?

    private enum Stop: Hashable {
        case term, clear, kind(TVLibraryQuery.Kind), sort, filters, refresh, film(String), previous, footer, reset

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
    private var refreshing: Bool { loadingPage == 1 && !loadingBefore && !items.isEmpty }
    private var refreshIssue: String? { !items.isEmpty && failedPage == 1 ? issue : nil }
    private var footerIssue: String? { refreshIssue == nil ? issue : nil }
    private var hasFooter: Bool { footerIssue != nil || next != nil || (loadingPage != nil && focus == .footer) }
    private var canReset: Bool { !query.conditions.isEmpty }
    private var byYear: Bool { canFilter && query.sort == .year }
    private var canDial: Bool {
        guard active, !headerFocused, !refreshing, !loadingBefore, query == applied, returning == nil else { return false }
        if case .film = focus { return true }
        return dialLanding != nil
    }

    var body: some View {
        let visit = active ? TVVisit(query: query, revision: nav.libraryRevision) : nil
        let current = items.first { $0.id == selection } ?? items.first
        let target = current.map { Stop.film($0.id) } ?? emptyTarget
        let neighbours = current?.neighbours(in: items) ?? []
        VStack(alignment: .leading, spacing: 0) {
            controls
            if let current {
                results(current)
            } else {
                empty
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvQuickPlay(current.flatMap { item in
            active && focus == .film(item.id) && item.film.tvMovieShortcut ? item.film : nil
        })
        .tvDial(active: canDial, steps: byYear ? 10 : 7, interrupt: cancelDial) { turn($0) }
        .task(id: dial) {
            guard let dial else { return }
            await resolve(dial)
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled, dial == self.dial else { return }
            self.dial = nil
        }
        .onChange(of: canDial) { if !canDial { cancelDial() } }
        .tvVerticalMove { direction in
            guard active else { return nil }
            let down = direction == .down
            if headerFocused, down { return { focus = entry } }
            if focus?.isControl == true, down, let target { return { focus = target } }
            if focus == .previous { return { focus = down ? target : entry } }
            if focus == .footer || focus == .reset {
                guard !down else { return nil }
                return { focus = current.map { .film($0.id) } ?? entry }
            }
            guard case let .film(id) = focus, let index = items.firstIndex(where: { $0.id == id }) else { return nil }
            let columns = list ? 1 : Self.columns.count
            if let step = TVGridStep(from: index, direction: direction, count: items.count,
                                     columns: columns, preferredColumn: gridColumn) {
                // Keep native scrolling for full rows. Project a missing column onto the
                // last card and restore it when moving back up from that short row.
                guard abs(step.index - index) != columns else { return nil }
                let destination = items[step.index].id
                return {
                    gridColumn = step.column
                    focus = .film(destination)
                }
            }
            if !down { return { focus = firstPage > 1 ? .previous : entry } }
            if hasFooter { return { focus = .footer } }
            return nil
        }
        .tvCover(cover, value: current, source: current?.pageCover, neighbours: active ? neighbours : [],
                 pixels: nav.coverPixels(activity: false, scale: scale), session: session,
                 active: nav.tab == .library && phase == .active)
        .prefetchPosters(active && list ? neighbours.map(\.poster) : [], cache: nav.artwork.cards, api: session.api)
        .onChange(of: list) { gridColumn = nil; cancelDial() }
        .onChange(of: headerFocused) { if headerFocused { enterAfter = nil } }
        .onChange(of: focus) { previous, stop in
            if let dialLanding, stop != .film(dialLanding) { return }
            if case .film(let id) = stop, active, returning == nil {
                if selection != id { cancelDial() }
                if id != items.last?.id { gridColumn = nil }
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
                if let notice, footerIssue == nil, loadingPage == nil {
                    Text(notice).font(.system(size: 25)).foregroundStyle(Cinema.quiet)
                }
                footer
            } else if loadingPage != nil || applied != query {
                CinemaLoading("正在读取片库")
            } else if canReset {
                Text(notice ?? "暂无符合条件的作品").font(Cinema.heading(39))
                    .accessibilityValue(query.conditions)
                Button("清空筛选", systemImage: "xmark.circle") {
                    query.filter = ShelfFilters()
                    clearSearch()
                    focus = entry
                }
                .buttonStyle(TVButton()).focused($focus, equals: .reset)
                .accessibilityIdentifier("library.reset")
            } else {
                TVMessage(text: notice ?? "片库暂无作品")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
    }

    private var footer: some View {
        VStack(spacing: 18) {
            if let footerIssue { Text(footerIssue).foregroundStyle(Cinema.quiet).lineLimit(3) }
            Button {
                guard loadingPage == nil else { return }
                let page = footerIssue == nil ? next : failedPage
                if let page { Task { await load(page: page) } }
            } label: {
                if loadingPage != nil && !refreshing && !loadingBefore && !locating {
                    CinemaLoading(loadingPage == 1 ? "正在重试" : "正在加载更多")
                        .environment(\.colorScheme, focus == .footer ? .light : .dark)
                } else {
                    Text(footerIssue == nil ? "加载更多" : "重试")
                }
            }
            .buttonStyle(TVButton()).focused($focus, equals: .footer)
            .accessibilityIdentifier(footerIssue == nil ? "library.more" : "library.retry")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .focusSection()
    }
}

extension TVLibrary {
    private static let columnSpacing: CGFloat = 27
    static let columns = Array(repeating: GridItem(.flexible(), spacing: columnSpacing, alignment: .top), count: 7)
}

private extension TVLibrary {
    @ViewBuilder var feedback: some View {
        if let message = refreshIssue ?? notice {
            Text(message).font(.system(size: 25, weight: .medium))
                .foregroundStyle(refreshIssue == nil ? Cinema.ink : Cinema.accent).lineLimit(4)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.black.opacity(0.68), in: .rect(cornerRadius: 16))
                .accessibilityIdentifier(refreshIssue == nil ? "library.notice" : "library.refresh.error")
        }
    }

    @ViewBuilder func results(_ item: TVListFilm) -> some View {
        let frame = cover.frame(item, source: item.pageCover)
        let preview = TVLibraryPreview(item: frame.value, list: list)
        if list {
            HStack(alignment: .bottom, spacing: 68) {
                scroll.frame(width: 777)
                VStack(alignment: .leading) {
                    feedback
                    Spacer(minLength: 0)
                    preview.padding(.bottom, 52)
                }
            }.padding(.top, 33).focusSection()
        } else {
            // Reuse the preview's existing height so neither the grid nor the
            // current selection moves when a background refresh fails.
            HStack(spacing: 36) {
                preview.frame(width: 1040, alignment: .leading)
                Spacer(minLength: 0)
                feedback
            }.frame(height: 222)
            scroll.focusSection()
        }
    }

    var scroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if firstPage > 1 {
                    VStack(spacing: 14) {
                        if let beforeIssue { Text(beforeIssue).foregroundStyle(Cinema.quiet).lineLimit(2) }
                        Button {
                            guard loadingPage == nil else { return }
                            Task { await load(page: firstPage - 1, before: true) }
                        } label: {
                            if loadingBefore {
                                CinemaLoading("正在加载上一页")
                                    .environment(\.colorScheme, focus == .previous ? .light : .dark)
                            } else { Text(beforeIssue == nil ? "加载上一页" : "重试") }
                        }
                        .buttonStyle(TVButton()).focused($focus, equals: .previous)
                        .accessibilityIdentifier("library.previous")
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 20).focusSection()
                }
                if list {
                    LazyVStack(spacing: 11) { ForEach(items) { cell($0) } }.padding(.vertical, 5)
                } else {
                    TVGridRows(items: items, columns: Self.columns.count, columnSpacing: Self.columnSpacing, rowSpacing: 30) {
                        cell($0)
                    }.padding(.vertical, 14)
                }
                if hasFooter { footer }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("films.scroll")
            .task(id: dialLanding) {
                guard let id = dialLanding, let index = items.firstIndex(where: { $0.id == id }) else { return }
                if list { proxy.scrollTo(id, anchor: .center) }
                else { proxy.scrollTo(TVGridRowID(index: index / Self.columns.count), anchor: .center) }
                // Materialise the lazy row before handing it the focus ring.
                await Task.yield()
                guard !Task.isCancelled, active, !headerFocused, dialLanding == id else { return }
                focus = .film(id)
                dialLanding = nil
            }
            .onAppear {
                guard let selection, let i = items.firstIndex(where: { $0.id == selection }), i > 0 else { return }
                if list { proxy.scrollTo(selection, anchor: .center) }
                else { proxy.scrollTo(TVGridRowID(index: i / Self.columns.count), anchor: .center) }
            }
        }
    }

    func cell(_ item: TVListFilm) -> some View {
        Button {
            cancelDial()
            returning = item.id
            nav.push(.detail(item.film, filters: query.filter.filtersEditions ? query.filter : nil))
        } label: {
            TVLibraryFilm(item: item, list: list, focused: focus == .film(item.id))
        }
        .buttonStyle(TVMediaButton())
        .focused($focus, equals: .film(item.id))
        .accessibilityIdentifier("library." + item.id)
        .accessibilityLabel(item.accessibilityTitle)
        .accessibilityHint(item.film.tvMovieShortcut ? "按确定查看作品详情，按播放键在 Infuse 打开" : "按确定查看作品详情")
        .tvFilmMenu(item.film)
        .tvAlignRow(when: focus == .film(item.id))
        .onMoveCommand { direction in
            // A centred footer may have no candidate under the outermost columns.
            // Ignore a late release after native focus has already left this card.
            let width = list ? 1 : Self.columns.count
            guard direction == .down, focus == .film(item.id), hasFooter,
                  let index = items.firstIndex(where: { $0.id == item.id }),
                  index / width == (items.count - 1) / width else { return }
            focus = .footer
        }
    }
}

private extension TVLibrary {
    func cancelDial() {
        guard dial != nil || dialLanding != nil || locating else { return }
        dial = nil
        dialLanding = nil
        locating = false
    }

    func land(on id: String) {
        gridColumn = nil
        selection = id
        dialLanding = id
    }

    func turn(_ delta: Int) {
        guard canDial, delta != 0 else { return }
        let current: TVLibraryDialTarget
        if let dial {
            current = dial
        } else {
            guard case let .film(id) = focus, let index = items.firstIndex(where: { $0.id == id }) else { return }
            if byYear, let year = TVLibraryDialTarget.year(of: items[index].film) {
                current = .year(year)
            } else {
                current = .position(index)
            }
        }
        dial = current.moved(by: delta, in: items, preceding: firstPage > 1, following: next != nil)
    }

    func resolve(_ target: TVLibraryDialTarget) async {
        guard canDial, target == dial, !Task.isCancelled else { return }
        locating = false
        switch target {
        case .position(let position):
            if position >= items.count {
                try? await Task.sleep(for: .milliseconds(130))
                guard !Task.isCancelled, canDial, target == dial else { return }
            }
            while position >= items.count, let page = next {
                let count = items.count
                locating = true
                await load(page: page)
                guard canDial, target == dial, !Task.isCancelled else { return }
                locating = false
                if issue != nil { cancelDial(); return }
                if next == page || items.count == count { break }
            }
            guard !items.isEmpty else { return }
            let index = min(position, items.count - 1)
            if index != position { dial = .position(index) }
            land(on: items[index].id)
        case .year(let year):
            guard let index = target.closest(in: items), let nearest = TVLibraryDialTarget.year(of: items[index].film)
            else { return }
            let outside: ClosedRange<Int>?
            if firstPage > 1, let first = items.first, let latest = TVLibraryDialTarget.year(of: first.film),
               year > latest {
                outside = 1...(firstPage - 1)
            } else if let next, let last = items.last, let earliest = TVLibraryDialTarget.year(of: last.film),
                      year < earliest {
                outside = next...max(next, pageCount ?? next)
            } else {
                outside = nil
            }
            if let outside {
                // Coalesce rapid turns. Only the final out-of-window target
                // should start a page search when the user spins the ring.
                do {
                    try await Task.sleep(for: .milliseconds(180))
                    guard canDial, target == dial else { return }
                    locating = true
                    let criteria = query
                    let match = try await years.find(year, in: outside) { number in
                        try await session.filmPage(criteria.term, library: true, page: number,
                                                   filters: criteria.parameters(sorting: true))
                    }
                    guard !Task.isCancelled, canDial, query == criteria, target == dial else { return }
                    locating = false
                    if let match, abs(match.year - year) < abs(nearest - year) {
                        show(match)
                        return
                    }
                } catch {
                    guard !Task.isCancelled, canDial, target == dial else { return }
                    cancelDial()
                    failedPage = 1
                    issue = error.displayMessage
                    return
                }
            }
            if let selected = items.first(where: { $0.id == selection }),
               TVLibraryDialTarget.year(of: selected.film) == nearest { return }
            land(on: items[index].id)
        }
    }

    func show(_ match: TVLibraryYearPages.Match) {
        let response = match.response
        var keys = Set<String>()
        items = response.items.filter { keys.insert($0.id).inserted }
            .map { TVListFilm(film: $0, showsLibraryStatus: false) }
        firstPage = match.number
        pages = match.number
        pageCount = response.pages ?? pageCount
        total = response.total ?? total
        next = (response.more ?? (pages < (pageCount ?? pages))) ? pages + 1 : nil
        issue = nil
        beforeIssue = nil
        notice = response.notice
        land(on: response.items[match.index].id)
    }
}

private extension TVLibrary {
    var controls: some View {
        HStack(spacing: 16) {
            search
            if let dial {
                TVLibraryDialIndicator(target: dial, waiting: locating)
            } else if let total, total > 0 {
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
        .focusSection()
    }

    var search: some View {
        let focused = focus == .term
        return HStack(spacing: 18) {
            TextField("搜索片库", text: $input, prompt: Text("搜索片库")
                .foregroundStyle(focused ? Cinema.paper.opacity(0.74) : Cinema.ink.opacity(0.85)))
                .textFieldStyle(.plain).submitLabel(.search)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
                .background(.black.opacity(focused ? 0 : 0.60), in: .capsule)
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
        .frame(width: query.term.isEmpty && input.isEmpty ? 360 : 480, height: 72)
        .foregroundStyle(Cinema.ink)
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
                }
                .buttonStyle(TVSegmentButton(selected: selected)).focused($focus, equals: .kind(kind))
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
        Button(action: action) {
            if selected { Label(name, systemImage: "checkmark") }
            else { Text(name) }
        }
    }

    func load(page: Int = 1, before: Bool = false) async {
        let refresh = page == 1 && !before
        if refresh {
            cancelDial()
            years = TVLibraryYearPages()
        }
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
            gridColumn = nil
            firstPage = 1
            pageCount = nil
            pages = 0
        }
        loadingBefore = before
        beforeIssue = nil
        loadingPage = page
        issue = nil
        defer {
            if ticket == request {
                loadingPage = nil
                loadingBefore = false
            }
        }
        do {
            var updated = refresh ? [] : items
            let previousCount = updated.count
            var keys = Set(updated.map(\.id))
            var more = false
            var message: String?
            var count = refresh ? nil : total
            var last = page
            // After a year jump replay only the contiguous window on screen.
            let start = refresh ? firstPage : page
            let end = refresh ? max(pages, start) : page
            for number in start...end {
                let result = try await session.filmPage(criteria.term, library: true, page: number,
                                                        filters: criteria.parameters(sorting: canFilter))
                guard !Task.isCancelled, criteria == query, ticket == request else { return }
                pageCount = result.pages ?? pageCount
                if before {
                    let earlier = result.items.filter { keys.insert($0.id).inserted }
                        .map { TVListFilm(film: $0, showsLibraryStatus: false) }
                    items = earlier + items
                    firstPage = number
                    if active, focus == .previous, let id = earlier.last?.id ?? items.first?.id {
                        land(on: id)
                    }
                    return
                }
                for film in result.items where keys.insert(film.id).inserted {
                    updated.append(TVListFilm(film: film, showsLibraryStatus: false))
                }
                count = result.total ?? count
                message = result.notice ?? message
                last = number
                more = result.more ?? (number < (result.pages ?? 1))
                if !more { break }
            }
            if refresh, start > 1, updated.isEmpty {
                firstPage = 1
                pages = 0
                await load()
                return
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
                if before {
                    beforeIssue = error.displayMessage
                    return
                }
                failedPage = page
                issue = error.displayMessage
            }
        }
    }
}
