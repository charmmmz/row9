import SwiftUI

struct TVSearch: View {
    let headerFocused: Bool
    @Environment(CompanionSession.self) private var session
    @Environment(\.displayScale) private var scale
    @State private var cover = CoverStage<Match>()
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @State private var freshness = TVFreshness()
    @State private var store: GlobalSearchStore
    @State private var input = ""
    @AppStorage private var list: Bool
    @State private var clearingRecent = false
    @State private var selections: [SelectionKey: SearchHit.ID] = [:]
    @State private var returning: SearchHit.ID?
    @State private var enterAfter: ContinuousClock.Instant?
    @State private var summaries: [String: String] = [:]
    @FocusState private var focus: Stop?

    private struct SelectionKey: Hashable {
        let source: SearchSource?
        let mediaType: String
    }

    fileprivate enum Stop: Hashable {
        case query, clear, submit, recent(String), clearRecent, scope(SearchSource?), type
        case result(SearchHit.ID), action(SearchSource)

        var isControl: Bool {
            switch self {
            case .query, .clear, .submit, .scope, .type: true
            default: false
            }
        }
    }

    init(session: CompanionSession, username: String, headerFocused: Bool) {
        self.headerFocused = headerFocused
        _store = State(initialValue: GlobalSearchStore(session: session, username: username))
        _list = AppStorage(wrappedValue: false, TVListPage.search.storageKey(for: session.api))
    }

    struct ResultGroup {
        let source: SearchSource
        let group: GlobalSearchStore.Group?
        let hits: [SearchHit]
        let showAll: Bool

        init(source: SearchSource, group: GlobalSearchStore.Group?, filtered: [SearchHit],
             grouped: Bool, list: Bool) {
            self.source = source
            self.group = group
            let limit = source == .activity ? source.previewCount : (list ? 5 : 6)
            hits = grouped ? Array(filtered.prefix(limit)) : filtered
            showAll = grouped && (filtered.count > limit || group?.cursor != nil)
        }

        var waiting: Bool { group == nil || group?.loading == .initial || group?.loading == .refresh }
        var empty: Bool { hits.isEmpty && group?.cursor == nil && group?.error == nil }
        var hasAction: Bool { showAll || group?.cursor != nil || group?.error != nil }
    }

    fileprivate struct Match: Identifiable {
        let source: SearchSource
        let hit: SearchHit
        var id: SearchHit.ID { hit.id }

        var film: CompanionFilm? {
            if case let .film(item) = hit { return item }
            return nil
        }

        var playMovie: CompanionFilm? {
            guard source == .library, let film, film.tvMovieShortcut else { return nil }
            return film
        }

        var artwork: CoverSource {
            switch hit {
            case .film(let film): TVListFilm(film: film).pageCover
            case .task(let task): CoverSource(path: task.backdrop, poster: task.image)
            }
        }
    }

    private var groups: [ResultGroup] {
        let visible = store.request.visible
        guard !store.term.isEmpty, !store.pending else { return [] }
        return [SearchSource.library, .online, .activity].filter(visible.contains).map { source in
            ResultGroup(source: source, group: store.groups[source], filtered: store.filtered(source),
                        grouped: visible.count > 1, list: list)
        }
    }

