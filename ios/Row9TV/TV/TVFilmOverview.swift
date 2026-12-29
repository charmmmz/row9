import SwiftUI

extension FilmCatalog {
    // Local libraries sometimes have just names. Enrich those names with the matching
    // credit, while retaining distinct people with the same name and different IDs.
    var tvCredits: [Credit] {
        func inRole(_ role: String, names: [String]) -> [Credit] {
            let entries = (people ?? []).filter { $0.role == role && $0.name.filmText != nil }
            var used = Set<String>()
            var result: [Credit] = []
            for name in names.compactMap(\.filmText) {
                let credits = entries.filter { $0.name.filmText == name }
                let matches = credits.isEmpty ? [Credit(id: "name:" + name, name: name, role: role,
                                                        image: nil, character: nil)] : credits
                result += matches.filter { used.insert($0.identity).inserted }
            }
            return result + entries.filter { used.insert($0.identity).inserted }
        }
        return inRole("creator", names: directors ?? []) + inRole("actor", names: cast ?? [])
    }
}

private struct TVReveal: View {
    let title: String
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button {
            withAnimation(CinemaDisclosure.motion(reduceMotion: reduced)) { expanded.toggle() }
        } label: {
            HStack(spacing: 9) {
                Text(expanded ? "收起" : title)
                Image(systemName: "chevron.down").font(.system(size: 21, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .font(.system(size: 25, weight: .medium))
            .padding(.horizontal, 17).frame(height: 54)
        }
        .buttonStyle(TVDetailLink(tint: Cinema.accent))
        .accessibilityValue(expanded ? "已展开" : "已收起")
    }
}

struct TVFilmOverview: View {
    let film: CompanionFilm
    let catalog: FilmCatalog?
    let loading: Bool
    @Binding var expandedCast: Bool
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @FocusState private var focused: String?
    @State private var returnTo: String?
    @State private var loadedCast = false
    @FocusState private var relatedFocus: TVShelfNavigation.Stop?

    var body: some View {
        let credits = catalog?.tvCredits ?? []
        let original = (catalog?.original_title ?? film.original_title)?.filmText
        let facts = film.isTV ? filmLine(original == (catalog?.title ?? film.title) ? nil : original,
                                         catalog?.countries?.joined(separator: "、"),
                                         catalog?.languages?.joined(separator: "、"), catalog?.premiere, film.weekday) : ""
        let synopsis = catalog?.overview?.filmText ?? film.overview?.filmText
        let related = session.can("探索") ? (catalog?.related ?? []).filter { $0.id != film.id } : []
        VStack(alignment: .leading, spacing: 24) {
            if !facts.isEmpty {
                Text(facts).font(.system(size: 26)).foregroundStyle(Cinema.quiet)
            }
            if synopsis != nil || !credits.isEmpty {
                HStack(alignment: .top, spacing: 64) {
                    if let synopsis {
                        TVSynopsis(text: synopsis, title: catalog?.title?.filmText ?? film.title,
                                   enterRelated: related.first.map { first -> TVMoveAction in
                                       { relatedFocus = .item("related", first.id) }
                                   })
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !credits.isEmpty {
                        cast(credits).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .focusSection()
            }
            if !related.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    TVDetailHeading(title: "相似作品", showRule: false)
                    TVFilmStrip(items: related.map { TVListFilm(film: $0) },
                                navigation: TVShelfNavigation(shelf: "related", focus: $relatedFocus) { _, _ in })
                }
                .padding(.top, credits.isEmpty ? 0 : 56)
            }
            if !loading && synopsis == nil && facts.isEmpty && credits.isEmpty && related.isEmpty {
                Text("暂无更多作品资料").foregroundStyle(Cinema.quiet)
            }
        }
        .onAppear {
            if let returnTo { focused = returnTo; self.returnTo = nil }
        }
    }

    private func cast(_ credits: [FilmCatalog.Credit]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TVDetailHeading(title: "主创与演员", showRule: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if credits.count > 4 {
                    TVReveal(title: "全部 \(credits.count) 人", expanded: $expandedCast)
                        .accessibilityIdentifier("detail.cast")
                }
            }.frame(height: 70)
            grid(credits.prefix(4), compactRoles: credits.count > 4 && !expandedCast)
            if credits.count > 4 {
                grid(credits.dropFirst(4), loadImages: expandedCast || loadedCast)
                    .disabled(!expandedCast)
                    .cinemaReveal(expandedCast)
                    .onChange(of: expandedCast) { if expandedCast { loadedCast = true } }
            }
        }
    }

    private func grid(_ people: ArraySlice<FilmCatalog.Credit>, loadImages: Bool = true,
                      compactRoles: Bool = false) -> some View {
        LazyVStack(spacing: 17) {
            ForEach(Array(stride(from: people.startIndex, to: people.endIndex, by: 4)), id: \.self) { start in
                let row = people[start..<min(start + 4, people.endIndex)]
                let cards = creditRow(row, loadImages: loadImages, compactRoles: compactRoles)
                if row.contains(where: { canOpen($0) }) {
                    cards
                } else {
                    // A row with no links is a single scroll stop, even with VoiceOver.
                    let key = "credits.\(start)"
                    cards
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isStaticText)
                        .focusable().focused($focused, equals: key)
                        .background(focused == key ? Cinema.wash : .clear, in: .rect(cornerRadius: 18))
                        .accessibilityIdentifier(key)
                }
            }
        }.padding(.top, 8).focusSection()
    }

    private func canOpen(_ person: FilmCatalog.Credit) -> Bool {
        session.canBrowsePeople && film.mediaID != nil && person.personID != nil
    }

    private func creditRow(_ people: ArraySlice<FilmCatalog.Credit>, loadImages: Bool, compactRoles: Bool) -> some View {
        HStack(alignment: .top, spacing: 17) {
            ForEach(people, id: \.identity) { person in
                let role = person.role == "creator" ? (film.isTV ? "创剧人" : "导演") : person.character?.filmText ?? "演员"
                let card = VStack(spacing: 6) {
                    TVArtwork(path: loadImages ? person.image : nil, size: .thumbnail, initials: String(person.name.prefix(1)))
                        .frame(width: 116, height: 116).clipShape(Circle())
                    Text(person.name).font(.system(size: 26, weight: .medium))
                        .lineLimit(2).minimumScaleFactor(0.81).frame(height: 64)
                    let shortRole = role.components(separatedBy: " / ").first?.filmText ?? role
                    Text(compactRoles ? shortRole : role).font(.system(size: 24))
                        .lineLimit(compactRoles ? 1 : 2)
                        .minimumScaleFactor(0.81).opacity(0.8)
                }
                .multilineTextAlignment(.center)
                .padding(.vertical, 6).padding(.horizontal, 2)
                .frame(maxWidth: .infinity)
                if canOpen(person), let id = person.personID {
                    Button {
                        returnTo = person.identity
                        nav.push(.person(person, isTV: film.isTV))
                    } label: { card }
                    .buttonStyle(TVDetailLink())
                    .focused($focused, equals: person.identity)
                    .accessibilityLabel(filmLine(person.name, role))
                    .accessibilityIdentifier("credit.\(id)")
                } else {
                    card
                        .foregroundStyle(Cinema.ink)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(filmLine(person.name, role))
                }
            }
            ForEach(people.count..<4, id: \.self) { _ in Color.clear.frame(height: 1) }
        }
    }
}

struct TVFilmography: View {
    let credit: FilmCatalog.Credit
    @Environment(CompanionSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var profile: PersonProfile?
    @State private var failedPortraits = Set<String>()
    @State private var kind: String
    @State private var visited: Set<String>
    @State private var movies = FilmographyResults()
    @State private var shows = FilmographyResults()
    @State private var previewByKind: [String: String] = [:]
    @State private var gridColumn: Int?
    @FocusState private var focus: String?
    @Namespace private var indicator

    init(credit: FilmCatalog.Credit, isTV: Bool) {
        self.credit = credit
        let initial = isTV ? "TV" : "MOV"
        _kind = State(initialValue: initial)
        _visited = State(initialValue: [initial])
    }

    private var works: FilmographyResults { kind == "TV" ? shows : movies }

    private var portrait: String? {
        [profile?.image, credit.image].compactMap { $0?.filmText }.first { !failedPortraits.contains($0) }
    }

    private var preview: CompanionFilm? {
        works.items.first { $0.id == focus }
            ?? works.items.first { $0.id == previewByKind[kind] }
            ?? works.items.first
    }

    private func move(_ direction: MoveCommandDirection) -> TVMoveAction? {
        guard let focus else { return nil }
        if focus == "MOV" || focus == "TV" {
            guard direction == .down, let preview else { return nil }
            return { self.focus = preview.id }
        }
        guard let index = works.items.firstIndex(where: { $0.id == focus }) else { return nil }
        if direction == .up && index < TVPersonFilms.columns { return { self.focus = kind } }
        guard let step = TVGridStep(from: index, direction: direction, count: works.items.count,
                                    columns: TVPersonFilms.columns, preferredColumn: gridColumn) else { return nil }
        let id = works.items[step.index].id
        return {
            gridColumn = step.column
            self.focus = id
        }
    }

    var body: some View {
        if session.canBrowsePeople, let id = credit.personID {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        heading.id("person.top")
                        if let biography = profile?.biography?.filmText {
                            TVSynopsis(text: biography, title: credit.name, compact: true)
                                .frame(width: 855, alignment: .leading)
                        }
                        tabs(personID: id).padding(.top, 25)
                        TVPersonFilms(id: id, kind: kind, works: works, focus: $focus)
                            .id(kind)
                            .padding(.top, 27)
                    }
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: focus) { previous, next in
                    guard let next else { return }
                    if let index = works.items.firstIndex(where: { $0.id == next }) {
                        previewByKind[kind] = next
                        guard index < TVPersonFilms.columns,
                              !works.items.prefix(TVPersonFilms.columns).contains(where: { $0.id == previous }) else { return }
                    } else {
                        guard next == "MOV" || next == "TV", previous != "MOV", previous != "TV" else { return }
                    }
                    withAnimation(TVMotion.change(reduced)) { proxy.scrollTo("person.top", anchor: .top) }
                }
            }
            .scrollIndicators(.hidden)
            .defaultFocus($focus, kind)
            .tvVerticalMove(move)
            .background {
                ZStack {
                    Color(white: 0.04)
                    if let preview {
                        let backdrop = TVListFilm(film: preview)
                        TVPageBackdrop(source: backdrop.pageCover,
                                       neighbours: backdrop.neighbours(in: works.items.map { TVListFilm(film: $0) }))
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.52), location: 0.33),
                            .init(color: .clear, location: 0.67)
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                }.ignoresSafeArea()
            }
            .task {
                guard session.canReadPersonProfile, profile == nil,
                      let result: PersonProfile = try? await session.api.companion("discover/people/\(id)/profile"),
                      !Task.isCancelled, result.id == String(id) else { return }
                profile = result
            }
        } else { TVMessage(text: "当前账号无法查看人物作品") }
    }

    private var heading: some View {
        let initials = credit.name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
        return HStack(spacing: 31) {
            TVArtwork(path: portrait, initials: String(initials).uppercased(), onFailure: { failedPortraits.insert($0) })
                .frame(width: 162, height: 162).clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.13), lineWidth: 2))
            Text(credit.name).font(Cinema.heading(76)).lineLimit(2).minimumScaleFactor(0.72)
                .frame(maxWidth: 1020, alignment: .leading)
                .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(credit.name)).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("person.hero")
        .padding(.top, 14).padding(.bottom, 22)
    }

    private func tabs(personID: Int) -> some View {
        HStack(spacing: 30) {
            ForEach(["MOV", "TV"], id: \.self) { value in
                let results = value == "TV" ? shows : movies
                let selected = value == kind
                let name = value == "TV" ? "剧集" : "电影"
                let count = results.items.count
                Button {
                    visited.insert(value)
                    if value != kind { gridColumn = nil }
                    kind = value
                } label: {
                    HStack(spacing: 15) {
                        Text(name)
                        if count > 0 {
                            Text(String(count) + (results.nextPage == nil ? "" : "+"))
                                .font(.system(size: 25, weight: .semibold, design: .rounded))
                                .monospacedDigit().opacity(0.74)
                        }
                    }
                    .font(.system(size: 32, weight: .semibold)).padding(.horizontal, 22).frame(height: 62)
                }
                .buttonStyle(TVDetailLink())
                .padding(.bottom, 15)
                .overlay(alignment: .bottom) {
                    if selected {
                        Capsule().fill(Cinema.accent).frame(height: 4).padding(.horizontal, 16)
                            .matchedGeometryEffect(id: "kind", in: indicator)
                            .transition(.identity)
                    }
                }
                .focused($focus, equals: value)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityLabel(name)
                .accessibilityValue(count == 0 ? "" : "已加载 \(count) 部")
                .accessibilityIdentifier("person." + value)
                // Keep the first request alive when switching away from this tab and back.
                .task(id: visited.contains(value)) {
                    guard visited.contains(value), results.nextPage == 1, !results.failed else { return }
                    await results.loadNext(session.api, personID: personID, kind: value)
                }
            }
            Spacer()
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Cinema.line).frame(height: 1) }
        .animation(TVMotion.change(reduced), value: kind)
        .focusSection()
    }
}

