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

// Locate the outer vertical scroll view without touching horizontal strips.
private struct TVHomeScrollMarker: UIViewRepresentable {
    let attach: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let marker = UIView()
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ view: UIView, context: Context) { attach(view) }
}

// A second press often arrives halfway through the first scroll. A cubic with
// a shared tangent keeps the current speed instead of easing in from rest again.
struct TVShelfMotion {
    let start: CGFloat
    let end: CGFloat
    let duration: TimeInterval
    let velocity: CGFloat

    init(from start: CGFloat, to end: CGFloat, velocity: CGFloat) {
        self.start = start
        self.end = end
        let distance = end - start
        duration = min(0.26, 0.15 + abs(distance) / 4_400)
        // Brake on reversal. Limit the incoming slope so the curve never overshoots.
        self.velocity = distance > 0
            ? min(max(0, velocity), 3 * distance / duration)
            : max(min(0, velocity), 3 * distance / duration)
    }

    func sample(at elapsed: TimeInterval) -> (y: CGFloat, velocity: CGFloat) {
        let t = min(1, max(0, elapsed / duration))
        let distance = end - start
        let y = start + distance * t * t * (3 - 2 * t) + velocity * duration * t * (1 - t) * (1 - t)
        let speed = (1 - t) * (6 * distance * t / duration + velocity * (1 - 3 * t))
        return (y, speed)
    }

    // Do not spend a missed refresh in one large catch-up step. Use the
    // current display interval, including lower refresh rates on a TV.
    static func frameStep(_ delta: TimeInterval, interval: TimeInterval) -> TimeInterval {
        min(max(0, delta), max(interval, 1.0 / 120) * 1.25)
    }
}

struct TVHome: View {
    let headerFocused: Bool
    let focusHomeTab: TVMoveAction
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var expandedFavorites = false
    @State private var feed: ForYouStore
    @State private var trending: [CompanionFilm] = []
    @State private var issue: String?
    @State private var ready = false
    @Environment(\.scenePhase) private var phase
    @State private var freshness = TVFreshness()

    init(session: CompanionSession, headerFocused: Bool, focusHomeTab: @escaping TVMoveAction) {
        self.headerFocused = headerFocused
        self.focusHomeTab = focusHomeTab
        _feed = State(initialValue: ForYouStore(api: session.api))
    }