    var body: some View {
        let request = store.request
        let active = nav.tab == .search && phase == .active && nav.path.isEmpty
        let visit = active ? TVVisit(query: request, revision: nav.libraryRevision) : nil
        let sections = groups
        let matches = sections.flatMap { group in group.hits.map { Match(source: group.source, hit: $0) } }
        let key = SelectionKey(source: request.scope, mediaType: store.mediaType)
        let selection = selections[key]
        let index = matches.firstIndex { $0.id == selection } ?? 0
        let current = matches.isEmpty ? nil : matches[index]
        let neighbours = [index + 1, index - 1, index + 2].compactMap { i in
            matches.indices.contains(i) ? matches[i].artwork : nil
        }
        // A retry clears the error immediately. Keep its focus target until the response arrives.
        let actions = sections.filter { $0.waiting ? focus == .action($0.source) : $0.hasAction }
        let firstAction = actions.first.map { Stop.action($0.source) }
        let destination = current.map { Stop.result($0.id) } ?? firstAction
        let first = matches.first.map { Stop.result($0.id) }
            ?? (sections.contains(where: \.waiting) ? nil : firstAction)
        VStack(alignment: .leading, spacing: 0) {
            controls(request)
                .focusSection()
            if request.term.isEmpty {
                history.padding(.top, 25)
                Spacer(minLength: 0)
            } else {
                if input.trimmingCharacters(in: .whitespacesAndNewlines) != request.term {
                    Text("当前结果来自「\(request.term)」").font(.system(size: 24)).lineLimit(1)
                }
                if let current {
                    results(matches, current: current)
                }
                footer(sections, actions: actions, hasResults: current != nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 24).padding(.top, 10)
        .tvVerticalMove { direction in
            guard active else { return nil }
            let down = direction == .down
            let entry: Stop = request.term.isEmpty || request.sources.count < 2 ? .query : .scope(store.scope)
            if headerFocused, down { return { focus = entry } }
            if focus?.isControl == true {
                guard down else { return nil }
                let target = request.term.isEmpty ? store.recent.first.map(Stop.recent) : destination
                guard let target else { return nil }
                return { focus = target }
            }
            switch focus {
            case .result(let id):
                // Within a vertical list tvOS can repeat freely. Only intercept its edges.
                if !down, !list || id == matches.first?.id { return { focus = entry } }
                if down, !list || id == matches.last?.id, let firstAction { return { focus = firstAction } }
            case .action where !down:
                return { focus = current.map { .result($0.id) } ?? entry }
            case .recent(let word) where !down && store.recent.prefix(3).contains(word):
                return { focus = .query }
            default: break
            }
            return nil
        }
        .tvQuickPlay(current.flatMap { active && focus == .result($0.id) ? $0.playMovie : nil })
        .tvCover(cover, value: current, source: current?.artwork, neighbours: active ? neighbours : [],
                 pixels: nav.coverPixels(activity: false, scale: scale), session: session,
                 active: nav.tab == .search && phase == .active, shadeBottom: !list)
        .prefetchPosters(active && list ? neighbours.map(\.poster) : [], cache: nav.artwork.cards, api: session.api)
        .onChange(of: matches.prefix(6).map(\.id)) {
            // A layout preview never includes task rows or the user's query.
            let group = sections.first { $0.source != .activity && !$0.hits.isEmpty }
            nav.layoutSamples.searchSource = group?.source ?? .library
            nav.layoutSamples.search = group?.hits.prefix(6).compactMap { hit in
                if case .film(let film) = hit { return TVListFilm(film: film) }
                return nil
            } ?? []
        }
        .onChange(of: headerFocused) { if headerFocused { enterAfter = nil } }
        .onChange(of: focus) { _, next in
            if case .result(let id) = next, returning == nil, active,
               matches.contains(where: { $0.id == id }) {
                selections[key] = id
            }
            if let next, next != .query { enterAfter = nil }
        }
        .onAppear {
            if let returning {
                focus = matches.contains(where: { $0.id == returning }) ? .result(returning) : destination
                self.returning = nil
            }
        }
        .onChange(of: request.sources) {
            if let scope = store.scope, !store.sources.contains(scope) { store.scope = nil }
        }
        .task(id: visit) {
            guard let visit else { enterAfter = nil; return }
            if !request.term.isEmpty, !store.pending, freshness.isStale(visit.revision) {
                await store.refresh()
            } else {
                await store.search()
            }
            guard !Task.isCancelled else { return }
            freshness = TVFreshness(loaded: .now, revision: visit.revision)
            if groups.allSatisfy(\.empty) { enterAfter = nil }
        }
        .task(id: active && !headerFocused && enterAfter != nil ? first : nil) {
            // Releasing the software keyboard briefly restores the text field's focus.
            // Only fast replies need to wait for that transition. Manual navigation wins.
            guard active, !headerFocused, let enterAfter, let first else { return }
            try? await Task.sleep(until: enterAfter, clock: .continuous)
            guard !Task.isCancelled, self.enterAfter == enterAfter else { return }
            focus = first
            self.enterAfter = nil
        }
        .task(id: active && list ? current?.id : nil) {
            guard active, list, let current, case .film(let film) = current.hit else { return }
            await loadSummary(film)
        }
    }

    private func submit(keyboard: Bool = false) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { clear(); return }
        enterAfter = keyboard ? .now + .milliseconds(850) : .now
        selections.removeAll()
        if text == store.term {
            Task { await store.refresh() }
        } else {
            summaries.removeAll()
            store.text = text
        }
        store.remember()
    }

    private func clear() {
        input = ""
        store.reset()
        enterAfter = nil
        selections.removeAll()
        summaries.removeAll()
        focus = .query
    }

    @ViewBuilder private var history: some View {
        if !store.recent.isEmpty {
            VStack(alignment: .leading, spacing: 25) {
                TVHeading(title: "最近搜索")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 22), count: 3), spacing: 18) {
                    ForEach(store.recent, id: \.self) { word in
                        Button {
                            input = word
                            submit()
                        } label: {
                            Text(word).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(TVButton())
                        .focused($focus, equals: .recent(word))
                        .accessibilityHint("长按删除这条记录")
                        .contextMenu {
                            Button("删除这条记录", systemImage: "trash", role: .destructive) { store.removeRecent(word) }
                        }
                    }
                }.padding(10).focusSection()
                Button("清除记录") { clearingRecent = true }.buttonStyle(TVButton())
                    .focused($focus, equals: .clearRecent)
                    .confirmationDialog("清除最近搜索？", isPresented: $clearingRecent, titleVisibility: .visible) {
                        Button("清除最近搜索", role: .destructive) {
                            store.clearRecent()
                            focus = .query
                        }
                        Button("取消", role: .cancel) {}
                    }
            }
        }
    }

    private func controls(_ request: GlobalSearchStore.Request) -> some View {
        let empty = request.term.isEmpty
        let editing = focus == .query
        return HStack(spacing: 32) {
            HStack(spacing: 18) {
                TextField(store.prompt, text: $input, prompt: Text(store.prompt)
                    .foregroundStyle(editing ? Cinema.paper.opacity(0.74) : Cinema.ink.opacity(0.85)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(editing ? Cinema.paper : Cinema.ink)
                    .background(.black.opacity(editing ? 0 : 0.60), in: .capsule)
                    .submitLabel(.search)
                    .onSubmit {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                        submit(keyboard: true)
                    }
                    .accessibilityIdentifier("query")
                    .focused($focus, equals: .query)
                if !input.isEmpty || !empty {
                    Button(action: clear) {
                        Image(systemName: "xmark.circle.fill").frame(width: 49, height: 49)
                    }
                    .buttonStyle(TVMastButton())
                    .focused($focus, equals: .clear)
                    .accessibilityLabel("清空搜索")
                    .accessibilityIdentifier("search.clear")
                }
            }
            .font(.system(size: 29, weight: .medium)).foregroundStyle(Cinema.ink)
            .frame(maxWidth: empty ? .infinity : 703, minHeight: 78)
            if empty {
                if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("搜索", systemImage: "magnifyingglass") { submit() }
                        .buttonStyle(TVButton()).focused($focus, equals: .submit)
                        .accessibilityIdentifier("search.submit")
                }
            } else {
                Spacer(minLength: 0)
                if request.sources.count > 1 {
                    HStack(spacing: 0) {
                        scope(nil)
                        ForEach(request.sources, id: \.self) { source in scope(source) }
                    }
                    .padding(7).background(.black.opacity(0.48), in: .capsule)
                    .background(.thinMaterial, in: .capsule)
                }
                typeMenu
            }
        }
    }

    private func scope(_ source: SearchSource?) -> some View {
        let selected = store.scope == source
        return Button {
            if !selected {
                enterAfter = nil
                store.scope = source
            }
        } label: {
            Text(source?.rawValue ?? "全部")
                .font(.system(size: 30, weight: .medium))
                .padding(.horizontal, 32).frame(height: 62)
        }
        .buttonStyle(TVSegmentButton(selected: selected))
        .focused($focus, equals: .scope(source))
        .accessibilityIdentifier("search.scope." + (source?.rawValue ?? "all"))
    }

    private var typeMenu: some View {
        let choices = ["", "MOV", "TV"]
        func title(_ type: String) -> String { type.isEmpty ? "全部类型" : type == "MOV" ? "电影" : "剧集" }
        return Menu {
            ForEach(choices, id: \.self) { type in
                Button {
                    if store.mediaType != type { store.mediaType = type }
                } label: {
                    if type == store.mediaType { Label(title(type), systemImage: "checkmark") }
                    else { Text(title(type)) }
                }
            }
        } label: {
            HStack(spacing: 13) {
                Text(title(store.mediaType))
                Image(systemName: "chevron.down").font(.system(size: 20, weight: .semibold))
            }
            .font(.system(size: 29, weight: .medium)).frame(height: 75)
            .padding(.horizontal, 27).background(.black.opacity(0.53), in: .capsule)
            .background(.thinMaterial, in: .capsule)
        }
        .buttonStyle(TVMastButton())
        .focused($focus, equals: .type)
        .accessibilityIdentifier("search.type")
        .accessibilityLabel(title(store.mediaType))
        .accessibilityValue(title(store.mediaType))
    }
}

