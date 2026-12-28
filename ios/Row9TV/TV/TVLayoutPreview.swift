import SwiftUI

// Only this signed-in workspace owns these small samples. No extra searches or library loads.
struct TVLayoutSamples {
    var home: [TVLayoutChoice: [TVListFilm]] = [:]
    var library: [TVListFilm] = []
    var search: [TVListFilm] = []
    var searchSource: SearchSource = .library
}

struct TVLayoutPreview: View {
    let choice: TVLayoutChoice
    let options: TVLayoutOptions
    let mode: TVLayoutMode
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var tab: TVTab {
        switch choice {
        case .library: .library
        case .search: .search
        default: .home
        }
    }

    private var name: String { choice == .all || choice == .custom ? TVTab.home.rawValue : choice.name }

    private func items(for shelf: TVLayoutChoice) -> [TVListFilm] {
        if shelf == .shelf(.saved) {
            return session.favorites.items.prefix(6).map { TVListFilm(film: $0) }
        }
        return nav.layoutSamples.home[shelf] ?? []
    }

    private var sample: (shelf: TVLayoutChoice, films: [TVListFilm], source: SearchSource) {
        let examples = nav.layoutSamples
        if choice == .search, !examples.search.isEmpty {
            return (choice, examples.search, examples.searchSource)
        }
        if tab != .home {
            if !examples.library.isEmpty { return (choice, examples.library, .library) }
            // Before the first visit to Library, use local titles from visible discovery shelves.
            var seen = Set<String>()
            let films = options.home.flatMap(items).filter {
                ($0.program?.local ?? $0.film.local) == true && seen.insert($0.id).inserted
            }
            return (choice, Array(films.prefix(14)), .library)
        }
        let shelf = choice == .all || choice == .custom
            ? options.home.first { !items(for: $0).isEmpty } ?? .picks : choice
        return (shelf, items(for: shelf), .library)
    }

