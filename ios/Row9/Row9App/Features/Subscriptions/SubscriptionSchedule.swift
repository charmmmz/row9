import Foundation

extension SubscriptionItem {
    var isPaused: Bool { state == "P" || state == "Q" }
    // The API's current_ep is an inclusive lower bound, not a completed count.
    var firstEpisode: Int { max(1, currentEpisode ?? 1) }
    var progress: (completed: Int, total: Int)? {
        guard !upgrading, let totalEpisodes, totalEpisodes >= firstEpisode,
              let missingEpisodes, missingEpisodes >= 0 else { return nil }
        let total = totalEpisodes - firstEpisode + 1
        return (max(0, total - missingEpisodes), total)
    }
}

/// A server date is a calendar day, never a timestamp to convert from UTC.
enum BroadcastDay {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }

    static func parse(_ raw: String?) -> Date? {
        guard let raw, raw.utf8.count == 10 else { return nil }
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), y > 0 else { return nil }
        let components = DateComponents(year: y, month: m, day: d)
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    static func days(around date: Date, month: Bool) -> [Date] {
        let cal = calendar
        guard let interval = cal.dateInterval(of: month ? .month : .weekOfYear, for: date),
              let first = cal.dateInterval(of: .weekOfYear, for: interval.start)?.start else { return [] }
        let length = cal.dateComponents([.day], from: first, to: interval.end).day ?? 7
        return (0..<((length + 6) / 7 * 7)).compactMap { cal.date(byAdding: .day, value: $0, to: first) }
    }

    static func label(_ date: Date) -> String {
        "\(calendar.component(.month, from: date)) 月 \(calendar.component(.day, from: date)) 日"
    }
}

struct SubscriptionSource: Hashable, Sendable {
    let mediaID: String
    let season: Int
    var isMovie: Bool { season == 0 }

    init?(_ item: SubscriptionItem, kind: AddSubscriptionRequest.MediaType) {
        guard let id = item.tmdbID, id.wholeMatch(of: /(?:DB:)?[1-9][0-9]{0,15}/) != nil else { return nil }
        mediaID = id
        if kind == .tv {
            var text = (item.season ?? "").uppercased()
            if text.hasPrefix("S") { text.removeFirst() }
            guard let number = Int(text), (1...999).contains(number) else { return nil }
            season = number
        } else {
            season = 0
        }
    }
}

struct Broadcast: Hashable, Sendable {
    let date: Date
    let episode: Int?
    let label: String
}

struct BroadcastResponse: Decodable {
    struct Payload: Decodable {
        struct Episode: Decodable {
            let title: String?
            let start: String?
        }

        let events: [Episode]?
        let start: String?
        let release_type: String?
    }

    let data: Payload

    func broadcasts(for source: SubscriptionSource) -> [Broadcast] {
        if let events = data.events, !source.isMovie {
            return events.compactMap { event in
                guard let date = BroadcastDay.parse(event.start) else { return nil }
                // The existing TV endpoint encodes the episode as the final 第…集 in its title.
                let digits = event.title?.firstMatch(of: /第([0-9]{1,4})集$/)?.1
                let episode = digits.flatMap { Int($0) }
                let label = episode.map { String(format: "S%02dE%02d", source.season, $0) }
                    ?? "第 \(source.season) 季"
                return Broadcast(date: date, episode: episode, label: label)
            }
        }
        guard let date = BroadcastDay.parse(data.start) else { return [] }
        let label = source.isMovie ? (data.release_type?.nilIfEmpty ?? "上映") : "首播"
        return [Broadcast(date: date, episode: nil, label: label)]
    }
}

struct ScheduledSubscription: Identifiable {
    let item: SubscriptionItem
    let source: SubscriptionSource
    let broadcast: Broadcast
    var id: String { "\(source.mediaID):\(source.season):\(broadcast.date.timeIntervalSince1970):\(broadcast.label)" }
}

extension NastoolAPIClient: SubscriptionsAPI {
    func fetchBroadcasts(for source: SubscriptionSource, name: String) async throws -> [Broadcast] {
        var fields = ["id": source.mediaID]
        if !source.isMovie {
            fields["season"] = String(source.season)
            fields["name"] = name
        }
        let kind = source.isMovie ? "movie" : "tv"
        do {
            let response: BroadcastResponse = try await postForm(path: "/api/v1/subscribe/\(kind)/date", fields: fields)
            return response.broadcasts(for: source)
        } catch NastoolAPIError.serverMessage(let message)
            where ["数字发行日期不正确", "上映日期不正确"].contains(message) {
            return []
        }
    }
}

