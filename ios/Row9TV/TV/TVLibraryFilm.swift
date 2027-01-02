import SwiftUI

struct TVLibraryPreview: View {
    let item: TVListFilm
    let list: Bool

    var body: some View {
        let formats = item.film.listFormats
        VStack(alignment: .leading, spacing: list ? 22 : 14) {
            Text(item.displayTitle)
                .font(Cinema.heading(list ? 69 : 74))
                .lineLimit(list ? 3 : 2).minimumScaleFactor(0.52)
                .truncationMode(.middle)
                .shadow(color: .black.opacity(0.75), radius: 6, y: 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("library.preview.title")
            if list, let name = item.original {
                Text(name).font(.system(size: 32, weight: .medium))
                    .foregroundStyle(Cinema.ink.opacity(0.8))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityIdentifier("library.preview.original")
            }
            HStack(spacing: 23) {
                Text(item.facts)
                if let editions = item.editions {
                    Label(editions, systemImage: "square.stack")
                }
                if !list, let formats {
                    FilmListFormats(formats: formats, detail: true, singleLine: true)
                }
            }
            .font(.system(size: 29, weight: .medium)).lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
            if list, let formats {
                FilmListFormats(formats: formats, detail: true, singleLine: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Cinema.ink)
        .shadow(color: .black, radius: 5)
    }
}

struct TVLibraryFilm: View {
    let item: TVListFilm
    let list: Bool
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if list { row } else { poster }
    }

    private var artwork: some View {
        TVArtwork(path: item.poster ?? item.backdrop, size: list ? .thumbnail : .card, posterFallback: item)
    }

    private var row: some View {
        HStack(spacing: 24) {
            artwork.frame(width: 77, height: 116).clipShape(.rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 9) {
                Text(item.displayTitle).font(.system(size: 34, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.82).truncationMode(.middle)
                HStack(spacing: 14) {
                    Text(item.facts).opacity(0.83).monospacedDigit()
                    if let editions = item.editions {
                        Text(editions)
                    }
                    if let formats = item.film.listFormats {
                        Spacer(minLength: 0)
                        FilmListFormats(formats: formats, singleLine: true, constrained: true)
                            .environment(\.colorScheme, focused ? .light : .dark)
                    }
                }
                .font(.system(size: 27, weight: .medium)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11).padding(.horizontal, 21)
        .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
        .background(focused ? Cinema.ink : .black.opacity(0.59), in: .rect(cornerRadius: 20))
    }

    private var poster: some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        let year = item.film.released
        let caption = filmLine(item.editions == nil ? year : item.season ?? year, item.editions ?? item.film.kind)
        return VStack(alignment: .leading, spacing: 0) {
            artwork.aspectRatio(2 / 3, contentMode: .fit).clipShape(shape)
                .overlay(shape.strokeBorder(focused ? Color.white : Cinema.line, lineWidth: focused ? 6 : 1))
                .tvCardTilt(focused: focused, radius: 17)
                .scaleEffect(focused && !reduced ? 1.034 : 1)
                .animation(TVMotion.focus(reduced), value: focused)
            TVResultCaption(title: item.displayTitle, focused: focused) {
                if let season = item.season, let editions = item.editions, let count = item.film.version_count {
                    HStack(spacing: 9) {
                        Text(season)
                        Label(String(count), systemImage: "square.stack")
                            .accessibilityLabel(editions).fixedSize()
                    }
                } else {
                    Text(caption)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