private struct TVPersonFilms: View {
    static let columns = 6
    let id: Int
    let kind: String
    let works: FilmographyResults
    let focus: FocusState<String?>.Binding
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var requesting = false
    private var moreFocus: String { "more." + kind }

    var body: some View {
        TVGridRows(items: works.items, columns: Self.columns, columnSpacing: 30, rowSpacing: 38) { film in
            TVPoster(item: TVListFilm(film: film), caption: .filmography) { nav.push(.detail($0)) }
                .focused(focus, equals: film.id)
                .accessibilityIdentifier("person.film." + film.id)
        }
        .focusSection()
        if works.nextPage == 1 && !works.failed && !requesting {
            CinemaLoading("正在读取作品").padding(.top, 16)
        } else if works.nextPage != nil {
            VStack(spacing: 18) {
                if works.failed { Text("作品暂时无法读取").foregroundStyle(Cinema.quiet) }
                Button {
                    Task { await fetch() }
                } label: {
                    if requesting { CinemaLoading("正在读取作品") }
                    else { Text(works.failed ? "重试" : "更多作品") }
                }
                .buttonStyle(TVButton())
                .focused(focus, equals: moreFocus)
                .accessibilityIdentifier(works.failed ? "person.retry" : "person.more")
            }
            .padding(.vertical, 24).frame(maxWidth: .infinity).focusSection()
        } else if works.items.isEmpty {
            Text("暂无相关作品").foregroundStyle(Cinema.quiet).padding(.top, 16)
        }
    }

    private func fetch() async {
        guard !requesting else { return }
        let count = works.items.count
        requesting = true
        defer { requesting = false }
        if works.failed { works.retry() }
        await works.loadNext(session.api, personID: id, kind: kind)
        if !Task.isCancelled, focus.wrappedValue == moreFocus, works.items.count > count {
            focus.wrappedValue = works.items[count].id
        }
    }
}
