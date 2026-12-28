import SwiftUI

struct TVDiscoveryBackdrop: View {
    let item: TVListFilm?
    let chart: Bool

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.043, blue: 0.05)
            if let path = item?.backdrop ?? item?.poster {
                TVSpotlightBackdrop(path: path)
                LinearGradient(stops: [
                    .init(color: .black.opacity(chart ? 0.55 : 0.61), location: chart ? 0.28 : 0.47),
                    .init(color: .clear, location: 0.68)
                ], startPoint: .leading, endPoint: .trailing)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct TVDiscoveryScore: View {
    let item: TVListFilm
    let size: CGFloat

    var body: some View {
        if let score = TVDetailScore.scores(film: item.film, catalog: nil).first {
            HStack(spacing: 8) {
                if let asset = score.mark(server: item.program?.mediaServer ?? item.film.media_server) {
                    HomeRatingMark(asset: asset, size: size)
                } else {
                    Image(systemName: score.id == "library" ? "books.vertical.fill" : "star.fill")
                        .font(.system(size: size * 0.8))
                }
                Text(score.value).monospacedDigit()
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(score.label) \(score.value)")
        }
    }
}

struct TVDiscoveryInfo: View {
    let item: TVListFilm
    let chart: Bool

    private var duration: String? {
        guard let minutes = item.program?.runtimeMinutes, minutes > 0 else { return nil }
        if minutes < 60 { return "\(minutes) 分钟" }
        return minutes.isMultiple(of: 60) ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分"
    }

    var body: some View {
        let film = item.film
        let synopsis = item.program?.overview?.filmText ?? film.overview?.filmText
        VStack(alignment: .leading, spacing: chart ? 23 : 19) {
            Text(film.title).font(Cinema.heading(chart ? 71 : 84))
                .lineLimit(chart ? 2 : 1).minimumScaleFactor(0.52)
                .frame(height: chart ? nil : 118, alignment: .bottomLeading)
                .shadow(color: .black.opacity(0.6), radius: 8)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("discovery.title")
            HStack(spacing: 23) {
                if let date = film.premiere?.filmText ?? film.released?.filmText {
                    Text(date.replacingOccurrences(of: "-", with: "."))
                }
                if let day = film.weekday?.filmText { Text(day) }
                if film.isTV { Text(film.kind) }
                if let duration { Text(duration) }
                if let genres = item.program?.genres.prefix(2).joined(separator: " · ").filmText { Text(genres) }
                TVDiscoveryScore(item: item, size: 28)
                if chart && film.local == true {
                    Label("已入库", systemImage: "checkmark.circle.fill").foregroundStyle(Cinema.accent)
                }
            }
            .font(.system(size: 28, weight: .medium)).lineLimit(1).minimumScaleFactor(0.76)
            if let synopsis = synopsis ?? item.original ?? item.program?.reason?.filmText {
                Text(synopsis).lineLimit(chart ? 4 : 3, reservesSpace: !chart).lineSpacing(7)
                    .font(.system(size: 30)).foregroundStyle(Cinema.ink.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: .black.opacity(0.9), radius: 6)
                    .accessibilityIdentifier("discovery.overview")
            }
        }.frame(width: chart ? 835 : 925, alignment: .leading)
    }
}
