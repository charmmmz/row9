import Foundation
import Observation

/// The presenter owns the draft so adapting or dismissing a popover never starts a second read.
@MainActor @Observable
final class SubscriptionRequest: Identifiable {
    let film: CompanionFilm
    let season: Int
    let endpoint: String
    var draft: SubscriptionDraft?
    var error: String?
    private var loading = false

    init(film: CompanionFilm, mediaID: String, season: Int) {
        self.film = film
        self.season = season
        endpoint = "films/\(film.type)/\(mediaID)/subscription-settings"
    }

    func load(_ api: NastoolAPIClient) {
        guard !loading, draft == nil else { return }
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do {
                let settings: SubscriptionSettings = try await api.companion(endpoint)
                draft = SubscriptionDraft(settings, isTV: film.isTV, season: season)
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SubscriptionSettings: Decodable {
    struct Options: Decodable {
        let quality, source, audio, rss, search: [String]
        var selection: SubscriptionSelection.Options?
        var fourKAtmos: Bool?
    }
    struct Season: Decodable {
        let number, total: Int
        let owned: Set<Int>?
    }
    struct Entry: Decodable {
        let id, number, start: Int
        let limit: Int?
        let revision: String
        let busy, upgrade: Bool
        let rules: SubscriptionConditions?
        var fourKAtmos: Bool?
    }
    let options: Options
    let entries: [Entry]
    let seasons: [Season]
    let movieOwned: Bool?
    let future: String
}

struct SubscriptionSelection: Decodable, Equatable {
    enum Mode: String, Decodable, CaseIterable {
        case score, seeder, site

        var label: String {
            switch self {
            case .score: "评分优先"
            case .seeder: "做种优先"
            case .site: "站点优先"
            }
        }
    }

    struct Options: Decodable {
        let order: Mode
        let weight: Int

        func choice(_ mode: Mode) -> SubscriptionSelection {
            SubscriptionSelection(mode: mode, weight: mode == .score ? weight : nil)
        }
    }

    let mode: Mode
    let weight: Int?
}

struct SubscriptionConditions: Decodable, Equatable {
    var quality = ""
    var selection: SubscriptionSelection?
    var source: [String] = []
    var audio: [String] = []
    var rss: [String] = []
    var search: [String] = []
    var team = ""
    var word = ""

    var payload: [String: any Sendable] {
        var result: [String: any Sendable] = [
            "quality": quality, "source": source, "audio": audio, "rss": rss, "search": search,
            "team": team.trimmingCharacters(in: .whitespacesAndNewlines),
            "word": word.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        if let selection {
            var value: [String: any Sendable] = ["mode": selection.mode.rawValue]
            value["weight"] = selection.weight
            result["selection"] = value
        }
        return result
    }
}

struct SeasonSelection: Identifiable {
    let id, total: Int
    let owned: Set<Int>?
    let subscribed: Bool
    var selected: Bool
    var start = 1
    var manualUpgrade: Bool?

    var selectable: Bool { !subscribed && total > 0 }
    var complete: Bool { total > 0 && owned?.count == total }
    var hasFiles: Bool { owned?.contains(where: { $0 >= start }) == true }
    var upgrade: Bool {
        guard let owned else { return manualUpgrade ?? false }
        guard hasFiles else { return false }
        return manualUpgrade ?? (owned.lazy.filter { $0 >= start }.count == total - start + 1)
    }
    var status: String {
        if subscribed { return "已订阅" }
        if total == 0 { return "集数待定" }
        guard let owned else { return "\(total) 集" }
        if owned.isEmpty { return "\(total) 集 · 未入库" }
        if complete { return "\(total) 集 · 已收齐" }
        return "已入库 \(owned.count) / \(total) 集"
    }
    var mode: String {
        guard hasFiles else { return start > 1 ? "第 \(start) 集起" : "" }
        return filmLine(start > 1 ? String(format: "E%02d", start) : nil, upgrade ? "洗版" : complete ? nil : "补缺")
    }
}

struct SubscriptionDraft {
    let settings: SubscriptionSettings
    let entry: SubscriptionSettings.Entry?
    let isTV: Bool
    let currentSeason: Int
    var rows: [SeasonSelection]
    var rules: SubscriptionConditions
    var movieUpgrade: Bool
    var future: Bool

    init(_ settings: SubscriptionSettings, isTV: Bool, season: Int, adding: Bool = false) {
        self.settings = settings
        self.isTV = isTV
        currentSeason = season
        let current = adding ? nil : settings.entries.first { $0.number == (isTV ? season : 0) }
        entry = current
        rules = current?.rules ?? SubscriptionConditions()
        if current == nil { rules.selection = settings.options.selection?.choice(.score) }
        if current == nil && settings.options.fourKAtmos == true && settings.options.quality.contains("4k") {
            rules.quality = "4k"
        }
        movieUpgrade = current?.upgrade ?? (settings.movieOwned == true)
        future = !settings.future.isEmpty
        let subscribed = Set(settings.entries.map(\.number))
        rows = settings.seasons.map { info in
            let editing = current?.number == info.number
            let total = editing ? current?.limit ?? info.total : info.total
            var selection = SeasonSelection(
                id: info.number, total: total, owned: info.owned?.filter { $0 > 0 && $0 <= total },
                subscribed: subscribed.contains(info.number) && !editing,
                selected: editing || (!adding && info.number == season && total > 0),
                start: editing ? current?.start ?? 1 : 1, manualUpgrade: editing ? current?.upgrade : nil)
            if editing && current?.upgrade == true && !selection.hasFiles {
                // A temporary loss of library visibility must not silently clear a saved upgrade.
                selection = SeasonSelection(id: info.number, total: total, owned: nil, subscribed: false,
                                            selected: true, start: selection.start, manualUpgrade: true)
            }
            return selection
        }
        if isTV, current == nil, !adding, !rows.contains(where: \.selected), rows.count == 1, rows[0].selectable {
            rows[0].selected = true
        }
    }

    var readOnly: Bool { entry.map { $0.busy || $0.rules == nil } ?? false }
    var changedFuture: Bool { future == settings.future.isEmpty }
    var canSave: Bool {
        guard !readOnly, rules.team.count <= 40, rules.word.count <= 40 else { return false }
        if !isTV { return true }
        let selected = rows.filter(\.selected)
        if selected.isEmpty { return entry == nil && changedFuture }
        return selected.allSatisfy { $0.selectable && $0.start > 0 && $0.start <= $0.total }
    }

    mutating func selectMissing() {
        guard entry == nil else { return }
        for index in rows.indices {
            rows[index].selected = rows[index].selectable && rows[index].owned != nil && !rows[index].complete
        }
    }

    func payload(cancel: Bool = false) -> [String: any Sendable] {
        typealias Fields = [String: any Sendable]
        var body: Fields = ["operation": cancel ? "cancel" : entry == nil ? "add" : "edit"]
        var items: [Fields]
        if cancel, let entry {
            items = [["number": entry.number]]
        } else {
            body["rules"] = rules.payload
            items = isTV ? rows.filter(\.selected).map {
                ["number": $0.id, "start": $0.start, "upgrade": $0.upgrade] as Fields
            } : [["number": 0, "start": 1, "upgrade": movieUpgrade]]
            if isTV && changedFuture {
                body["future"] = ["enabled": future, "revision": settings.future] as Fields
            }
        }
        if let entry, items.count == 1 {
            items[0]["id"] = entry.id
            items[0]["revision"] = entry.revision
        }
        body["items"] = items
        return body
    }
}
