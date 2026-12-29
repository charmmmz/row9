import SwiftUI

private extension TVListFilm {
    var libraryTitle: String {
        film.title.trimmingCharacters(in: .whitespacesAndNewlines).filmText
            ?? original?.trimmingCharacters(in: .whitespacesAndNewlines).filmText
            ?? "未命名作品"
    }
}

struct TVLibraryPreview: View {
    let item: TVListFilm
    let list: Bool

    var body: some View {
        let title = item.libraryTitle
        let formats = item.film.listFormats
        VStack(alignment: .leading, spacing: list ? 22 : 14) {
            Text(title)
                .font(Cinema.heading(list ? 69 : 74))
                .lineLimit(list ? 3 : 1).minimumScaleFactor(0.55)
                .shadow(color: .black.opacity(0.75), radius: 6, y: 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("library.preview.title")
            if list, let name = item.original?.trimmingCharacters(in: .whitespacesAndNewlines).filmText,
               name != title {
                Text(name).font(.system(size: 32, weight: .medium))
                    .foregroundStyle(Cinema.ink.opacity(0.8))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityIdentifier("library.preview.original")
            }
            HStack(spacing: 23) {
                Text(item.facts)
                if let editions = item.editions {
                    Label(editions, systemImage: "square.stack").foregroundStyle(Cinema.accent)
                }
                if !list, let formats {
                    FilmListFormats(formats: formats, detail: true, singleLine: true)
                }
            }
            .font(.system(size: 29, weight: .medium)).lineLimit(1)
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
            VStack(alignment: .leading, spacing: 12) {
                Text(item.libraryTitle).font(.system(size: 32, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.82)
                HStack(spacing: 14) {
                    Text(item.facts).opacity(0.76)
                    if let editions = item.editions {
                        Text(editions).foregroundStyle(focused ? Cinema.paper : Cinema.accent)
                    }
                    if let formats = item.film.listFormats {
                        Spacer(minLength: 0)
                        FilmListFormats(formats: formats, singleLine: true, constrained: true)
                            .environment(\.colorScheme, focused ? .light : .dark)
                    }
                }
                .font(.system(size: 25, weight: .medium)).lineLimit(1)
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
            Text(item.libraryTitle).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                .foregroundStyle(focused ? Cinema.accent : Cinema.ink).padding(.top, 17)
            Text(caption).font(.system(size: 24)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(Cinema.quiet).padding(.top, 7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
