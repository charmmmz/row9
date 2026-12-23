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
    struct Listing: Decodable {
        let film: CompanionFilm
        let date: String
        private enum CodingKeys: CodingKey { case date }

        init(from decoder: Decoder) throws {
            film = try CompanionFilm(from: decoder)
            date = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .date)
        }
    }

    struct Search: Decodable {
        let date, tmdbid, status: String
        var label: String {
            switch status {
            case "matched": "自动搜索已匹配"
            case "unmatched": "已自动搜索 1 次"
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
    let pending, partial: Bool
    let events: [Listing]
    let searches: [Search]
    let history: [Log]
}

struct CalendarEntry: Identifiable {
    let id: String
    let date: Date
    let film: CompanionFilm
    let label: String
    let status: String
    let subscribed: Bool
    let searched: Bool

    static func merge(month: CalendarMonth?, scheduled: [ScheduledSubscription], movies: [SubscriptionItem],
                      shows: [SubscriptionItem], kind: String, only: Bool, digitalOnly: Bool) -> [Self] {
        var subs: [String: SubscriptionItem] = [:]
        for (type, items) in [(AddSubscriptionRequest.MediaType.movie, movies), (.tv, shows)] {
            for item in items {
                guard let source = SubscriptionSource(item, kind: type) else { continue }
                let key = "\(source.mediaID):\(source.season)"
                if subs[key]?.isPaused != false { subs[key] = item }
            }
        }
        var merged: [String: Self] = [:]
        func insert(_ film: CompanionFilm, _ date: Date, _ fallback: String) {
            guard let mid = film.catalogID, kind == "all" || kind == film.type else { return }
            let key = "\(mid):\(film.isTV ? film.seasonNumber : 0)"
            let sub = subs[key]
            if only && sub == nil { return }
            if let n = film.spec_episode, n < (sub?.firstEpisode ?? 1) { return }
            let day = BroadcastDay.iso(date)
            let id = key + ":" + (film.spec_episode.map(String.init) ?? (film.isTV ? day : "0"))
            let search = film.isTV ? nil : month?.searches.first { $0.tmdbid == mid && $0.date == day }
            let label = film.spec_episode.map { "第 \(film.seasonNumber) 季 · 第 \($0) 集" } ?? fallback
            var status = sub == nil ? "" : "已订阅"
            if sub?.isPaused == true { status = "订阅已暂停" }
            else if let search { status = search.label }
            else if sub != nil, !film.isTV, let month, day > month.today { status = "发行当天自动搜索 1 次" }
            var detail = merged[id]?.film ?? film
            let note = !film.isTV && label == "数字发行" ? "全球最早数字发行日" : label
            let outcome = search?.status == "unmatched" ? "已自动搜索 1 次，暂无匹配资源" : status
            detail.calendarNote = [note, day, outcome].filter { !$0.isEmpty }.joined(separator: " · ")
            merged[id] = Self(id: id, date: date, film: detail, label: label, status: status,
                              subscribed: sub != nil, searched: search?.status == "matched" || search?.status == "unmatched")
        }
        for entry in month?.events ?? [] {
            if let date = BroadcastDay.parse(entry.date) { insert(entry.film, date, "数字发行") }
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
            return ($0.film.spec_episode ?? 0) < ($1.film.spec_episode ?? 0)
        }
    }
}
