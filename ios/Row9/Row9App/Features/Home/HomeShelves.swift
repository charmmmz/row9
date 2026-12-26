import SwiftUI

/// A single home preference drives every shelf. Full pages retain their own controls.
struct HomeFilmStrip<Item: Identifiable, Card: View>: View {
    let items: [Item]
    let density: HomeDensity
    @ViewBuilder let card: (Item) -> Card
    @Environment(\.dynamicTypeSize) private var typeSize
    private var metrics = HomePosterMetrics()

    var body: some View {
        let width = min(220, metrics.width(density.width))
        ScrollView(.horizontal) {
            let cards = ForEach(items) { item in card(item).frame(width: width) }
            // LazyHStack takes its height from the first card. Unrestricted titles
            // at accessibility sizes need the height of the tallest card instead.
            if typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 12) { cards }.scrollTargetLayout()
            } else {
                LazyHStack(alignment: .top, spacing: 12) { cards }.scrollTargetLayout()
            }
        }
        .contentMargins(.horizontal, 18, for: .scrollContent)
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }
}

struct HomeRecommendationShelf: View {
    let shelf: HomeShelf
    let store: ForYouStore
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let density: HomeDensity?
    let artwork: LineupArtwork
    @State private var selection: String?
    let show: (MediaDetailItem) -> Void

    var body: some View {
        let items = store.homeItems(shelf)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    HomeSectionTitle(title: shelf.title).accessibilityAddTraits(.isHeader)
                    if let note = store.sections.first(where: { $0.id == shelf.rawValue })?.subtitle?.filmText {
                        Text(note).font(.caption).foregroundStyle(Cinema.quiet).lineLimit(2)
                    }
                }.padding(.horizontal, 18).frame(minHeight: 44)
                if let density {
                    HomeFilmStrip(items: items, density: density) { item in
                        FilmPosterButton(title: item.headline, year: filmLine(item.year, item.local ? "已入库" : nil),
                                         image: item.imagePath, api: api, baseURL: baseURL, layout: .strip) {
                            show(item.resumeDetailItem)
                        }
                    }
                } else {
                    LineupRows(lineup: LineupSelection(items: items, selection: selection, full: true),
                               selection: $selection, api: api, baseURL: baseURL, artwork: artwork,
                               identifier: shelf.rawValue, show: { show($0.resumeDetailItem) })
                }
            }
        }
    }
}

struct HomeFavoritesShelf: View {
    let session: CompanionSession
    let density: HomeDensity?
    let artwork: LineupArtwork
    let openAll: () -> Void
    @State private var selected: CompanionFilm?

    var body: some View {
        let favorites = session.favorites
        if !favorites.items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HomeSectionButton(title: HomeShelf.saved.title, action: openAll)
                    .padding(.horizontal, 18)
                let items = Array(favorites.items.prefix(10))
                if let density {
                    HomeFilmStrip(items: items, density: density) { film in
                        FilmPosterButton(title: film.title, year: filmLine(film.released, film.kind), image: film.image,
                                         api: session.api, baseURL: session.api.baseURL, layout: .strip) {
                            selected = film
                        }
                    }
                } else {
                    HomeFilmList(items: items.map(\.chartPoster), ratingSource: "tmdb", isRefreshing: false,
                                 imageBaseURL: session.api.baseURL, api: session.api, artwork: artwork,
                                 onSelect: { item in selected = items.first { $0.key == item.id } },
                                 onLastItemAppear: {}, homePreview: true)
                }
            }
            .sheet(item: $selected) { MovieSheet(session: session, film: $0) }
        }
    }
}
