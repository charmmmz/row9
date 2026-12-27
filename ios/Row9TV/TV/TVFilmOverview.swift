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
        }
        .buttonStyle(TVButton(zoom: false))
        .accessibilityValue(expanded ? "已展开" : "已收起")
    }
}

private struct TVSynopsis: View {
    let text: String
    @Binding var expanded: Bool
    @State private var previewHeight: CGFloat = 0
    @State private var height: CGFloat = 0

    var body: some View {
        let paragraph = Text(text).font(.system(size: 29)).lineSpacing(6).foregroundStyle(Cinema.ink.opacity(0.92))
        let long = previewHeight > 0 && height > previewHeight + 1
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("简介").font(Cinema.heading(35))
                Spacer()
                if long {
                    TVReveal(title: "展开简介", expanded: $expanded)
                        .accessibilityIdentifier("detail.synopsis")
                }
            }.frame(height: 68)
            paragraph.lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    paragraph.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    paragraph.lineLimit(3).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                }
                .frame(height: !expanded && long ? previewHeight : nil, alignment: .top)
                .clipped()
        }
    }
}

struct TVFilmOverview: View {
    let film: CompanionFilm
    let catalog: FilmCatalog?
    let loading: Bool
    @Binding var expandedOverview: Bool
    @Binding var expandedCast: Bool
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @FocusState private var focused: String?
    @State private var returnTo: String?
    @State private var loadedCast = false

    var body: some View {
        let credits = catalog?.tvCredits ?? []
        let facts = filmLine(catalog?.countries?.joined(separator: "、"), catalog?.languages?.joined(separator: "、"),
                             film.isTV ? catalog?.premiere : nil)
        let synopsis = catalog?.overview?.filmText
        let related = session.can("探索") ? (catalog?.related ?? []).filter { $0.id != film.id } : []
        VStack(alignment: .leading, spacing: 24) {
            if let synopsis { TVSynopsis(text: synopsis, expanded: $expandedOverview) }
            if !facts.isEmpty { Text(facts).font(.system(size: 26)).foregroundStyle(Cinema.quiet) }
            if !credits.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("主创与演员").font(Cinema.heading(35))
                        Spacer()
                        if credits.count > 4 {
                            TVReveal(title: "全部 \(credits.count) 人", expanded: $expandedCast)
                                .accessibilityIdentifier("detail.cast")
                        }
                    }.frame(height: 70)
                    grid(credits.prefix(4))
                    if credits.count > 4 {
                        grid(credits.dropFirst(4), loadImages: expandedCast || loadedCast)
                            .disabled(!expandedCast)
                            .cinemaReveal(expandedCast)
                            .onChange(of: expandedCast) { if expandedCast { loadedCast = true } }
                    }
                }
            }
            if !related.isEmpty { TVShelf(title: "相似作品", films: related) }
            if !loading && synopsis == nil && facts.isEmpty && credits.isEmpty && related.isEmpty {
                Text("暂无更多作品资料").foregroundStyle(Cinema.quiet)
            }
        }
        .onAppear {
            if let returnTo { focused = returnTo; self.returnTo = nil }
        }
    }

    private func grid(_ people: ArraySlice<FilmCatalog.Credit>, loadImages: Bool = true) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 17), count: 4), spacing: 17) {
            ForEach(people, id: \.identity) { person in
                let role = person.role == "creator" ? (film.isTV ? "创剧人" : "导演") : person.character?.filmText ?? "演员"
                let card = VStack(spacing: 9) {
                    TVArtwork(path: loadImages ? person.image : nil, size: .thumbnail, initials: String(person.name.prefix(1)))
                        .frame(width: 116, height: 116).clipShape(Circle())
                    Text(person.name).font(.system(size: 28, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    Text(role).font(.system(size: 24)).lineLimit(1).foregroundStyle(Cinema.quiet)
                }
                .padding(.vertical, 21).padding(.horizontal, 10).frame(maxWidth: .infinity)
                if session.canBrowsePeople, film.mediaID != nil, let id = person.personID {
                    Button {
                        returnTo = person.identity
                        nav.push(.person(person, isTV: film.isTV))
                    } label: { card }
                    .buttonStyle(TVButton(tile: true))
                    .focused($focused, equals: person.identity)
                    .accessibilityLabel(filmLine(person.name, role))
                    .accessibilityIdentifier("credit.\(id)")
                } else {
                    card.background(Cinema.surface, in: .rect(cornerRadius: 24))
                        .accessibilityElement(children: .combine)
                        .focusable()
                        .focused($focused, equals: person.identity)
                        .overlay {
                            RoundedRectangle(cornerRadius: 24)
                                .strokeBorder(focused == person.identity ? Cinema.ink : .clear, lineWidth: 5)
                        }
                }
            }
        }.padding(.top, 17).focusSection()
    }
}

