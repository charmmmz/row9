import SwiftUI

extension CompanionFilm {
    func tvCalendarNote(inLibrary: Bool?) -> String? {
        guard let calendarNote, inLibrary == false else { return calendarNote }
        return calendarNote.components(separatedBy: " · ").filter { $0 != "已入库" }.joined(separator: " · ").filmText
    }
}

struct TVFactRequest {
    let ratings: String?
    let releases: String?

    static func canRead(_ permissions: Set<String>?) -> Bool {
        // The companion detail endpoints accept any of these page permissions.
        let pages: Set<String> = ["探索", "我的媒体库", "订阅管理", "下载管理", "媒体整理", "资源搜索"]
        return permissions?.isDisjoint(with: pages) == false
    }

    init(film: CompanionFilm, catalog: FilmCatalog?, permissions: Set<String>?, movieReleases: Bool) {
        let allowed = Self.canRead(permissions)
        if allowed, ["MOV", "TV"].contains(film.type), let id = catalog?.imdb_id,
           id.wholeMatch(of: /tt[0-9]{7,12}/) != nil {
            ratings = "films/\(film.type)/ratings/\(id)"
        } else { ratings = nil }
        if allowed, movieReleases, film.type == "MOV", let id = film.mediaID, id == film.catalogID {
            releases = "films/MOV/\(id)/releases"
        } else { releases = nil }
    }
}

struct TVDetailScore: Identifiable {
    let id, label, value: String
    var logo: String? { HomeRatingLogo.assetName(for: id) }

    func mark(server: String?) -> String? {
        guard id == "library" else { return logo }
        switch server?.filmText?.lowercased() {
        case "jellyfin": return "jellyfin-logo"
        case "emby": return "mark-emby"
        default: return nil
        }
    }

    private static let order = ["douban", "imdb", "rotten_tomatoes", "tmdb", "rotten_popcorn",
                                "metacritic", "letterboxd", "rogerebert"]
    private var rank: Int { Self.order.firstIndex(of: id) ?? Self.order.count }

    static func scores(film: CompanionFilm, catalog: FilmCatalog?, douban: HomeMediaRating? = nil,
                       external: [HomeMediaRating] = []) -> [Self] {
        var seen = Set<String>()
        func score(_ rating: HomeMediaRating) -> Self? {
            let text = rating.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = rating.visibleSource, !key.isEmpty, !text.isEmpty,
                  text.wholeMatch(of: /0(?:\.0+)?%?/) == nil, seen.insert(key).inserted else { return nil }
            let label = key == "library" ? "片库评分" : HomeRatingLogo.displayName(for: key, label: rating.label)
            return Self(id: key, label: label, value: text)
        }
        func vote(_ value: Double?, source: String) -> HomeMediaRating? {
            guard let value, value > 0, value <= 10 else { return nil }
            return HomeMediaRating(source: source, label: source, displayText: String(format: "%.1f", value))
        }
        let primary = film.catalogID.flatMap {
            vote(catalog?.vote, source: $0.hasPrefix("DB:") ? "douban" : "tmdb")
        }
        // Keep the entry and library scores even when the provider supplies more than two rows.
        let seeds = [primary, vote(catalog?.library_rating, source: "library"), douban, film.rating]
            .compactMap { $0 }.compactMap(score)
        let extra = external.compactMap(score).sorted { $0.rank < $1.rank }
        return (seeds + extra.prefix(8 - seeds.count)).sorted { $0.rank < $1.rank }
    }
}

struct TVReleaseFacts {
    let dates: [String: String]
    let phase: MovieReleaseSchedule.Phase
    let status: String?

    init?(film: CompanionFilm, region: String, response: MovieReleaseSchedule.Response?, inLibrary: Bool? = nil) {
        guard film.type == "MOV" else { return nil }
        let seed = film.releaseSchedule
        let fresh = response?.schedule(preserving: seed, region: region)
        guard let schedule = BroadcastDay.parse(fresh?.today) == nil ? seed : fresh,
              let local = schedule.dates[region] else { return nil }
        let valid = local.filter { BroadcastDay.parse($0.value) != nil }
        let timeline = MovieReleaseSchedule(dates: [region: valid], region: region,
                                            today: schedule.today, status: schedule.status)
        guard let current = timeline.overviewPhase else { return nil }
        dates = valid
        phase = current
        let owned = inLibrary ?? film.local ?? (film.item_id?.filmText != nil)
        let paused = film.subscriptions?.contains { $0.state == "P" || $0.state == "Q" }
        let state = inLibrary == false && schedule.status == "已入库" ? "" : schedule.status
        status = owned ? "已入库" : MovieReleaseSchedule.detailStatus(state, paused: paused)
    }
}

