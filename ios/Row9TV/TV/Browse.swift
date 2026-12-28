import SwiftUI

// Recheck on a later visit, never poll shelves while somebody is browsing.
struct TVVisit<Query: Equatable>: Equatable {
    let query: Query
    var revision = 0
}

struct TVFreshness {
    var loaded: ContinuousClock.Instant?
    var revision = 0

    func isStale(_ current: Int = 0) -> Bool {
        guard let loaded else { return true }
        return revision != current || loaded.duration(to: .now) > .seconds(120)
    }
}

struct TVHome: View {
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focus: TVShelfNavigation.Stop?
    @State private var column = 0
    @State private var returnToResume: TVShelfNavigation.Stop?
    @State private var returnToSection: TVShelfNavigation.Stop?
    @State private var expandedFavorites = false
    @State private var savedSelection: (id: String, index: Int)?

    @State private var feed: ForYouStore
    @State private var trending: [CompanionFilm] = []
    @State private var issue: String?
    @State private var ready = false
    @Environment(\.scenePhase) private var phase
    @State private var freshness = TVFreshness()

    init(session: CompanionSession) {
        _feed = State(initialValue: ForYouStore(api: session.api))
    }

    private struct Shelf: Identifiable {
        let shelf: HomeShelf?
        let title: String
        let items: [TVListFilm]
        let topic: [TVListFilm]
        var posters = true
        var featured = false
        var id: String { shelf?.rawValue ?? "picks" }
        var singleResume: Bool { posters && shelf == .resume && items.count == 1 }
        var visibleItems: [TVListFilm] { featured ? Array(items.dropFirst()) : items }

        init?(_ shelf: HomeShelf?, title: String, rows: [TVListFilm]) {
            var seen = Set<String>()
            let films = rows.filter { seen.insert($0.id).inserted }
            guard !films.isEmpty else { return nil }
            self.shelf = shelf
            self.title = title
            let opensTopic = shelf != .resume && shelf != .saved && films.count > 1
            topic = opensTopic ? films : []
            items = opensTopic ? Array(films.prefix(10)) : films
        }
    }

    private var personalShelves: [Shelf] {
        var sections: [Shelf] = []
        func add(_ shelf: HomeShelf?, _ title: String, _ rows: [TVListFilm]) {
            if let row = Shelf(shelf, title: title, rows: rows) { sections.append(row) }
        }
        func rows(_ items: [ForYouItem], showsLibraryStatus: Bool = true) -> [TVListFilm] {
            items.map { item in
                var film = CompanionFilm(home: item.resumeDetailItem)
                film.rating = film.rating ?? item.visibleRating
                return TVListFilm(film: film, program: item, showsLibraryStatus: showsLibraryStatus)
            }
        }
        add(nil, feed.lineupTitle, rows(feed.fullLineup, showsLibraryStatus: false))
        for shelf in session.homeLayout.layout.visible {
            switch shelf {
            case .saved:
                if session.canFavorite {
                    let saved = session.favorites.items
                    add(shelf, shelf.title, saved.prefix(expandedFavorites ? saved.count : 10).map { TVListFilm(film: $0) })
                }
            case .festival:
                if let festival = feed.festival {
                    add(shelf, filmLine(shelf.title, festival.genre), rows(festival.films))
                }
            case .resume: add(shelf, shelf.title, rows(feed.inProgress))
            default: add(shelf, shelf.title, rows(feed.sectionItems(shelf)))
            }
        }
        return sections
    }

    private var canShowCharts: Bool { session.can("探索") && !session.charts.isEmpty }

    private var needsTrending: Bool {
        session.homeLayout.layout.visible.contains(.trending) && personalShelves.allSatisfy { $0.shelf == .saved }
    }

    private var shelves: [Shelf] {
        var sections = personalShelves
        let visible = session.homeLayout.layout.visible
        if sections.allSatisfy({ $0.shelf == .saved }), let index = visible.firstIndex(of: .trending),
           let row = Shelf(.trending, title: HomeShelf.trending.title, rows: trending.map({ TVListFilm(film: $0) })) {
            let position = visible.prefix(index).contains(.saved) ? sections.count : 0
            sections.insert(row, at: position)
        }
        let layout = session.homeLayout.posters
        for i in sections.indices {
            let row = sections[i]
            sections[i].posters = row.shelf.map { layout[$0] } ?? layout.picks
            sections[i].featured = i == 0 && sections[i].posters && row.shelf != .resume && row.items.count > 1
        }
        return sections
    }

