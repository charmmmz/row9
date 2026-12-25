import SwiftUI

struct FilmOverview: View {
    let session: CompanionSession
    let film: CompanionFilm
    let catalog: FilmCatalog?
    let home: MediaDetailItem?
    let detail: HomeMediaDetail?
    let additionalScores: [HomeDetailRatingBadge]
    var releaseHistory: MovieReleaseInfo?
    let onMovie: (CompanionFilm) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showFacts = false
    @State private var showCast = false
    @State private var hasExpandedCast = false
    @State private var selectedPerson: FilmographySheet.Person?

    private var people: [FilmCatalog.Credit] {
        let entries = catalog?.people ?? []
        let actors = detail?.actors ?? []
        let directors = HomeDetailCredit.credits(for: detail?.crews ?? [])
            .filter { $0.jobs.contains("导演") || $0.jobs.contains("创剧人") }.map(\.person)
        func credits(_ role: String, names: [String]) -> [FilmCatalog.Credit] {
            let matches = entries.filter { $0.role == role }
            var seen = Set<String>()
            return (names + matches.map(\.name)).compactMap { name in
                guard !name.isEmpty, seen.insert(name).inserted else { return nil }
                let credit = matches.first { $0.name == name }
                let actor = role == "actor" ? actors.first { $0.name == name } : nil
                return FilmCatalog.Credit(id: credit?.id ?? actor?.id ?? "name:" + name, name: name, role: role,
                                          image: credit?.image?.filmText ?? actor?.imagePath,
                                          character: credit?.character?.filmText ?? actor?.role)
            }
        }
        let people = credits("creator", names: (catalog?.directors ?? []) + directors)
            + credits("actor", names: (catalog?.cast ?? []) + actors.map(\.name))
        var identities = Set<String>()
        return people.filter { identities.insert($0.identity).inserted }
    }

    private var facts: [HomeMediaFact] {
        var rows = detail?.facts ?? []
        func add(_ title: String, _ value: String?) {
            guard let value = value?.filmText, !rows.contains(where: { $0.title == title || $0.value == value }) else { return }
            rows.append(HomeMediaFact(title: title, value: value))
        }
        if let original = catalog?.original_title ?? film.original_title, original != (catalog?.title ?? film.title) { add("原名", original) }
        add("首映", catalog?.premiere)
        add("地区", catalog?.countries?.joined(separator: "、"))
        add("语言", catalog?.languages?.joined(separator: "、"))
        for credit in HomeDetailCredit.credits(for: detail?.crews ?? []) {
            rows.append(HomeMediaFact(title: credit.jobs.joined(separator: " / "), value: credit.person))
        }
        return rows
    }

    var body: some View {
        let summary = catalog?.overview?.filmText ?? home?.overview?.filmText
        let rows = facts
        let hasFacts = !rows.isEmpty || !additionalScores.isEmpty || detail?.link != nil || detail?.doubanLink != nil
            || releaseHistory != nil
        let collapsible = hasFacts && (summary != nil || releaseHistory != nil)
        let cast = people
        VStack(alignment: .leading, spacing: 18) {
            if summary != nil || hasFacts {
                VStack(alignment: .leading, spacing: 0) {
                    heading(summary == nil ? "影片资料" : "简介", toggle: collapsible ? $showFacts : nil,
                            label: showFacts ? "收起资料" : "完整资料")
                    if let summary {
                        Text(summary).font(.callout).lineSpacing(5).foregroundStyle(Cinema.ink.opacity(0.86))
                    }
                    if hasFacts {
                        VStack(alignment: .leading, spacing: 9) {
                            FilmScoreFacts(badges: additionalScores)
                            ForEach(rows, id: \.self) { row in
                                HStack(alignment: .firstTextBaseline, spacing: 14) {
                                    Text(row.title).foregroundStyle(Cinema.quiet)
                                    Text(row.value)
                                }
                            }
                            HStack(spacing: 20) {
                                if let url = detail?.link { Link("TMDB ↗", destination: url) }
                                if let url = detail?.doubanLink { Link("豆瓣 ↗", destination: url) }
                            }.tint(Cinema.accent)
                            releaseHistory
                        }
                        .padding(.top, 12).font(.subheadline)
                        .cinemaReveal(showFacts || !collapsible)
                    }
                }
            }
            if !cast.isEmpty {
                VStack(spacing: 0) {
                    heading("主创与演员", toggle: cast.count > 4 ? $showCast : nil,
                            label: showCast ? "收起" : "全部 \(cast.count) 人")
                    portraits(cast.prefix(4))
                    if cast.count > 4 {
                        // The disclosure keeps its content mounted for measurement, even when closed.
                        portraits(cast.dropFirst(4), loadImages: showCast || hasExpandedCast)
                            .padding(.top, 15).cinemaReveal(showCast)
                            .onChange(of: showCast) { if showCast { hasExpandedCast = true } }
                    }
                }
            }
            if let movies = catalog?.related, !movies.isEmpty {
                SimilarFilms(movies: movies, api: session.api, baseURL: session.api.baseURL, onMovie: onMovie)
            }
        }
        .padding(.top, 12)
        .sheet(item: $selectedPerson) { person in
            FilmographySheet(session: session, person: person, isTV: film.isTV)
        }
    }