extension BroadcastDay {
    static func iso(_ date: Date) -> String {
        let cal = calendar
        return String(format: "%04d-%02d-%02d", cal.component(.year, from: date),
                      cal.component(.month, from: date), cal.component(.day, from: date))
    }
}

struct CalendarMonth: Decodable {
    struct Air: Decodable {
        let n: Int
        let date, name: String
    }

    struct Listing: Decodable {
        let film: CompanionFilm
        let date: String
        let name, region, digitalDate: String?
        let featureRank: Int?
        private enum CodingKeys: String, CodingKey {
            case date, name, region, digitalDate = "digital_date", featureRank = "feature_rank"
        }

        init(from decoder: Decoder) throws {
            film = try CompanionFilm(from: decoder)
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            date = try fields.decode(String.self, forKey: .date)
            name = try fields.decodeIfPresent(String.self, forKey: .name)
            region = try fields.decodeIfPresent(String.self, forKey: .region)
            digitalDate = try fields.decodeIfPresent(String.self, forKey: .digitalDate)
            featureRank = try fields.decodeIfPresent(Int.self, forKey: .featureRank)
        }
    }

    struct Search: Decodable {
        let date, tmdbid, status: String
        var label: String {
            switch status {
            case "matched": "自动搜索已匹配"
            case "unmatched": "暂无匹配资源"
            case "searching": "正在自动搜索"
            case "failed": "自动搜索失败"
            default: ""
            }
        }
    }

    struct Log: Decodable, Identifiable {
        let key, title, action, time: String
        let status, image: String?
        var outcome: String? {
            ["searching": "搜索中", "matched": "已匹配", "unmatched": "暂无匹配", "failed": "搜索失败"][status ?? ""]
        }
        var id: String { key }
        var label: String {
            ["added": "新增订阅", "edit": "修改订阅条件", "pause": "暂停订阅", "resume": "恢复订阅",
             "cancel": "取消订阅", "search": "开始搜索资源", "digital_search": "数字发行日自动搜索",
             "watching": "搜索结束，继续订阅", "finished": "订阅完成"][action] ?? action
        }
    }

    let today: String
    let start, end, updated, nextUpdate: String?
    let canRefresh: Bool?
    let calendarSync: Bool?
    let stale: Bool?
    let schedules: [String: [Air]]?
    let releases: [String: MovieReleaseSchedule.Dates]?
    let pending, partial: Bool
    let events: [Listing]
    let searches: [Search]
    let history: [Log]

    func refreshMessage(previous: String?) -> String {
        guard let updated, updated != previous else { return "日历未更新，请稍后重试" }
        return partial ? "日历已刷新，部分排期未能更新" : "日历已刷新"
    }
}

struct MovieReleaseSchedule: Decodable {
    typealias Dates = [String: [String: String]]
    let dates: Dates
    let region: String
    let today: String
    let status: String

    struct Response: Decodable {
        let dates: Dates
        let today: String

        func schedule(preserving seed: MovieReleaseSchedule?, region: String) -> MovieReleaseSchedule {
            let useSeed = dates[region] == nil && seed?.dates[region] != nil
            return MovieReleaseSchedule(dates: useSeed ? seed?.dates ?? dates : dates, region: region,
                                        today: today, status: seed?.status ?? "")
        }
    }

    func digitalHint(twoLines: Bool = false) -> String {
        guard let digital else { return "数字发行日期待定" }
        let date = digital.prefix(4) == today.prefix(4) ? dateLabel(digital).replacingOccurrences(of: " ", with: "") : digital
        let timing = date + " · " + Self.relative(digital, today: today, cinema: false)
        return "数字发行" + (twoLines ? "\n" : " ") + timing
    }
    var digital: String? { dates[region]?["数字发行"] }
    var overviewPhase: Phase? { phase(in: region) }

    struct Phase: Equatable {
        let name: String
        let day: String?
        let countdown: String?
    }