    var body: some View {
        let rows = shelves
        Group {
            if !rows.isEmpty {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(rows) { row in
                                if row.singleResume, let item = row.items.first {
                                    if row.id == rows.first?.id && canShowCharts { chartsLink(first: row) }
                                    resume(item, in: row, rows: rows)
                                } else {
                                    shelfView(row, in: rows)
                                }
                            }
                            if let issue { Text(issue).foregroundStyle(Cinema.accent) }
                            Button("刷新发现", systemImage: "arrow.clockwise") { Task { await load() } }
                                .buttonStyle(TVButton())
                                .focused($focus, equals: .refresh)
                                .onMoveCommand { direction in
                                    if direction == .up, let last = rows.last { enter(last, fromAbove: false) }
                                }
                        }.padding(.horizontal, 24).padding(.vertical, 13)
                    }.accessibilityIdentifier("films.scroll")
                    // A fast vertical swipe can land on the geometrically nearest card
                    // before onMoveCommand runs. Restore the intended column and hero together.
                    .onChange(of: focus) { previous, next in
                        guard let first = rows.first, case .item(first.id, _) = next else { return }
                        // Enter Continue Watching at the most recent title, not directly under the centered tab.
                        if previous == nil, first.shelf == .resume, first.posters, !first.singleResume {
                            enter(first, fromAbove: true)
                        }
                        guard first.featured, previous != .feature else { return }
                        if case .item(first.id, _) = previous { return }
                        if case .item = previous { enter(first, fromAbove: false) }
                        scroll.scrollTo(first.id, anchor: .top)
                    }
                }
            } else if !ready {
                CinemaLoading("正在读取推荐")
            } else {
                VStack {
                    if canShowCharts { chartsLink(first: nil) }
                    TVMessage(text: issue ?? "暂无推荐内容") { Task { await load() } }
                }
            }
        }
        .onChange(of: focus) { _, next in
            if case let .item(shelf, id) = next, shelf == HomeShelf.saved.rawValue,
               let i = rows.first(where: { $0.shelf == .saved })?.visibleItems.firstIndex(where: { $0.id == id }) {
                savedSelection = (id, i)
            } else if next != nil {
                savedSelection = nil
            }
        }
        .onAppear {
            if let returnToSection {
                focus = returnToSection
                self.returnToSection = nil
            }
            // Removing the focused favorite from its details also removes its focus target.
            if let savedSelection, let row = rows.first(where: { $0.shelf == .saved }),
               !row.visibleItems.contains(where: { $0.id == savedSelection.id }) {
                let index = min(savedSelection.index, row.visibleItems.count - 1)
                focus = .item(row.id, row.visibleItems[index].id)
            }
        }
        .task(id: nav.tab == .home && phase == .active && nav.path.isEmpty) {
            if nav.tab == .home, phase == .active, nav.path.isEmpty, freshness.isStale() { await load() }
        }
    }

    private func resume(_ item: TVListFilm, in row: Shelf, rows: [Shelf]) -> some View {
        let stop: TVShelfNavigation.Stop = .item(row.id, item.id)
        return Button {
            returnToResume = stop
            nav.push(.detail(item.film))
        } label: {
            TVResumeCard(title: row.title, item: item, focused: focus == stop)
        }
        .buttonStyle(TVButton(tile: true, zoom: false))
        .focused($focus, equals: stop)
        .onMoveCommand { direction in
            move(direction, from: item.id, in: row, rows: rows)
        }
        .onAppear {
            if returnToResume == stop {
                focus = stop
                returnToResume = nil
            }
        }
        .accessibilityIdentifier("resume." + item.id)
        .accessibilityLabel(filmLine(row.title, item.accessibilityTitle))
        .accessibilityHint("按确定查看作品详情")
    }

    private func enter(_ row: Shelf, fromAbove: Bool) {
        let items = row.visibleItems
        guard !items.isEmpty else { return }
        // A short shelf or a list shouldn't erase the column used on the next poster wall.
        let index = row.posters ? min(column, items.count - 1) : (fromAbove ? 0 : items.count - 1)
        focus = .item(row.id, items[index].id)
    }

    private func move(_ direction: MoveCommandDirection, from id: String, in row: Shelf, rows: [Shelf]) {
        let items = row.visibleItems
        let charts = row.id == rows.first?.id && canShowCharts
        if row.featured, id == row.items.first?.id, direction == .right {
            if !row.topic.isEmpty { focus = .topic(row.id) }
            else if charts { focus = .charts }
            return
        }
        guard let i = items.firstIndex(where: { $0.id == id }),
              let r = rows.firstIndex(where: { $0.id == row.id }) else { return }
        switch direction {
        case .left, .right:
            if direction == .left && (i == 0 || !row.posters) && !row.topic.isEmpty {
                focus = .topic(row.id)
                return
            }
            let next = i + (direction == .left ? -1 : 1)
            if row.posters && items.indices.contains(next) {
                column = next  // Let tvOS scroll horizontally.
            } else if direction == .right, row.shelf == .saved, session.favorites.items.count > 10 {
                focus = .allSaved
            } else if direction == .right && charts {
                focus = .charts
            }
        case .up, .down:
            let down = direction == .down
            if !row.posters && items.indices.contains(i + (down ? 1 : -1)) { return }
            if row.posters && min(column, items.count - 1) != i { column = i }
            let next = r + (down ? 1 : -1)
            if rows.indices.contains(next) { enter(rows[next], fromAbove: down) }
            else if down { focus = .refresh }
            else if row.featured { focus = .feature }
        default: break
        }
    }

    private func shelfView(_ row: Shelf, in rows: [Shelf]) -> some View {
        let navigation = TVShelfNavigation(shelf: row.id, focus: $focus) { id, direction in
            move(direction, from: id, in: row, rows: rows)
        }
        return VStack(alignment: .leading, spacing: 9) {
            if row.featured, let lead = row.items.first {
                TVSpotlight(title: row.title, lead: lead, films: row.visibleItems, navigation: navigation,
                            enter: { enter(row, fromAbove: true) }) {
                    shelfHeading(row, in: rows)
                }
            } else {
                shelfHeading(row, in: rows)
                if row.posters {
                    TVFilmStrip(items: row.items, resume: row.shelf == .resume, identifier: row.id,
                                fillFive: rows.first?.featured == true && rows.first?.items.count == 6, navigation: navigation)
                } else {
                    TVFilmRows(items: row.items, identifier: "home." + row.id, navigation: navigation) { film in
                        nav.push(.detail(film))
                    }
                }
            }
        }
        .animation(TVMotion.change(reduced), value: row.posters)
    }

    private func chartsLink(first row: Shelf?) -> some View {
        Button {
            returnToSection = .charts
            nav.push(.charts)
        } label: {
            Label("排行榜", systemImage: "chart.line.uptrend.xyaxis")
                .font(.system(size: 29, weight: .semibold))
                .padding(.horizontal, 18).frame(height: 54)
        }
        .buttonStyle(TVDetailLink())
        .focused($focus, equals: .charts)
        .accessibilityIdentifier("home.charts")
        .onMoveCommand { direction in
            guard let row else { return }
            if direction == .down { enter(row, fromAbove: true) }
            if direction == .left && !row.topic.isEmpty { focus = .topic(row.id) }
            if direction == .up && row.featured { focus = .feature }
        }
    }

    private func shelfHeading(_ row: Shelf, in rows: [Shelf]) -> some View {
        let charts = rows.first?.id == row.id && canShowCharts
        return HStack(spacing: 24) {
            if row.topic.isEmpty {
                Text(row.title).font(Cinema.heading(39)).lineLimit(1).accessibilityAddTraits(.isHeader)
            } else {
                Button {
                    returnToSection = .topic(row.id)
                    nav.push(.topic(row.title, row.topic))
                } label: {
                    HStack(spacing: 14) {
                        Text(row.title).font(Cinema.heading(39)).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 24, weight: .semibold))
                    }.frame(height: 54).padding(.horizontal, 16)
                }
                .buttonStyle(TVDetailLink()).padding(.leading, -16)
                .focused($focus, equals: .topic(row.id))
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(row.title + "，查看专题")
                .accessibilityIdentifier("home.topic." + row.id)
                .onMoveCommand { direction in
                    if direction == .right && charts { focus = .charts }
                    else if direction == .down || direction == .right { enter(row, fromAbove: true) }
                    else if direction == .up && row.featured { focus = .feature }
                }
            }
            Spacer()
            if charts { chartsLink(first: row) }
            if row.shelf == .saved && session.favorites.items.count > 10 {
                Button(expandedFavorites ? "收起" : "全部收藏 · \(session.favorites.items.count)",
                       systemImage: expandedFavorites ? "chevron.up" : "chevron.down") {
                    withAnimation(CinemaDisclosure.motion(reduceMotion: reduced)) { expandedFavorites.toggle() }
                }
                .buttonStyle(TVButton()).fixedSize()
                .focused($focus, equals: .allSaved)
                .onMoveCommand { direction in
                    if direction == .left && charts { focus = .charts }
                    else if direction == .down || direction == .left { enter(row, fromAbove: true) }
                }
                .accessibilityIdentifier("home.saved.all")
            }
        }
    }

    private func load() async {
        issue = nil
        if session.canSyncHome { await session.homeLayout.load() }
        guard !Task.isCancelled else { return }
        let saved = session.canFavorite && session.homeLayout.layout.visible.contains(.saved)
        async let favorites: Void = loadFavorites(ifVisible: saved)
        if session.can("我的媒体库") { await feed.reload() }
        await favorites
        guard !Task.isCancelled else { return }
        if saved { issue = session.favorites.error }
        if needsTrending {
            do {
                let response = try await session.api.fetchHomeFeed(group: .trending, filter: .week, region: nil, page: 1)
                try Task.checkCancellation()
                trending = response.data.items.map { item in
                    var film = CompanionFilm(home: item.mediaDetailItem)
                    film.rating = film.rating ?? item.ratings.first { $0.visibleSource != nil }
                    return film
                }
            } catch {
                if !Task.isCancelled { issue = error.displayMessage }
            }
        } else {
            trending = []
        }
        guard !Task.isCancelled else { return }
        let rows = shelves
        if rows.isEmpty { issue = issue ?? feed.errorMessage }
        nav.layoutSamples.home = Dictionary(uniqueKeysWithValues: rows.filter { $0.shelf != .saved }.map { row in
            (row.shelf.map(TVLayoutChoice.shelf) ?? .picks, Array(row.items.prefix(7)))
        })
        ready = true
        freshness.loaded = .now
    }

    private func loadFavorites(ifVisible visible: Bool) async {
        if visible { await session.favorites.reload(session.api) }
    }
}