    private func heading(_ title: String, toggle: Binding<Bool>?, label: String) -> some View {
        HStack(spacing: 12) {
            Text(title).font(Cinema.heading(22)).accessibilityAddTraits(.isHeader)
            Color.clear.frame(height: 1).overlay {
                Rectangle().stroke(Cinema.quiet.opacity(0.3), style: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
            }
            if let toggle {
                CinemaDisclosureButton(expanded: toggle, title: label)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }.frame(minHeight: 44).padding(.bottom, 4)
    }

    private func portraits(_ items: ArraySlice<FilmCatalog.Credit>, loadImages: Bool = true) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
                                 count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 14) {
            ForEach(items, id: \.identity) { person in
                if session.canBrowsePeople, film.mediaID != nil, let entry = FilmographySheet.Person(person) {
                    Button {
                        selectedPerson = entry
                    } label: {
                        portrait(person, loadImages: loadImages).frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("查看电影和剧集作品")
                    .accessibilityIdentifier("credit." + person.identity)
                } else {
                    portrait(person, loadImages: loadImages)
                }
            }
        }
    }

    private func portrait(_ person: FilmCatalog.Credit, loadImages: Bool) -> some View {
        VStack(spacing: 5) {
            CreditPortrait(api: session.api, name: person.name, image: loadImages ? person.image : nil, size: 58)
            Text(person.name).font(.caption.weight(.medium)).lineLimit(2)
            Text(person.role == "creator" ? (film.isTV ? "主创" : "导演") : person.character ?? "主演")
                .font(.caption2).foregroundStyle(Cinema.quiet).lineLimit(2)
        }.multilineTextAlignment(.center).accessibilityElement(children: .combine)
    }
}

struct SimilarFilms: View {
    let movies: [CompanionFilm]
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let onMovie: (CompanionFilm) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("row9.related.list") private var list = false

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Text("相似作品").font(Cinema.heading(22)).layoutPriority(1).accessibilityAddTraits(.isHeader)
                Rectangle()
                    .stroke(Cinema.quiet.opacity(0.3), style: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                    .frame(height: 1)
                    .accessibilityHidden(true)
                HStack(spacing: 2) {
                    layoutButton(false, title: "海报墙", icon: "square.grid.2x2")
                    layoutButton(true, title: "列表", icon: "list.bullet")
                }
                .padding(3).background(Cinema.wash, in: Capsule())
            }
            let columns = list ? 1 : typeSize.isAccessibilitySize ? 2 : 3
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: columns),
                      spacing: 14) {
                ForEach(movies) { film in
                    FilmPosterButton(title: film.title, year: film.released, image: film.image,
                                     api: api, baseURL: baseURL, layout: list ? .list : .grid) { onMovie(film) }
                }
            }
        }
    }

    private func layoutButton(_ rows: Bool, title: String, icon: String) -> some View {
        Button { list = rows } label: {
            Image(systemName: icon)
                .font(.body).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(width: 44, height: 44)
                .foregroundStyle(list == rows ? Cinema.paper : Cinema.quiet)
                .background(list == rows ? Cinema.ink : .clear, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(list == rows ? .isSelected : [])
    }
}

struct FilmPosterButton: View {
    enum Layout { case grid, strip, list }

    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let year: String?
    let image: String?
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    var layout = Layout.grid
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if layout == .list {
                HStack(spacing: 14) {
                    poster.frame(width: 50)
                    caption
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet)
                }
                .contentShape(Rectangle())
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    poster
                    caption
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filmLine(title, year))
        .accessibilityHint("查看详情")
    }

    private var poster: some View {
        Color.clear.aspectRatio(2 / 3, contentMode: .fit)
            .overlay { HomeAuthenticatedRemoteImage(path: image, baseURL: baseURL, api: api) }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            let heading = Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Cinema.ink)
            if typeSize.isAccessibilitySize {
                heading
            } else {
                heading.lineLimit(2, reservesSpace: layout == .strip)
            }
            let reserveFacts = layout == .strip && !typeSize.isAccessibilitySize
            if reserveFacts || year?.filmText != nil {
                // A space keeps the same font metrics as a populated caption.
                Text(year?.filmText ?? " ").font(.caption).monospacedDigit().foregroundStyle(Cinema.quiet)
                    .lineLimit(reserveFacts ? 1 : nil)
            }
        }.multilineTextAlignment(.leading)
    }
}
