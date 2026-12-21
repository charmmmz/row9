import SwiftUI

enum HomeDetailSearchSubmissionState: Equatable {
    case idle
    case submitting
    case submitted
}

enum HomeDetailSearchActionPresentation {
    static func isDisabled(state: HomeDetailSearchSubmissionState) -> Bool {
        state == .submitting
    }

    static func title(for state: HomeDetailSearchSubmissionState) -> String {
        switch state {
        case .idle: "查找资源"
        case .submitting: "提交中…"
        case .submitted: "已提交"
        }
    }

    static func systemImageName(for state: HomeDetailSearchSubmissionState) -> String {
        state == .submitted ? "checkmark.circle.fill" : "magnifyingglass"
    }
}

struct FilmDetailScores {
    let primary: [HomeDetailRatingBadge]
    let facts: [HomeDetailRatingBadge]

    init(film: CompanionFilm, home: MediaDetailItem?, vote: Double?, douban: HomeMediaRating?,
         external: [HomeMediaRating], libraryRating: Double? = nil) {
        let id = film.catalogID ?? ""
        if id.isEmpty && libraryRating == nil {
            self.init(badges: home.map { HomeDetailRating.badges(for: $0) } ?? [])
            return
        }
        var ratings = [douban, film.rating].compactMap { $0 } + (home?.ratings ?? []) + external
        if let libraryRating {
            ratings.insert(HomeMediaRating(source: "library", label: "媒体库",
                                           displayText: String(format: "%.1f", libraryRating)), at: 0)
        }
        if !id.isEmpty, let vote, vote > 0 && vote <= 10 {
            let source = id.hasPrefix("DB:") ? "douban" : "tmdb"
            ratings.insert(HomeMediaRating(source: source, label: HomeRatingLogo.displayName(for: source),
                                           displayText: String(format: "%.1f", vote)), at: 0)
        }
        let item = MediaDetailItem(
            tmdbID: id, mediaType: film.type, title: film.title, year: film.released,
            posterPath: nil, backdropPath: nil, overview: nil, voteText: home?.voteText,
            ratings: ratings, isFavorite: false, rssID: nil)
        self.init(badges: HomeDetailRating.badges(for: item))
    }

    init(badges: [HomeDetailRatingBadge]) {
        // Apply this order only to detail cards. Posters keep the feed's score.
        let order = ["douban", "imdb", "rotten_tomatoes", "tmdb", "rotten_popcorn",
                     "metacritic", "letterboxd", "rogerebert"]
        func rank(_ badge: HomeDetailRatingBadge) -> Int {
            let key = HomeRatingLogo.normalizedSource(for: badge.source.nilIfEmpty ?? badge.label)
            return order.firstIndex(of: key) ?? order.count
        }
        let sorted = badges.sorted { rank($0) < rank($1) }
        primary = Array(sorted.prefix(8))
        facts = Array(sorted.dropFirst(primary.count))
    }
}

struct FilmScoreFacts: View {
    let badges: [HomeDetailRatingBadge]

    var body: some View {
        ForEach(badges) { badge in
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(badge.label)
                    .foregroundStyle(Cinema.quiet)
                if let url = badge.url {
                    Link(badge.displayText, destination: url).tint(Cinema.accent)
                } else {
                    Text(badge.displayText)
                }
            }
        }
    }
}

enum HomeDetailLayout {
    static func ratingColumns(count: Int, width: CGFloat, minimum: CGFloat) -> Int {
        let capacity = max(1, Int(width / max(1, minimum)))
        // Two balanced rows are easier to scan than three columns and an orphan.
        let columns = capacity >= 4 ? 4 : capacity == 3 && count > 3 ? 2 : capacity
        return max(1, min(count, columns))
    }
}

extension AddSubscriptionRequest.MediaType {
    init?(homeType: String) {
        switch homeType.uppercased() {
        case "MOV", "MOVIE":
            self = .movie
        case "TV", "SHOW":
            self = .tv
        default:
            return nil
        }
    }
}

enum HomeDetailSubtitle {
    private static let genreNames = [
        "Action": "动作", "Adventure": "冒险", "Animation": "动画", "Comedy": "喜剧",
        "Crime": "犯罪", "Documentary": "纪录片", "Drama": "剧情", "Family": "家庭",
        "Fantasy": "奇幻", "History": "历史", "Horror": "恐怖", "Music": "音乐",
        "Mystery": "悬疑", "Romance": "爱情", "Science Fiction": "科幻", "Sci-Fi": "科幻", "TV Movie": "电视电影",
        "Thriller": "惊悚", "War": "战争", "Western": "西部", "Action & Adventure": "动作冒险",
        "Kids": "儿童", "News": "新闻", "Reality": "真人秀", "Sci-Fi & Fantasy": "科幻奇幻",
        "Soap": "肥皂剧", "Talk": "脱口秀", "War & Politics": "战争政治",
    ]

    static func kind(_ mediaType: String) -> String {
        switch mediaType.uppercased() {
        case "TV", "SHOW": "剧集"
        default: "电影"
        }
    }

    static func text(for item: MediaDetailItem, detail: HomeMediaDetail? = nil) -> String {
        return filmLine(item.year?.nilIfEmpty, detail?.runtime?.nilIfEmpty, genres(detail?.genres))
    }

    static func genres(_ values: [String]?) -> String? {
        values?.compactMap { value -> String? in
            guard let name = value.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { return nil }
            return genreNames[name] ?? name
        }.joined(separator: " / ")
    }
}

struct HomeDetailCredit: Identifiable, Equatable {
    let person: String
    var jobs: [String]
    var id: String { person }

    private static let roles = [
        "Director": "导演", "Creator": "创剧人", "Writer": "编剧", "Screenplay": "编剧",
        "Story": "故事", "Novel": "原著", "Producer": "制片人", "Executive Producer": "执行制片人",
        "Editor": "剪辑", "Director of Photography": "摄影指导", "Original Music Composer": "原创音乐",
        "Music": "音乐", "Production Design": "美术指导", "Costume Design": "服装设计",
    ]
    private static let priority = ["导演", "创剧人", "编剧", "故事", "原著", "制片人", "执行制片人"]

    static func credits(for crews: [HomeMediaCrew]) -> [Self] {
        var credits: [Self] = []
        for crew in crews {
            guard let key = crew.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                let value = crew.name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            else { continue }
            // Older servers also sent {role: person}. Only reverse a recognized job.
            let reversed = roles[key] != nil || roles.values.contains(key)
            let (person, job) = reversed ? (value, key) : (key, value)
            let role = roles[job] ?? job
            if let index = credits.firstIndex(where: { $0.person == person }) {
                if !credits[index].jobs.contains(role) { credits[index].jobs.append(role) }
            } else {
                credits.append(Self(person: person, jobs: [role]))
            }
        }
        func rank(_ job: String) -> Int { priority.firstIndex(of: job) ?? priority.count }
        for index in credits.indices {
            credits[index].jobs.sort { rank($0) < rank($1) }
        }
        return credits.sorted { rank($0.jobs.first ?? "") < rank($1.jobs.first ?? "") }
    }
}