struct TVResumeCard: View {
    let title: String
    let item: TVListFilm
    let focused: Bool

    var body: some View {
        TVFeature(title: title, item: item, focused: focused)
            .frame(height: 247)
            .overlay(alignment: .bottom) {
                if let progress = item.program?.progressPercent, progress.isFinite {
                    GeometryReader { proxy in
                        Rectangle().fill(Cinema.vermilion)
                            .frame(width: proxy.size.width * min(1, max(0, progress / 100)))
                    }.frame(height: 8).background(.black.opacity(0.45))
                        .clipShape(Capsule()).padding(.horizontal, 30).padding(.bottom, 12)
                }
            }
    }
}

/// Give the still its own portion of the spread instead of cropping it to the entire 8:1 strip.
private struct TVFeature: View {
    let title: String?
    let item: TVListFilm
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(CompanionSession.self) private var session
    @State private var titleImage: (key: String, image: UIImage)?

    private var target: FilmLogoTarget? {
        guard session.logoPreload, !session.legacy else { return nil }
        return FilmLogoTarget(item.film, library: session.can("我的媒体库"))
    }

    var body: some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            ZStack(alignment: .leading) {
                Cinema.wash
                TVArtwork(path: item.backdrop ?? item.poster, size: .large, previewPath: item.poster, backdropFallback: item)
                    .frame(width: width * 0.62)
                    .scaleEffect(focused && !reduced ? 1.035 : 1)
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black.opacity(0.18), location: 0.15),
                                               .init(color: .black, location: 0.45)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 16) {
                        Rectangle().frame(width: 45, height: 3)
                        if let title { Text(title).tracking(2) }
                        Text(filmLine(item.film.kind, item.season, item.status)).foregroundStyle(Cinema.quiet)
                    }
                    .font(.system(size: 26, weight: .semibold)).foregroundStyle(Cinema.accent).lineLimit(1)
                    if let target, titleImage?.key == target.key, let logo = titleImage?.image {
                        Image(uiImage: logo).resizable().scaledToFit()
                            .frame(maxWidth: 510, maxHeight: 102, alignment: .leading)
                            .accessibilityHidden(true)
                    } else {
                        Text(item.film.title).font(Cinema.heading(73))
                            .foregroundStyle(Cinema.ink).lineLimit(1).minimumScaleFactor(0.56)
                    }
                    let facts = item.program?.programFacts.filmText ?? filmLine(item.film.released, item.film.rating?.displayText)
                    if !facts.isEmpty {
                        Text(facts).font(.system(size: 27)).foregroundStyle(Cinema.quiet).lineLimit(1)
                    }
                }
                .frame(width: width * 0.43, alignment: .leading).padding(.leading, 49)
            }
            .overlay(alignment: .trailing) {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white).frame(width: 66, height: 66)
                    .background(focused ? Cinema.vermilion : Color.black.opacity(0.5), in: .circle)
                    .overlay(Circle().strokeBorder(.white.opacity(0.72), lineWidth: 2))
                    .padding(.trailing, 36)
            }
            .animation(TVMotion.change(reduced), value: focused)
        }
        .task(id: target) {
            guard let target else { titleImage = nil; return }
            let cache = session.filmLogos
            await cache.preload([target], using: session.api)
            let image = await cache.pendingImage(target.key)
            guard !Task.isCancelled, cache === session.filmLogos else { return }
            titleImage = image.map { (target.key, $0) }
        }
    }
}