private extension TVSearch {
    @ViewBuilder func results(_ matches: [Match], current: Match) -> some View {
        let frame = cover.frame(current, source: current.artwork)
        let caption = preview(frame.value)
        if list {
            HStack(alignment: .bottom, spacing: 83) {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(matches) { match in
                            cell(match)
                                .tvAlignRow(when: focus == .result(match.id))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(width: 764, alignment: .top)
                .accessibilityIdentifier("films.scroll")
                caption
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 18)
            }
            .padding(.top, 28)
            .focusSection()
        } else {
            Spacer(minLength: 0)
            caption
                .frame(width: 980, alignment: .leading)
            Spacer(minLength: 0)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { i, match in
                        HStack(alignment: .top, spacing: 40) {
                            if i > 0 && matches[i - 1].source != match.source {
                                Rectangle().fill(Cinema.ink.opacity(0.22))
                                    .frame(width: 1, height: 385).padding(.horizontal, 8)
                            }
                            cell(match)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollClipDisabled().scrollIndicators(.hidden)
            .frame(height: 534)
            .accessibilityIdentifier("films.scroll")
            .focusSection()
        }
    }

    @ViewBuilder func preview(_ match: Match) -> some View {
        switch match.hit {
        case .film(let film):
            TVSearchPreview(item: TVListFilm(film: film), source: match.source, list: list,
                            overview: list ? overview(film) : nil)
        case .task(let task):
            VStack(alignment: .leading, spacing: 22) {
                Text(task.title).font(Cinema.heading(list ? 68 : 83)).lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityIdentifier("search.preview.title")
                HStack(spacing: 18) {
                    Text(filmLine(task.subtitle, task.statusTitle)).lineLimit(1)
                    if let formats = task.listFormats { FilmListFormats(formats: formats, singleLine: true) }
                }.font(.system(size: 28, weight: .medium))
            }
        }
    }

    func cell(_ match: Match) -> some View {
        let focused = focus == .result(match.id)
        return Button {
            returning = match.id
            switch match.hit {
            case .film(let film): nav.push(.detail(film))
            case .task(let task): nav.push(.activity(task.id))
            }
        } label: {
            switch match.hit {
            case .film(let film):
                TVSearchFilm(item: TVListFilm(film: film), source: match.source, list: list, focused: focused)
            case .task(let task):
                TVSearchTask(task: task, list: list, focused: focused)
            }
        }
        .buttonStyle(TVMediaButton())
        .focused($focus, equals: .result(match.id))
        .tvFilmMenu(match.film)
        .accessibilityIdentifier(match.identifier)
        .accessibilityLabel(match.label)
        .accessibilityHint(match.playMovie == nil ? "" : "按播放键在 Infuse 打开")
    }

    @ViewBuilder func footer(_ sections: [ResultGroup], actions: [ResultGroup], hasResults: Bool) -> some View {
        let loading = store.pending || sections.contains(where: \.waiting)
        let messages = store.feedback.map { $0.label(visibleCount: sections.count) }
        if !hasResults && !loading && messages.isEmpty && sections.allSatisfy(\.empty) {
            TVMessage(text: "没有找到相关内容")
        }
        if loading || !actions.isEmpty || !messages.isEmpty {
            HStack(spacing: 24) {
                if loading && !actions.contains(where: \.waiting) { CinemaLoading("正在搜索") }
                if !messages.isEmpty {
                    Text(messages.joined(separator: "　")).font(.system(size: 25))
                        .lineLimit(2).foregroundStyle(Cinema.quiet)
                }
                ForEach(actions, id: \.source) { action in
                    footerButton(action)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 70)
            .padding(.top, hasResults ? 0 : 32)
            .focusSection()
        }
    }

    func footerButton(_ section: ResultGroup) -> some View {
        let source = section.source
        let name = source.rawValue
        let retry = section.waiting || (section.group?.error != nil && section.group?.failedAppend != true)
        let showAll = !retry && section.showAll
        let identifier = retry ? "retry" : showAll ? "all" : "more"
        return Button {
            if showAll {
                store.scope = source
                focus = .scope(source)
            } else {
                Task {
                    guard store.groups[source]?.loading == nil else { return }
                    let ids = Set(section.hits.map(\.id))
                    let request = store.request
                    await store.load(source, more: !retry)
                    guard nav.tab == .search, nav.path.isEmpty, store.request == request,
                          focus == .action(source), store.groups[source]?.error == nil else { return }
                    let updated = store.filtered(source)
                    if let first = updated.first(where: { !ids.contains($0.id) }) {
                        focus = .result(first.id)
                    } else if store.groups[source]?.cursor == nil {
                        focus = updated.last.map { .result($0.id) } ?? .query
                    }
                }
            }
        } label: {
            if section.waiting || section.group?.loading == .more {
                CinemaLoading(section.waiting ? "正在搜索" + name : "正在加载更多")
                    .environment(\.colorScheme, focus == .action(source) ? .light : .dark)
            } else if retry { Text("重试" + name) }
            else if showAll { Label("查看全部\(name)结果", systemImage: "chevron.right") }
            else { Text(section.group?.error == nil ? "更多\(name)结果" : "重试本页") }
        }
        .buttonStyle(TVButton())
        .fixedSize()
        .focused($focus, equals: .action(source))
        .accessibilityIdentifier("search." + identifier + "." + name)
    }

    func overview(_ film: CompanionFilm) -> String? {
        if let text = film.overview?.filmText { return text }
        // The combined view hides an online duplicate, but its synopsis is still useful.
        if store.sources.contains(.online), let online = store.groups[.online]?.hits.first(where: { $0.id == .film(film.id) }),
           case .film(let duplicate) = online, let text = duplicate.overview?.filmText {
            return text
        }
        return summaries[film.id]
    }

    func loadSummary(_ film: CompanionFilm) async {
        guard overview(film) == nil, let id = film.catalogID, ["MOV", "TV"].contains(film.type),
              TVFactRequest.canRead(store.session.permissions), !store.session.legacy else { return }
        struct Summary: Decodable { let overview: String? }
        // Only request metadata for a settled selection. Never inspect files or tracks during a swipe.
        try? await Task.sleep(for: .milliseconds(330))
        guard !Task.isCancelled, overview(film) == nil,
              let summary: Summary = try? await store.session.api.companion("films/\(film.type)/\(id)/info"),
              !Task.isCancelled, let text = summary.overview?.filmText else { return }
        summaries[film.id] = text
    }
}

private extension TVSearch.Match {
    var identifier: String {
        let prefix = "result." + source.rawValue + "."
        switch hit {
        case .film(let film): return prefix + film.id
        case .task(let task): return prefix + String(task.id)
        }
    }

    var label: String {
        switch hit {
        case .film(let film):
            return filmLine(TVListFilm(film: film).accessibilityTitle, source.rawValue)
        case .task(let task):
            return filmLine(task.title, task.subtitle, task.statusTitle, source.rawValue)
        }
    }
}

private struct TVSearchTask: View {
    let task: InboxItem
    let list: Bool
    let focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let layout = list ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        let status = Label(filmLine(task.episode, task.statusTitle), systemImage: "clock.arrow.circlepath")
        layout {
            TVArtwork(path: task.image?.filmText ?? task.backdrop, size: list ? .thumbnail : .card,
                      initials: String(task.title.prefix(1)), alternatePath: task.backdrop)
                .frame(width: list ? 72 : 274, height: list ? 108 : 411)
                .clipShape(shape)
                .overlay { if !list && focused { shape.strokeBorder(Cinema.ink, lineWidth: 6) } }
            if list {
                VStack(alignment: .leading, spacing: 9) {
                    Text(task.title).font(.system(size: 34, weight: .semibold))
                    status.font(.system(size: 27, weight: .medium)).monospacedDigit().opacity(0.83)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text("动态").font(.system(size: 25)).opacity(0.8)
            } else {
                TVResultCaption(title: task.title, focused: focused) { status }
            }
        }
        .lineLimit(1)
        .frame(width: list ? nil : 274)
        .padding(.horizontal, list ? 22 : 0).padding(.vertical, list ? 11 : 0)
        .foregroundStyle(list && focused ? Cinema.paper : Cinema.ink)
        .background(list ? (focused ? Cinema.ink : Cinema.paper.opacity(0.82)) : .clear, in: shape)
    }
}