    var body: some View {
        let (shelf, films, source) = sample
        let list = mode == .mixed ? options.mode(for: shelf, views: session.homeLayout.posters) == .list : mode == .list
        let featured = tab == .home && !list && films.count > 1 && shelf != .shelf(.resume)
            && shelf == options.home.first(where: { !items(for: $0).isEmpty })
        let shape = RoundedRectangle(cornerRadius: 25)
        VStack(spacing: 22) {
            // Render the TV composition at the same logical dimensions as a full screen.
            // All cards here are passive, so the remote stays with the settings controls.
            VStack(alignment: .leading, spacing: 45) {
                masthead
                if let lead = films.first {
                    if tab == .home {
                        discovery(shelf, films: films, lead: lead, list: list, featured: featured)
                    } else {
                        results(films, lead: lead, list: list, source: source)
                    }
                } else {
                    emptyLayout(list: list)
                }
            }
            .frame(width: 1712, height: 930, alignment: .topLeading)
            .frame(width: 1920, height: 1080)
            .background {
                Color(red: 0.04, green: 0.043, blue: 0.05)
                if featured || tab != .home, let lead = films.first, let path = lead.backdrop ?? lead.poster {
                    TVSpotlightBackdrop(path: path)
                }
            }
            .clipped()
            .scaleEffect(1010.0 / 1920.0)
            .frame(width: 1010, height: 1010 * 9 / 16)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.21), lineWidth: 2))
            .shadow(color: .black.opacity(0.6), radius: 34, y: 16)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            Text(filmLine(name, mode.rawValue))
                .font(.system(size: 27, weight: .medium)).foregroundStyle(Cinema.quiet)
                .accessibilityIdentifier("layout.preview")
        }
        .frame(width: 1010)
        .animation(TVMotion.change(reduced), value: mode)
    }

    private var masthead: some View {
        HStack {
            CinemaLettering(height: 68).frame(width: 204, alignment: .leading)
            Spacer()
            HStack(spacing: 10) {
                ForEach(TVTab.available(in: session)) { link in
                    Label(link.rawValue, systemImage: link.icon)
                        .font(.system(size: 29, weight: .medium)).frame(width: 168, height: 70)
                        .foregroundStyle(tab == link ? Cinema.paper : Cinema.ink)
                        .background(tab == link ? Cinema.ink : .clear, in: .capsule)
                }
            }.padding(9).background(.black.opacity(0.48), in: .capsule)
            Spacer()
            TVAccountAvatar(size: 76).frame(width: 204, alignment: .trailing)
        }
    }

    private func logo(_ item: TVListFilm) -> UIImage? {
        session.filmLogos.cached(item.film.logoKey(library: session.can("我的媒体库"), legacy: session.legacy))
    }

    @ViewBuilder private func discovery(_ shelf: TVLayoutChoice, films: [TVListFilm], lead: TVListFilm,
                                        list: Bool, featured: Bool) -> some View {
        if list {
            VStack(alignment: .leading, spacing: 15) {
                Text(shelf.name).font(Cinema.heading(38))
                ForEach(Array(films.prefix(5).enumerated()), id: \.element.id) { i, film in
                    TVFilmBand(item: film, index: i + 1, expanded: i == 0)
                        .clipShape(.rect(cornerRadius: 24))
                        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(i == 0 ? Cinema.ink : .clear, lineWidth: 5))
                }
            }
        } else if !featured {
            let resume = shelf == .shelf(.resume)
            VStack(alignment: .leading, spacing: 23) {
                if resume && films.count == 1 {
                    TVResumeCard(title: shelf.name, item: lead, focused: false)
                        .clipShape(.rect(cornerRadius: 24))
                } else {
                    Text(shelf.name).font(Cinema.heading(38))
                    TVFilmStrip(items: films, resume: resume).disabled(true).scrollDisabled(true)
                        .frame(height: resume ? 350 : 545)
                }
            }.frame(height: 740)
        } else {
            VStack(alignment: .leading, spacing: 23) {
                VStack(alignment: .leading, spacing: 41) {
                    TVSpotlightTitle(item: lead, logo: logo(lead))
                    Label("查看详情", systemImage: "info.circle")
                        .font(.system(size: 29, weight: .semibold))
                        .padding(.horizontal, 33).frame(height: 74)
                        .foregroundStyle(Cinema.paper).background(Cinema.ink, in: .capsule)
                }.frame(height: 480)
                Text(shelf.name).font(Cinema.heading(38))
                HStack(spacing: 30) {
                    ForEach(films.dropFirst().prefix(5)) { item in
                        TVSpotlightTile(item: item, logo: logo(item))
                            .frame(width: 318).clipShape(.rect(cornerRadius: 20))
                    }
                }
            }
        }
    }

    @ViewBuilder private func results(_ films: [TVListFilm], lead: TVListFilm, list: Bool, source: SearchSource) -> some View {
        let search = tab == .search
        HStack(spacing: 23) {
            Image(systemName: "magnifyingglass")
            Text(search ? "搜索" : "搜索片库").frame(width: 230, alignment: .leading)
        }
        .font(.system(size: 28)).foregroundStyle(Cinema.quiet)
        .padding(.horizontal, 30).frame(height: 71).background(.black.opacity(0.55), in: .capsule)
        if list {
            HStack(alignment: .bottom, spacing: 68) {
                VStack(spacing: 11) {
                    ForEach(films.prefix(5)) { item in
                        if search {
                            TVSearchFilm(item: item, source: source, list: true, focused: lead.id == item.id)
                        } else {
                            TVLibraryFilm(item: item, list: true, focused: lead.id == item.id)
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(width: 777, height: 725)
                if search {
                    TVSearchPreview(item: lead, source: source, list: true, overview: lead.film.overview)
                } else {
                    TVLibraryPreview(item: lead, list: true)
                }
            }
        } else if search {
            TVSearchPreview(item: lead, source: source, list: false, overview: nil).frame(width: 980)
            HStack(spacing: 40) {
                ForEach(films.prefix(6)) { item in
                    TVSearchFilm(item: item, source: source, list: false, focused: lead.id == item.id)
                }
            }.fixedSize(horizontal: true, vertical: false)
        } else {
            TVLibraryPreview(item: lead, list: false).frame(width: 1040)
            LazyVGrid(columns: TVLibrary.columns, spacing: 30) {
                ForEach(films) { item in
                    TVLibraryFilm(item: item, list: false, focused: lead.id == item.id)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    // With no titles available illustrate the shape of the layout without inventing content.
    private func emptyLayout(list: Bool) -> some View {
        let grid = mode == .grid
        let count = list ? 1 : grid ? 7 : 5
        return VStack(alignment: .leading, spacing: 38) {
            Text(name).font(Cinema.heading(64))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 30), count: count), spacing: 25) {
                ForEach(0..<(list ? 4 : grid ? 14 : 5), id: \.self) { index in
                    RoundedRectangle(cornerRadius: 20)
                        .fill(Cinema.ink.opacity(index == 0 ? 0.24 : 0.09))
                        .frame(height: list ? 133 : grid ? 322 : tab == .search ? 460 : 185)
                        .overlay { Image(systemName: "film").font(.system(size: 49)).foregroundStyle(Cinema.quiet) }
                }
            }
        }.frame(width: list && tab != .home ? 777 : 1712, alignment: .leading)
    }
}