    func phase(in market: String) -> Phase? {
        let local = dates[market] ?? [:]
        // Prefer digital when two formats arrive on the same day.
        let upcoming = ["数字发行", "影院上映", "实体发行"].compactMap { name -> (String, String)? in
            guard let day = local[name], day >= today else { return nil }
            return (name, day)
        }
        if let (name, day) = upcoming.min(by: { $0.1 < $1.1 }) {
            return Phase(name: name, day: day, countdown: Self.relative(day, today: today, cinema: name == "影院上映"))
        }
        for name in ["实体发行", "数字发行"] {
            if let day = local[name] { return Phase(name: name, day: day, countdown: nil) }
        }
        return local["影院上映"] == nil ? nil : Phase(name: "数字发行", day: nil, countdown: nil)
    }

    static func detailStatus(_ status: String, paused: Bool? = nil) -> String? {
        if !status.isEmpty, status != "已订阅", status != "订阅已暂停" { return status }
        return (paused ?? (status == "订阅已暂停")) ? "订阅已暂停" : nil
    }

    func digitalCountdown(in market: String) -> String? {
        guard let day = dates[market]?["数字发行"], day >= today else { return nil }
        let label = Self.relative(day, today: today, cinema: false)
        return label.isEmpty ? nil : label
    }
    func columnDetail(_ format: String, in market: String) -> String? {
        guard let day = dates[market]?[format], BroadcastDay.parse(day) != nil else { return nil }
        if day < today || day.prefix(4) != today.prefix(4) { return String(day.prefix(4)) }
        return format == "数字发行" ? digitalCountdown(in: market) : nil
    }
    func dateLabel(_ day: String?, full: Bool = false) -> String {
        guard let day, let date = BroadcastDay.parse(day) else { return "待定" }
        let year = full ? "\(day.prefix(4)) 年 " : ""
        return year + BroadcastDay.label(date)
    }
    static func relative(_ raw: String?, today: String, cinema: Bool) -> String {
        guard let day = BroadcastDay.parse(raw), let origin = BroadcastDay.parse(today),
              let delta = BroadcastDay.calendar.dateComponents([.day], from: origin, to: day).day else { return "" }
        if delta < 0 { return cinema ? "已上映" : "已发行" }
        return delta == 0 ? "今天" : delta == 1 ? "明天" : "\(delta) 天后"
    }
}

struct CalendarFilters: Equatable {
    private(set) var kind: String
    private(set) var format: String
    var onlySubscribed: Bool
    var showFuture: Bool
    var days: Int
    var subscriptionKind: String

    init(key: String?, defaults: UserDefaults = .standard) {
        let saved = key.flatMap { defaults.dictionary(forKey: $0) } ?? [:]
        func mediaKind(_ field: String) -> String {
            guard let value = saved[field] as? String, ["MOV", "TV"].contains(value) else { return "all" }
            return value
        }
        kind = mediaKind("kind")
        subscriptionKind = mediaKind("subscriptionKind")
        let release = saved["format"] as? String ?? ""
        format = kind == "MOV" && CalendarEntry.formats.contains(release) ? release : ""
        onlySubscribed = saved["onlySubscribed"] as? Bool ?? false
        showFuture = saved["showFuture"] as? Bool ?? false
        let span = saved["days"] as? Int ?? 45
        days = CalendarEntry.ranges.contains(span) ? span : 45
    }

    func save(key: String?, defaults: UserDefaults = .standard) {
        guard let key else { return }
        defaults.set(["kind": kind, "format": format, "onlySubscribed": onlySubscribed,
                      "showFuture": showFuture, "days": days, "subscriptionKind": subscriptionKind], forKey: key)
    }

    mutating func selectKind(_ value: String) {
        kind = value
        if kind != "MOV" { format = "" }
    }

    mutating func selectFormat(_ value: String) {
        format = value
        kind = value.isEmpty ? "all" : "MOV"
    }

    mutating func reset() {
        selectKind("all")
        onlySubscribed = false
    }
}

struct CalendarEntry: Identifiable {
    static let formats = ["影院上映", "数字发行", "实体发行"]
    static let ranges = [7, 14, 30, 45, 60, 90]
    let id: String
    let date: Date
    let film: CompanionFilm
    let label: String
    let status: String
    let subscribed: Bool
    let searched: Bool
    var featureRank: Int?
    var market = "GLOBAL"