struct TVFilmography: View {
    let credit: FilmCatalog.Credit
    @Environment(CompanionSession.self) private var session
    @State private var profile: PersonProfile?
    @State private var expanded = false
    @State private var kind: String
    @FocusState private var tab: String?

    init(credit: FilmCatalog.Credit, isTV: Bool) {
        self.credit = credit
        _kind = State(initialValue: isTV ? "TV" : "MOV")
    }

    var body: some View {
        if session.canBrowsePeople, let id = credit.personID {
            ScrollView {
                VStack(spacing: 25) {
                    TVArtwork(path: profile?.image?.filmText ?? credit.image, initials: String(credit.name.prefix(1)))
                        .frame(width: 200, height: 200).clipShape(Circle())
                    Text(credit.name).font(Cinema.heading(58))
                    if let biography = profile?.biography?.filmText {
                        TVSynopsis(text: biography, expanded: $expanded).frame(maxWidth: 1190)
                    }
                    HStack(spacing: 18) {
                        ForEach(["MOV", "TV"], id: \.self) { value in
                            Button(value == "TV" ? "剧集" : "电影") { kind = value }
                                .buttonStyle(TVButton(selected: kind == value))
                                .focused($tab, equals: value)
                                .accessibilityIdentifier("person." + value)
                        }
                    }.focusSection()
                    TVPersonFilms(id: id, kind: kind).id(kind)
                }.padding(30).frame(maxWidth: .infinity)
            }
            .defaultFocus($tab, kind)
            .task {
                guard session.canReadPersonProfile, profile == nil,
                      let result: PersonProfile = try? await session.api.companion("discover/people/\(id)/profile"),
                      !Task.isCancelled, result.id == String(id) else { return }
                profile = result
            }
        } else { TVMessage(text: "当前账号无法查看人物作品") }
    }
}

private struct TVPersonFilms: View {
    let id: Int
    let kind: String
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var works = FilmographyResults()
    @State private var requesting = false

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 33, alignment: .top), count: 6), spacing: 32) {
            ForEach(works.items) { film in
                TVPoster(item: TVListFilm(film: film)) { nav.push(.detail($0)) }
                    .accessibilityIdentifier("person.film." + film.id)
            }
        }.focusSection()
        .task { if works.nextPage == 1 { await fetch() } }
        if works.failed {
            TVMessage(text: "作品暂时无法读取") { works.retry(); Task { await fetch() } }
        } else if requesting || works.nextPage == 1 {
            CinemaLoading("正在读取作品")
        } else if works.nextPage != nil {
            Button("更多作品") { Task { await fetch() } }.buttonStyle(TVButton())
                .accessibilityIdentifier("person.more")
        } else if works.items.isEmpty {
            Text("暂无相关作品").foregroundStyle(Cinema.quiet)
        }
    }

    private func fetch() async {
        guard !requesting else { return }
        requesting = true
        defer { requesting = false }
        await works.loadNext(session.api, personID: id, kind: kind)
    }
}
