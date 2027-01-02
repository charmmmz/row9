import SwiftUI

private extension TVListFilm {
    var searchFacts: String { filmLine(film.released, film.kind, season) }
}

private struct TVOnlineMark: View {
    var body: some View {
        Image(systemName: "globe").accessibilityLabel("在线")
    }
}

struct TVSearchFilm: View {
    let item: TVListFilm
    let source: SearchSource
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
        let dark = Color(white: 0.05)
        return HStack(spacing: 24) {
            artwork.frame(width: 72, height: 108).clipShape(.rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 9) {
                Text(item.displayTitle).font(.system(size: 34, weight: .semibold)).truncationMode(.middle)
                Text(item.searchFacts).font(.system(size: 27, weight: .medium)).monospacedDigit().opacity(0.83)
            }
            .lineLimit(1).minimumScaleFactor(0.82)
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if source == .library { Label("片库", systemImage: "books.vertical") }
                else if source == .online { TVOnlineMark() }
            }
            .font(.system(size: 25, weight: .medium)).opacity(0.8)
            .fixedSize().frame(width: 108, alignment: .leading)
        }
        .padding(.horizontal, 22).padding(.vertical, 11)
        .foregroundStyle(focused ? dark : Cinema.ink)
        .background(focused ? Cinema.ink : dark.opacity(0.82), in: .rect(cornerRadius: 20))
    }

    private var poster: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            artwork.frame(width: 274, height: 411).clipShape(shape)
                .overlay(shape.strokeBorder(focused ? Color.white : Cinema.line, lineWidth: focused ? 6 : 1))
                .tvCardTilt(focused: focused)
                .scaleEffect(focused && !reduced ? 1.028 : 1)
                .animation(TVMotion.focus(reduced), value: focused)
            TVResultCaption(title: item.displayTitle, focused: focused) {
                HStack(spacing: 12) {
                    if source == .online { TVOnlineMark() }
                    Text(filmLine(item.film.released, item.film.kind))
                }
            }
        }
        .frame(width: 274, alignment: .leading).lineLimit(1)
    }
}

struct TVSearchPreview: View {
    let item: TVListFilm
    let source: SearchSource
    let list: Bool
    let overview: String?

    var body: some View {
        VStack(alignment: .leading, spacing: list ? 23 : 22) {
            Text(item.displayTitle).font(Cinema.heading(list ? 68 : 83))
                .lineLimit(list ? 2 : 1).minimumScaleFactor(0.63).truncationMode(.middle)
                .foregroundStyle(.white).shadow(color: .black.opacity(0.52), radius: 6, y: 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("search.preview.title")
            ViewThatFits(in: .horizontal) {
                facts(compact: false).fixedSize()
                facts(compact: true)
            }
            .shadow(color: .black, radius: 6)
            if list {
                // A summary may arrive after the selection. Reserve its lines so the
                // bottom-aligned title and metadata never move when it fills in.
                let text = overview?.trimmingCharacters(in: .whitespacesAndNewlines).filmText
                Text(text ?? " ").font(.system(size: 30)).lineSpacing(7).lineLimit(4, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Cinema.ink.opacity(0.86))
                    .accessibilityIdentifier("search.preview.overview")
                    .accessibilityHidden(text == nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func facts(compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : list ? 14 : 21) {
            Text(item.searchFacts).minimumScaleFactor(0.8).layoutPriority(1)
            if let formats = item.film.listFormats {
                FilmListFormats(formats: formats, detail: !list && !compact, singleLine: true, constrained: compact)
            }
            TVDiscoveryScore(item: item, size: compact ? 24 : 28)
            // The card marks the search source. An online result can already be in the library.
            if source == .library || item.film.local == true {
                Label("已入库", systemImage: "checkmark.circle.fill").fixedSize()
            } else if source == .online {
                TVOnlineMark().foregroundStyle(Cinema.accent)
                    .accessibilityIdentifier("search.preview.online")
            }
        }
        .font(.system(size: compact ? 24 : list ? 26 : 28, weight: .medium))
        .foregroundStyle(Cinema.ink).lineLimit(1)
    }
}