    func reminderID(season: Bool = false) -> String? {
        guard let mid = film.catalogID else { return nil }
        if film.isTV {
            guard let episode = film.spec_episode else { return nil }
            return "TV:\(mid):\(film.seasonNumber):\(season ? 0 : episode)"
        }
        return "MOV:\(mid):\(market):\(label)"
    }

    static func featured(_ rows: [Self]) -> Self? {
        rows.lazy.filter { $0.film.art != nil }.min { ($0.featureRank ?? .max) < ($1.featureRank ?? .max) }
    }

    static func merge(month: CalendarMonth?, scheduled: [ScheduledSubscription], movies: [SubscriptionItem],
                      shows: [SubscriptionItem], kind: String, only: Bool, digitalOnly: Bool,
                      region: String = "GLOBAL", format: String = "") -> [Self] {
        var subs: [String: SubscriptionItem] = [:]
        for (type, items) in [(AddSubscriptionRequest.MediaType.movie, movies), (.tv, shows)] {
            for item in items {
                guard let source = SubscriptionSource(item, kind: type) else { continue }
                let key = "\(source.mediaID):\(source.season)"
                if subs[key]?.isPaused != false { subs[key] = item }
            }
        }
        var merged: [String: Self] = [:]
        func insert(_ film: CompanionFilm, _ date: Date, _ fallback: String, listing: CalendarMonth.Listing? = nil) {
            guard let mid = film.catalogID, kind == "all" || kind == film.type else { return }
            let market = listing?.region ?? "GLOBAL"
            if !film.isTV && (market != region || (!format.isEmpty && fallback != format)) { return }
            let key = "\(mid):\(film.isTV ? film.seasonNumber : 0)"
            let sub = subs[key]
            if only && sub == nil { return }
            if let n = film.spec_episode, n < (sub?.firstEpisode ?? 1) { return }
            let day = BroadcastDay.iso(date)
            let id = key + ":" + (film.isTV ? film.spec_episode.map(String.init) ?? day : "\(market):\(fallback):\(day)")
            let digital = listing?.digitalDate?.nilIfEmpty ?? (market == "GLOBAL" && fallback == "数字发行" ? day : nil)
            let search = !film.isTV && fallback == "数字发行" && digital == day
                ? month?.searches.first { $0.tmdbid == mid && $0.date == day } : nil
            let label = film.spec_episode.map { "第 \(film.seasonNumber) 季 · 第 \($0) 集" }
                ?? fallback
            var status = sub == nil ? "" : "已订阅"
            if film.local == true { status = "已入库" }
            else if sub?.isPaused == true { status = "订阅已暂停" }
            else if let search { status = search.label }
            if !film.isTV, listing == nil, merged[id] != nil { return }
            var detail = merged[id]?.film ?? film
            if !film.isTV, let month, let dates = month.releases?[mid], !dates.isEmpty {
                detail.releaseSchedule = MovieReleaseSchedule(dates: dates, region: market, today: month.today, status: status)
            } else {
                var notes = [label, day]
                if let detail = MovieReleaseSchedule.detailStatus(status) { notes.append(detail) }
                detail.calendarNote = notes.joined(separator: " · ")
            }
            merged[id] = Self(id: id, date: date, film: detail, label: label, status: status,
                              subscribed: sub != nil, searched: search?.status == "matched" || search?.status == "unmatched",
                              featureRank: listing?.featureRank ?? merged[id]?.featureRank, market: market)
        }
        for entry in month?.events ?? [] {
            if let date = BroadcastDay.parse(entry.date) {
                insert(entry.film, date, entry.name?.nilIfEmpty ?? "数字发行", listing: entry)
            }
        }
        // A corrected subscription schedule replaces the same public episode, even if its day changed.
        for row in scheduled {
            if digitalOnly && row.source.isMovie && row.broadcast.label != "数字发行" { continue }
            insert(CompanionFilm(subscription: row.item, source: row.source, episode: row.broadcast.episode),
                   row.broadcast.date, row.broadcast.label)
        }
        return merged.values.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.subscribed != $1.subscribed { return $0.subscribed }
            if $0.film.isTV != $1.film.isTV { return !$0.film.isTV }
            if $0.film.title != $1.film.title { return $0.film.title < $1.film.title }
            if $0.film.spec_episode != $1.film.spec_episode { return ($0.film.spec_episode ?? 0) < ($1.film.spec_episode ?? 0) }
            return $0.id < $1.id
        }
    }
}
