import SwiftUI

struct TVEditionSummary {
    let count: String
    let title: String

    init?(files: [FilmHoldings.Version]) {
        guard files.count > 1 else { return nil }
        count = "\(files.count) 个版本"
        let formats = files.map { file -> String? in
            guard let mark = file.formats().resolutionMark else { return nil }
            return mark == .uhd ? "4K" : mark.label
        }
        var seen = Set<String>()
        let resolutions = formats.compactMap { $0 }.filter { seen.insert($0).inserted }
        let cuts = files.compactMap { $0.cut?.label.filmText }
        if resolutions.count == 1, cuts.count == files.count, Set(cuts).count == files.count {
            title = filmLine(count, cuts.joined(separator: " / "))
        } else if !resolutions.isEmpty, !formats.contains(nil) {
            title = filmLine(count, resolutions.joined(separator: " / "))
        } else {
            title = count
        }
    }
}

extension FilmEpisodes.Row {
    func tvState(season: Int, lastAired: FilmCatalog.Aired?) -> (status: String, symbol: String, upcoming: Bool) {
        if file == nil, transfer == nil, !missing {
            guard let lastAired, lastAired.season > 0, lastAired.episode > 0 else {
                return ("播出待定", "questionmark.circle", false)
            }
            if (lastAired.season, lastAired.episode) < (season, id) {
                return ("未播出", "calendar", true)
            }
        }
        return (status, symbol, false)
    }
}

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

struct TVDetailRatings: View {
    let film: CompanionFilm
    let catalog: FilmCatalog?
    let server: String?
    @Environment(CompanionSession.self) private var session
    @State private var external: (path: String, values: [HomeMediaRating])?
    @State private var douban: (path: String, value: HomeMediaRating)?

    var body: some View {
        let request = TVFactRequest(film: film, catalog: catalog, permissions: session.permissions,
                                    movieReleases: session.movieReleases)
        let scores = TVDetailScore.scores(film: film, catalog: catalog,
                                          douban: douban?.path == request.ratings ? douban?.value : nil,
                                          external: external?.path == request.ratings ? external?.values ?? [] : [])
        VStack(spacing: 0) {
            if !scores.isEmpty {
                ViewThatFits(in: .horizontal) {
                    scoreLine(scores[...]).fixedSize()
                    VStack(alignment: .leading, spacing: 13) {
                        scoreLine(scores.prefix(4), aligned: true)
                        if scores.count > 4 { scoreLine(scores.dropFirst(4), aligned: true) }
                    }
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
    }

    private struct Ratings: Decodable { let ratings: [HomeMediaRating] }

    private func scoreLine(_ scores: ArraySlice<TVDetailScore>, aligned: Bool = false) -> some View {
        // A single row uses its natural width. Wrapped rows share separate slots
        // for the widest logo (IMDb) and a score up to 100%.
        HStack(spacing: 30) {
            ForEach(scores) { score in
                HStack(spacing: aligned ? 6 : 11) {
                    Group {
                        if let asset = score.mark(server: server) {
                            HomeRatingMark(asset: asset, size: score.id == "imdb" ? 25 : 31)
                        } else if score.id == "library" {
                            Image(systemName: "books.vertical.fill")
                                .font(.system(size: 26, weight: .medium))
                                .frame(width: 31, height: 31)
                        } else {
                            Text(score.label).font(.system(size: 25, weight: .medium)).foregroundStyle(Cinema.quiet)
                        }
                    }
                    .frame(width: aligned ? 48 : nil)
                    Text(score.value).font(.system(size: 31, weight: .semibold, design: .serif)).monospacedDigit()
                        .frame(width: aligned ? 82 : nil)
                }
                .lineLimit(1).minimumScaleFactor(0.78)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(score.label) \(score.value)")
                .accessibilityIdentifier("detail.rating." + score.id)
            }
        }
        .shadow(color: .black.opacity(0.65), radius: 5, y: 1)
    }
}

struct TVMovieReleases: View {
    let film: CompanionFilm
    let inLibrary: Bool?
    let visible: Bool
    @Environment(CompanionSession.self) private var session
    @State private var release: (path: String, response: MovieReleaseSchedule.Response)?

    var body: some View {
        let request = TVFactRequest(film: film, catalog: nil, permissions: session.permissions,
                                    movieReleases: session.movieReleases)
        let response = release?.path == request.releases ? release?.response : nil
        VStack(spacing: 0) {
            if visible, let facts = TVReleaseFacts(film: film, region: session.tmdbRegion,
                                                   response: response, inLibrary: inLibrary) {
                HStack(spacing: 44) {
                    ForEach(CalendarEntry.formats, id: \.self) { name in
                        let current = facts.phase.name == name
                        Text(filmLine(name, facts.dates[name] ?? "待定", current ? facts.phase.countdown : nil))
                            .foregroundStyle(current ? Cinema.accent : Cinema.quiet)
                            .accessibilityAddTraits(current ? .isSelected : [])
                            .accessibilityIdentifier("detail.release." + name)
                    }
                    Spacer(minLength: 0)
                    if let status = facts.status { Text(status).foregroundStyle(Cinema.quiet) }
                }
                .font(.system(size: 25, weight: .medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.top, 20)
            }
        }
        .task(id: request.releases) {
            guard let path = request.releases, release?.path != path,
                  let reply: MovieReleaseSchedule.Response = try? await session.api.companion(path),
                  !Task.isCancelled else { return }
            release = (path, reply)
        }
    }
}

extension FilmHoldings.EpisodeDetail {
    var duration: String? {
        guard let minutes = runtime_minutes, minutes > 0 else { return nil }
        return "\(minutes) 分钟"
    }

    var imagePath: String? { still?.trimmingCharacters(in: .whitespacesAndNewlines).filmText }
}

extension FilmEpisodes {
    var tvSummary: String {
        if let owned, total > 0, owned <= total { return "已入库 \(owned) / \(total) 集" }
        return filmLine(total > 0 ? "共 \(total) 集" : nil, owned.map { "已入库 \($0) 集" })
    }

    func hasStills(in library: FilmHoldings?, excluding failed: Set<String>) -> Bool {
        guard let details = library?.episode_details, !details.isEmpty else { return false }
        return rows.contains { row in
            guard row.file != nil, let path = details[String(row.id)]?.imagePath else { return false }
            return !failed.contains(path)
        }
    }
}