struct TVDetailFacts: View {
    let film: CompanionFilm
    let catalog: FilmCatalog?
    let inLibrary: Bool?
    @Environment(CompanionSession.self) private var session
    @State private var external: (path: String, values: [HomeMediaRating])?
    @State private var douban: (path: String, value: HomeMediaRating)?
    @State private var release: (path: String, response: MovieReleaseSchedule.Response)?

    var body: some View {
        let request = TVFactRequest(film: film, catalog: catalog, permissions: session.permissions,
                                    movieReleases: session.movieReleases)
        let scores = TVDetailScore.scores(film: film, catalog: catalog,
                                          douban: douban?.path == request.ratings ? douban?.value : nil,
                                          external: external?.path == request.ratings ? external?.values ?? [] : [])
        let response = release?.path == request.releases ? release?.response : nil
        VStack(alignment: .leading, spacing: 24) {
            if let facts = TVReleaseFacts(film: film, region: session.tmdbRegion, response: response, inLibrary: inLibrary) {
                timeline(facts)
            }
            if !scores.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading), count: 4),
                          spacing: 16) {
                    ForEach(scores) { score in badge(score) }
                }
            }
        }
        .task(id: request.ratings) {
            guard let path = request.ratings, external?.path != path,
                  let reply: Ratings = try? await session.api.companion(path), !Task.isCancelled else { return }
            external = (path, reply.ratings)
        }
        .task(id: request.ratings) {
            guard let path = request.ratings, douban?.path != path,
                  let reply: Ratings = try? await session.api.companion(path, query: ["source": "douban"]),
                  !Task.isCancelled, let value = reply.ratings.first(where: { $0.visibleSource == "douban" }) else { return }
            douban = (path, value)
        }
        .task(id: request.releases) {
            guard let path = request.releases, release?.path != path,
                  let reply: MovieReleaseSchedule.Response = try? await session.api.companion(path),
                  !Task.isCancelled else { return }
            release = (path, reply)
        }
    }

    private struct Ratings: Decodable { let ratings: [HomeMediaRating] }

    private func badge(_ score: TVDetailScore) -> some View {
        HStack(spacing: 10) {
            if let asset = score.logo {
                let wordmark = score.id == "imdb"
                let side: CGFloat = wordmark ? 76 : 34
                Image(asset).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: side, height: side)
                    .frame(width: wordmark ? 64 : 34, height: 34).clipped()
            } else {
                Text(score.label).font(.system(size: 24, weight: .medium))
            }
            Text(score.value).font(.system(size: 31, weight: .medium)).monospacedDigit()
        }
        .lineLimit(1).minimumScaleFactor(0.75).frame(height: 40)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(score.label) \(score.value)")
        .accessibilityIdentifier("detail.rating." + score.id)
    }

    private func timeline(_ facts: TVReleaseFacts) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text("发行日程").font(.system(size: 28, weight: .semibold))
                Spacer()
                Text(filmLine(facts.phase.countdown.map { filmLine(facts.phase.name, $0) }, facts.status))
                    .font(.system(size: 25)).foregroundStyle(Cinema.quiet)
            }
            HStack(spacing: 18) {
                ForEach(CalendarEntry.formats, id: \.self) { name in
                    let current = facts.phase.name == name
                    let date = facts.dates[name] ?? "待定"
                    VStack(alignment: .leading, spacing: 5) {
                        Text(name).font(.system(size: 24, weight: .medium))
                        Text(date).font(.system(size: 29, weight: .medium)).monospacedDigit()
                    }
                    .foregroundStyle(current ? Cinema.accent : Cinema.quiet)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .accessibilityIdentifier("detail.release." + name)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
    }
}