    fileprivate struct Shelf: Identifiable {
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

    // Focus changes only invalidate the rows below. Preparing the entire library
    // feed again on every remote event stalls scrolling on a full home page.
    var body: some View {
        TVHomeRows(rows: shelves, headerFocused: headerFocused, focusHomeTab: focusHomeTab,
                   canShowCharts: canShowCharts, ready: ready, issue: issue,
                   expandedFavorites: $expandedFavorites, load: load)
            .task(id: nav.tab == .home && phase == .active && nav.path.isEmpty) {
                if nav.tab == .home, phase == .active, nav.path.isEmpty, freshness.isStale() { await load() }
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
        nav.filmTopics = TVFilmTopic.Index(rows.compactMap { row in
            row.topic.isEmpty ? nil : TVFilmTopic(id: row.id, title: row.title, items: row.topic)
        })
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

private struct TVHomeRows: View {
    typealias Shelf = TVHome.Shelf
    let rows: [Shelf]
    let headerFocused: Bool
    let focusHomeTab: TVMoveAction
    let canShowCharts: Bool
    let ready: Bool
    let issue: String?
    @Binding var expandedFavorites: Bool
    let load: () async -> Void

    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.isScrollEnabled) private var scrollingEnabled
    @FocusState private var focus: TVShelfNavigation.Stop?
    @Namespace private var contentSpace

    private enum ScrollTarget: Equatable {
        case top, shelf(String), list(String, following: Int), bottom
    }

    // Lists stop at each expanded film. Horizontal strips share one stop.
    private var scrollTarget: ScrollTarget? {
        guard !voiceOver, let focus else { return nil }
        let row: Shelf?
        switch focus {
        case let .item(id, _), let .topic(id): row = rows.first { $0.id == id }
        case .feature, .charts: row = rows.first
        case .allSaved: row = rows.first { $0.shelf == .saved }
        case .refresh: return .bottom
        }
        guard let row else { return nil }
        if row.posters { return row.featured ? .top : .shelf(row.id) }
        guard row.items.count <= TVFilmRows.inlineLimit, case .item(_, let id) = focus,
              let index = row.items.firstIndex(where: { $0.id == id }) else { return nil }
        return .list(row.id, following: row.items.count - index - 1)
    }

    // Layout and movement bookkeeping must not redraw the home feed as a strip scrolls.
    @MainActor private final class Cursor {
        weak var marker: UIView?
        var shelfFrames: [String: CGRect] = [:]

        private var scroller: UIScrollView? {
            var parent = marker?.superview
            while let view = parent {
                if let scroll = view as? UIScrollView { return scroll }
                parent = view.superview
            }
            return nil
        }

        private var link: CADisplayLink?
        private var motion: TVShelfMotion?
        private var elapsed: TimeInterval = 0
        private var lastFrame: (time: CFTimeInterval, y: CGFloat, velocity: CGFloat)?

        func stop() {
            link?.invalidate()
            link = nil
            motion = nil
            lastFrame = nil
        }

        func finish() {
            guard let motion else { return }
            stop()
            guard let scroll = scroller else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: motion.end), animated: false)
        }

        func align(_ target: ScrollTarget, reduced: Bool) {
            guard let scroll = scroller, scroll.window != nil,
                  !UIAccessibility.isVoiceOverRunning else { stop(); return }
            let inset = scroll.adjustedContentInset
            let height = scroll.bounds.height - inset.top - inset.bottom
            let bottom = max(0, scroll.contentSize.height - height)
            let offset: CGFloat
            switch target {
            case .top: offset = 0
            case .bottom: offset = bottom
            case .shelf(let id):
                guard let frame = shelfFrames[id] else { stop(); return }
                offset = min(bottom, max(0, frame.midY - height / 2))
            case let .list(id, following):
                guard let frame = shelfFrames[id] else { stop(); return }
                let center = TVFilmRows.selectedCenter(bottom: frame.maxY, following: following)
                offset = min(bottom, max(0, center - height / 2))
            }
            let y = offset - inset.top
            let start = lastFrame?.y ?? scroll.layer.presentation()?.bounds.minY ?? scroll.contentOffset.y
            if !reduced, motion?.end == y { return }
            guard !reduced, abs(start - y) > 0.5 else {
                stop()
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
                return
            }
            // The display link writes for the upcoming refresh. Re-sampling at
            // wall-clock time here could move us back behind that frame.
            motion = TVShelfMotion(from: start, to: y, velocity: lastFrame?.velocity ?? 0)
            elapsed = 0
            if lastFrame == nil { lastFrame = (CACurrentMediaTime(), start, 0) }
            if link == nil {
                let display = CADisplayLink(target: self, selector: #selector(step))
                display.add(to: .main, forMode: .common)
                link = display
            }
        }

        // Move the scroll view itself so the spotlight fade tracks the displayed
        // position, even when the user changes direction before the row settles.
        @objc private func step(_ display: CADisplayLink) {
            guard let motion, let previous = lastFrame, let scroll = scroller, scroll.window != nil,
                  !scroll.isDragging else { stop(); return }
            elapsed += TVShelfMotion.frameStep(display.targetTimestamp - previous.time,
                                               interval: display.targetTimestamp - display.timestamp)
            let sample = motion.sample(at: elapsed)
            lastFrame = (display.targetTimestamp, sample.y, sample.velocity)
            let point = CGPoint(x: scroll.contentOffset.x, y: sample.y)
            scroll.setContentOffset(point, animated: false)
            if elapsed >= motion.duration { stop() }
        }

        var viewports: [String: TVShelfViewport] = [:]
        var previous: TVShelfNavigation.Stop?
        var last: TVShelfNavigation.Stop?
        var x: CGFloat?
        var column = 0

        // tvOS may send the original button's move command on key-up, long after
        // native focus has crossed several shelves. Only complete a single step.
        func accepts(_ origin: TVShelfNavigation.Stop) -> Bool {
            origin == last || origin == previous
        }
    }
    @State private var cursor = Cursor()
    @State private var returnToResume: TVShelfNavigation.Stop?
    @State private var returnToSection: TVShelfNavigation.Stop?
    @State private var savedSelection: (id: String, index: Int)?

    private var playTarget: CompanionFilm? {
        // The hero can hold a previous preview while its image settles.
        // Only the button currently owning focus may choose the playback target.
        let film: CompanionFilm
        switch focus {
        case .feature:
            guard let row = rows.first, row.featured, let lead = row.items.first else { return nil }
            film = lead.film
        case let .item(shelf, id):
            guard let row = rows.first(where: { $0.id == shelf }),
                  let item = row.items.first(where: { $0.id == id }) else { return nil }
            if row.shelf == .resume { return item.film }
            film = item.film
        default: return nil
        }
        return film.local == true && film.tvMovieShortcut ? film : nil
    }

    var body: some View {
        Group {
            if !rows.isEmpty {
                ScrollView {
                    // The shelf count is bounded by HomeShelf. Keep the scroll position of
                    // each horizontal strip alive while its cards and list rows stay lazy.
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(rows) { row in
                            if row.singleResume && row.id == rows.first?.id && canShowCharts { chartsLink(first: row) }
                            Group {
                                if row.singleResume, let item = row.items.first {
                                    resume(item, in: row)
                                } else {
                                    shelfView(row)
                                }
                            }
                            .onGeometryChange(for: CGRect.self) { [contentSpace] in
                                $0.frame(in: .named(contentSpace))
                            } action: { cursor.shelfFrames[row.id] = $0 }
                        }
                        if let issue { Text(issue).foregroundStyle(Cinema.accent) }
                        Button("刷新发现", systemImage: "arrow.clockwise") { Task { await load() } }
                            .buttonStyle(TVButton())
                            .focused($focus, equals: .refresh)
                            .accessibilityIdentifier("home.refresh")
                    }.padding(.horizontal, 24).padding(.vertical, 13)
                    // Retain the original scrolling policy for the horizontal strips.
                    .environment(\.isScrollEnabled, scrollingEnabled)
                    .coordinateSpace(name: contentSpace)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        // The refresh button stays focused while new shelves arrive.
                        if scrollTarget == .bottom { cursor.align(.bottom, reduced: reduced) }
                    }
                    .background { TVHomeScrollMarker { cursor.marker = $0 } }
                }
                // Otherwise tvOS starts revealing the next card before our first
                // frame and the two scrolls can move the entire page back and forth.
                .scrollDisabled(scrollTarget != nil)
                .accessibilityIdentifier("films.scroll")
                .tvVerticalMove { route($0) }
                .onChange(of: scrollTarget) { _, target in
                    if let target { cursor.align(target, reduced: reduced) }
                    else if focus != nil || voiceOver { cursor.stop() }
                }
                .onChange(of: focus) { _, next in
                    guard let next else { return }
                    let previous = cursor.last
                    // A geometric focus search can bypass a short strip entirely when
                    // the previous column has no card below it. Keep the intervening
                    // shelf reachable even if tvOS committed the farther candidate.
                    if !voiceOver, nav.focusPage == .tab(.home),
                       case let .item(from, id) = previous, case let .item(to, _) = next,
                       from != to, let i = rows.firstIndex(where: { $0.id == from }),
                       let j = rows.firstIndex(where: { $0.id == to }), abs(j - i) > 1 {
                        rememberColumn(in: rows[i], item: id)
                        focus = target(in: rows[i + (j > i ? 1 : -1)], fromAbove: j > i)
                        return
                    }
                    cursor.previous = previous
                    cursor.last = next
                    // Short rows can put the native candidate one column over.
                    // Correct the column only after focus has actually moved up.
                    if rows.count > 1, rows[0].featured, case .item(rows[1].id, _) = previous,
                       case .item(rows[0].id, _) = next {
                        let expected = target(in: rows[0], fromAbove: false)
                        if expected != next { focus = expected }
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
        .tvQuickPlay(playTarget)
        .onChange(of: headerFocused) { _, entered in
            // The header has its own focus binding. A transient nil inside a lazy row
            // must not be mistaken for a completed move to the header.
            if entered { cursor.previous = nil; cursor.last = nil }
        }
        // A visited tab stays mounted. Leave it parked on its selected row
        // rather than resuming a partial movement after a tab switch or sleep.
        .onChange(of: nav.tab == .home && phase == .active) { _, visible in
            if !visible { cursor.finish() }
        }
        .onDisappear { cursor.finish() }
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
    }

    private func resume(_ item: TVListFilm, in row: Shelf) -> some View {
        let stop: TVShelfNavigation.Stop = .item(row.id, item.id)
        return Button {
            returnToResume = stop
            nav.push(.detail(item.film))
        } label: {
            TVResumeCard(title: row.title, item: item, focused: focus == stop)
        }
        .buttonStyle(TVButton(tile: true, zoom: false))
        .tvCardTilt(focused: focus == stop, radius: 24)
        .focused($focus, equals: stop)
        .onMoveCommand { direction in
            move(direction, from: item.id, in: row)
        }
        .onAppear {
            if returnToResume == stop {
                focus = stop
                returnToResume = nil
            }
        }
        .tvFilmMenu(item.film, shelf: row.id)
        .accessibilityIdentifier("resume." + item.id)
        .accessibilityLabel(filmLine(row.title, item.accessibilityTitle))
        .accessibilityHint("按确定查看作品详情")
    }

    private func rememberColumn(in row: Shelf, item id: String) {
        guard row.posters, !row.singleResume else { return }
        let items = row.visibleItems
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let viewport = cursor.viewports[row.id]
        if let x = cursor.x, let viewport, viewport.nearest(to: x, count: items.count) == i { return }
        cursor.x = viewport?.center(i)
        cursor.column = i
    }

    private func target(in row: Shelf, fromAbove: Bool) -> TVShelfNavigation.Stop {
        let items = row.visibleItems
        // A short shelf or a list shouldn't erase the column used on the next poster wall.
        let index: Int
        if !row.posters {
            index = fromAbove ? 0 : items.count - 1
        } else if let x = cursor.x, let viewport = cursor.viewports[row.id] {
            index = viewport.nearest(to: x, count: items.count)
        } else {
            index = min(cursor.column, items.count - 1)
        }
        return .item(row.id, items[index].id)
    }

    // One move advances one list entry or crosses one shelf boundary.
    private func route(_ direction: MoveCommandDirection, command: Bool = false) -> TVMoveAction? {
        guard let first = rows.first, let last = rows.last else { return nil }
        let down = direction == .down
        let origin = cursor.last
        let destination: TVShelfNavigation.Stop
        switch origin {
        case nil:
            guard headerFocused, down else { return nil }
            destination = first.featured ? .feature : target(in: first, fromAbove: true)
        case .feature where direction == .up:
            // The leading detail button may have no tab directly above it.
            return {
                guard cursor.last == .feature else { return }
                focusHomeTab()
            }
        case .feature, .charts:
            if down { destination = target(in: first, fromAbove: true) }
            else if origin == .charts && first.featured { destination = .feature }
            else { return nil }
        case .refresh:
            guard !down else { return nil }
            destination = target(in: last, fromAbove: false)
        case let .item(shelf, id):
            guard let r = rows.firstIndex(where: { $0.id == shelf }) else { return nil }
            let row = rows[r]
            if !row.posters, let i = row.items.firstIndex(where: { $0.id == id }) {
                let next = i + (down ? 1 : -1)
                if row.items.indices.contains(next) {
                    guard row.items.count <= TVFilmRows.inlineLimit else { return nil }
                    let item = row.items[next]
                    return {
                        guard cursor.last == origin else { return }
                        focus = .item(shelf, item.id)
                    }
                }
            }
            rememberColumn(in: row, item: id)
            if !down && r == 1 && first.featured && !command {
                // If a later focus environment rejects this candidate, the
                // original card can still complete the same move.
                if let origin { completeMove(direction, from: origin) }
                return nil
            }
            let index = r + (down ? 1 : -1)
            if rows.indices.contains(index) { destination = target(in: rows[index], fromAbove: down) }
            else if down { destination = .refresh }
            else if row.featured { destination = .feature }
            else { return nil }
        case .topic, .allSaved:
            guard let i = rows.firstIndex(where: {
                origin == .topic($0.id) || (origin == .allSaved && $0.shelf == .saved)
            }) else { return nil }
            if down { destination = target(in: rows[i], fromAbove: true) }
            else if i > 0 { destination = target(in: rows[i - 1], fromAbove: false) }
            else if rows[i].featured { destination = .feature }
            else { return nil }
        }
        return {
            guard cursor.last == origin else { return }
            focus = destination
        }
    }

    private func completeMove(_ direction: MoveCommandDirection, from origin: TVShelfNavigation.Stop) {
        nav.focusRoutes.completeVerticalMove(direction) {
            guard nav.focusPage == .tab(.home), phase == .active,
                  cursor.last == origin, focus == origin else { return nil }
            return route(direction, command: true)
        }
    }

    private func move(_ direction: MoveCommandDirection, from id: String, in row: Shelf) {
        if direction == .up || direction == .down {
            let origin: TVShelfNavigation.Stop = row.featured && id == row.items.first?.id ? .feature : .item(row.id, id)
            completeMove(direction, from: origin)
            return
        }
        guard direction == .left || direction == .right else { return }
        let items = row.visibleItems
        if row.featured, id == row.items.first?.id {
            guard cursor.accepts(.feature) else { return }
            if direction == .right { focus = .topic(row.id) }
            return
        }
        guard cursor.accepts(.item(row.id, id)), let i = items.firstIndex(where: { $0.id == id }) else { return }
        if direction == .left && (i == 0 || !row.posters) && !row.topic.isEmpty {
            rememberColumn(in: row, item: id)
            focus = .topic(row.id)
        } else if direction == .right, row.shelf == .saved, session.favorites.items.count > 10,
                  !row.posters || i == items.count - 1 {
            rememberColumn(in: row, item: id)
            focus = .allSaved
        }
    }

    private func shelfView(_ row: Shelf) -> some View {
        let navigation = TVShelfNavigation(shelf: row.id, focus: $focus, libraryAccess: session.can("我的媒体库"), viewport: { viewport in
            cursor.viewports[row.id] = viewport
        }) { id, direction in
            move(direction, from: id, in: row)
        }
        return VStack(alignment: .leading, spacing: 9) {
            if row.featured, let lead = row.items.first {
                TVSpotlight(title: row.title, lead: lead, films: row.visibleItems, navigation: navigation) {
                    shelfHeading(row)
                }
            } else {
                shelfHeading(row)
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
            Label("榜单", systemImage: "chart.line.uptrend.xyaxis")
                .font(.system(size: 29, weight: .semibold))
                .padding(.horizontal, 18).frame(height: 54)
        }
        .buttonStyle(TVDetailLink())
        .focused($focus, equals: .charts)
        .accessibilityIdentifier("home.charts")
        .onMoveCommand { direction in
            guard let row, cursor.accepts(.charts) else { return }
            if direction == .left && !row.topic.isEmpty { focus = .topic(row.id) }
        }
    }

    private func shelfHeading(_ row: Shelf) -> some View {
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
                    guard cursor.accepts(.topic(row.id)) else { return }
                    if direction == .right && charts { focus = .charts }
                    else if direction == .right { focus = target(in: row, fromAbove: true) }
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
                    guard cursor.accepts(.allSaved) else { return }
                    if direction == .left && charts { focus = .charts }
                    else if direction == .left { focus = target(in: row, fromAbove: true) }
                }
                .accessibilityIdentifier("home.saved.all")
            }
        }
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
                    TVTitleMark(logo: titleImage?.key == target?.key ? titleImage?.image : nil) {
                        Text(item.film.title).font(Cinema.heading(73))
                            .foregroundStyle(Cinema.ink).lineLimit(1).minimumScaleFactor(0.56)
                            .frame(maxWidth: 510, alignment: .leading)
                            .frame(height: 102)
                    }
                    .accessibilityLabel(Text(item.film.title))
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
        .task(id: [target?.key, focused ? "focused" : nil]) {
            guard let target else { titleImage = nil; return }
            let cache = session.filmLogos
            if !focused { await cache.preload([target], using: session.api) }
            let image = focused ? await cache.taskLogo(target, using: session.api) : await cache.pendingImage(target.key)
            guard !Task.isCancelled, cache === session.filmLogos else { return }
            titleImage = image.map { (target.key, $0) }
        }
    }
}
