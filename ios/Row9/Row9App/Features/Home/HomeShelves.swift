import SwiftUI

/// A single home preference drives every shelf. Full pages retain their own controls.
struct HomeFilmStrip<Item: Identifiable, Card: View>: View {
    let items: [Item]
    let density: HomeDensity?
    @ViewBuilder let card: (Item) -> Card
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1

    var body: some View {
        if let density {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        card(item).frame(width: min(220, density.width * scale))
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 18, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(items) { item in
                    card(item)
                    if item.id != items.last?.id { Divider() }
                }
            }.padding(.horizontal, 18)
        }
    }
}

struct HomeRecommendationShelf: View {
    let shelf: HomeShelf
    let store: ForYouStore
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let density: HomeDensity?
    let show: (MediaDetailItem) -> Void

    var body: some View {
        let items = store.homeItems(shelf)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(shelf.title).font(Cinema.heading(23)).accessibilityAddTraits(.isHeader)
                    if let note = store.sections.first(where: { $0.id == shelf.rawValue })?.subtitle?.filmText {
                        Text(note).font(.caption).foregroundStyle(Cinema.quiet).lineLimit(2)
                    }
                }.padding(.horizontal, 18).frame(minHeight: 44)
                HomeFilmStrip(items: items, density: density) { item in
                    FilmPosterButton(title: item.headline, year: filmLine(item.year, item.local ? "已入库" : nil),
                                     image: item.imagePath, api: api, baseURL: baseURL, list: density == nil) {
                        show(item.resumeDetailItem)
                    }
                }
            }
        }
    }
}

struct HomeFavoritesShelf: View {
    let session: CompanionSession
    let density: HomeDensity?
    let openAll: () -> Void
    @State private var selected: CompanionFilm?

    var body: some View {
        let favorites = session.favorites
        if !favorites.items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HomeSectionButton(title: HomeShelf.saved.title, action: openAll)
                    .padding(.horizontal, 18)
                HomeFilmStrip(items: Array(favorites.items.prefix(10)), density: density) { film in
                    FilmPosterButton(title: film.title, year: filmLine(film.released, film.kind), image: film.image,
                                     api: session.api, baseURL: session.api.baseURL, list: density == nil) {
                        selected = film
                    }
                }
            }
            .sheet(item: $selected) { MovieSheet(session: session, film: $0) }
        }
    }
}
