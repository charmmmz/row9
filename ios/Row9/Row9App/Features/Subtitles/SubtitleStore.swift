import Foundation
import Observation

/// The server verifies this exact version again at each step. Never send a path or a version index.
struct SubtitleTarget: Hashable, Identifiable {
    let kind, mid, item, key: String
    let season, episode: Int
    var id: Self { self }

    init?(film: CompanionFilm, file: FilmHoldings.Version, season: Int, episode: Int?) {
        guard let owner = file.item_id, owner.wholeMatch(of: /[a-zA-Z0-9-]{1,128}/) != nil,
              let key = file.file_key, key.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        switch film.type {
        case "TV":
            guard let episode, (1...999).contains(season), (1...9999).contains(episode) else { return nil }
            self.season = season
            self.episode = episode
        case "MOV":
            self.season = 0
            self.episode = 0
        default: return nil
        }
        kind = film.type
        mid = film.mediaID ?? "local"
        item = owner
        self.key = key
    }

    var fields: [String: any Sendable] {
        ["kind": kind, "mid": mid, "item": item, "season": season, "episode": episode, "key": key]
    }

    var episodeLabel: String? {
        kind == "TV" ? String(format: "S%02dE%02d", season, episode) : nil
    }
}

final class SubtitleListing: Decodable, Identifiable, Sendable {
    struct Entry: Decodable, Identifiable {
        let id = UUID()
        let track: FilmHoldings.Version.Subtitle
        init(from decoder: Decoder) throws { track = try .init(from: decoder) }
    }
    let known: Bool
    let chinese: Bool?
    let tracks: [Entry]
    let reason: String

    func waitingForIndex(_ filename: String) -> Bool {
        tracks.contains { $0.track.external && $0.track.file == filename && $0.track.indexed == false }
    }
}

extension FilmHoldings {
    mutating func updateSubtitles(_ listing: SubtitleListing, for target: SubtitleTarget, season: Int) {
        // A failed probe must not erase previously confirmed tracks.
        guard listing.known || !listing.tracks.isEmpty else { return }
        func matches(_ file: Version) -> Bool {
            file.file_key == target.key && file.item_id == target.item
        }
        func update(_ files: inout [Version]) {
            guard let index = files.firstIndex(where: matches) else { return }
            var file = files[index]
            file.subtitles = listing.tracks.map(\.track)
            // Older servers omit both fields. Do not interpret an omitted flag as "no".
            if listing.chinese != nil || listing.tracks.contains(where: { $0.track.indexed != nil }) {
                file.chinese = listing.chinese
            }
            files[index] = file
        }
        if target.kind == "TV" {
            let episode = String(target.episode)
            guard target.season == season, episodes[episode] != nil else { return }
            update(&episodes[episode, default: []])
        } else {
            update(&versions)
        }
    }
}

enum SubtitleLanguage: String, CaseIterable, Decodable {
    case all, simplified = "zh-CN", traditional = "zh-TW", english = "en"

    var label: String {
        switch self {
        case .all: "全部语言"
        case .simplified: "简体中文"
        case .traditional: "繁体中文"
        case .english: "英语"
        }
    }

    func matches(_ value: String) -> Bool {
        let name = value.lowercased()
        switch self {
        case .all: return true
        case .simplified: return name.contains(/简|簡|zh[-_](cn|hans)|\b(chs|hans|simplified)\b|langchs/)
        case .traditional: return name.contains(/繁|zh[-_](tw|hk|hant)|\b(cht|hant|traditional)\b|langcht/)
        case .english: return name.contains(/英|\b(eng|en|english)\b|langeng/)
        }
    }
}

struct SubtitleCandidate: Decodable, Identifiable {
    let candidate, name, language, format, release, rate: String
    let match: Bool
    var id: String { candidate }
}

struct SubtitleOption: Decodable, Identifiable {
    let file, copy, ticket: String
    let replace: String?
    let can_replace: Bool
    var id: String { ticket }
}

struct SubtitlePreferences: Decodable {
    enum Duplicate: String, Decodable { case copy, skip, ask }
    let language: SubtitleLanguage
    let duplicate: Duplicate
}

@Observable @MainActor
final class SubtitleStore {
    enum Page { case library, results, review }
    enum Operation { case list, search, preview, save }
    enum Choice { case ask, skip, copy, replace }

    let target: SubtitleTarget
    private let session: CompanionSession
    private(set) var page = Page.library
    private(set) var busy: Operation?
    private(set) var error: String?
    private struct Saved: Decodable {
        let file: String
        let replaced: Bool
    }
    private var saved: Saved?
    var notice: String? {
        guard let saved else { return nil }
        if listing?.waitingForIndex(saved.file) == true {
            return filmLine("已保存，等待媒体库更新", saved.file)
        }
        return filmLine(saved.replaced ? "已替换外挂字幕" : "已添加外挂字幕", saved.file)
    }
    private(set) var saveIssue: String?
    private(set) var listing: SubtitleListing?
    private(set) var results: [SubtitleCandidate] = []
    private(set) var candidate: SubtitleCandidate?
    private(set) var options: [SubtitleOption] = []
    private(set) var selected: SubtitleOption?
    private(set) var choice = Choice.copy
    private var duplicate = SubtitlePreferences.Duplicate.copy
    var language = SubtitleLanguage.all
    var format = ""

    init(session: CompanionSession, target: SubtitleTarget) {
        self.session = session
        self.target = target
    }

    var canSearch: Bool {
        session.subtitleManagement && session.can("下载管理") && listing?.reason.isEmpty == true
    }

    var canReplace: Bool {
        session.can("媒体整理") && selected?.can_replace == true && selected?.replace?.filmText != nil
    }

    var visibleResults: [SubtitleCandidate] {
        results.filter { language.matches($0.language) && (format.isEmpty || format == $0.format) }
    }

    var formats: [String] { Set(results.map(\.format)).sorted() }

    private func request<Value: Decodable & Sendable>(_ operation: String, _ extra: [String: any Sendable] = [:]) async throws -> Value {
        try await session.api.companion("library/subtitles/" + operation, body: target.fields.merging(extra) { a, _ in a })
    }

    func refresh() async {
        guard session.subtitleManagement, page == .library, busy == nil else { return }
        busy = .list
        error = nil
        defer { busy = nil }
        do {
            let response: SubtitleListing = try await request("list")
            guard !Task.isCancelled, session.subtitleManagement else { return }
            listing = response
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func search() async {
        guard canSearch, busy == nil, page != .review else { return }
        struct Response: Decodable { let results: [SubtitleCandidate] }
        let first = page == .library
        page = .results
        busy = .search
        error = nil
        candidate = nil
        saved = nil
        saveIssue = nil
        defer { busy = nil }
        do {
            async let preferences: SubtitlePreferences? = try? session.api.companion("library/subtitle-preferences")
            let response: Response = try await request("search")
            let defaults = await preferences
            guard !Task.isCancelled, canSearch else { return }
            if first { language = defaults?.language ?? .all }
            duplicate = defaults?.duplicate ?? .copy
            results = response.results
            if !formats.contains(format) { format = "" }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func preview(_ result: SubtitleCandidate) async {
        guard canSearch, busy == nil, page == .results,
              let current = visibleResults.first(where: { $0.id == result.id }) else { return }
        struct Response: Decodable { let options: [SubtitleOption] }
        error = nil
        candidate = current
        busy = .preview
        defer { busy = nil }
        do {
            let response: Response = try await request("preview", ["candidate": current.candidate])
            guard !Task.isCancelled, canSearch else { return }
            guard let first = response.options.first else {
                error = "没有适用于当前视频的字幕文件"
                return
            }
            page = .review
            options = response.options
            select(first.id)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func select(_ ticket: String) {
        guard busy != .save, let item = options.first(where: { $0.ticket == ticket }) else { return }
        selected = item
        if item.replace == nil || duplicate == .copy { choice = .copy }
        else { choice = duplicate == .skip ? .skip : .ask }
    }

    func choose(_ next: Choice) {
        guard busy == nil, selected?.replace != nil, next != .replace || canReplace else { return }
        choice = next
    }

    func back() {
        guard busy == nil else { return }
        error = nil
        candidate = nil
        selected = nil
        options = []
        if page == .review { page = .results }
        else {
            results = []
            format = ""
            page = .library
        }
    }

    /// Pass the exact ticket shown in the replacement alert. A changed selection needs fresh consent.
    func save(replacing confirmedTicket: String? = nil) async {
        guard busy == nil, canSearch, page == .review, let selected,
              (choice == .copy && confirmedTicket == nil) ||
                (choice == .replace && canReplace && confirmedTicket == selected.ticket) else { return }
        busy = .save
        error = nil
        do {
            let fields: [String: any Sendable] = [
                "ticket": selected.ticket, "mode": choice == .replace ? "replace" : "copy",
                "confirmed": choice == .replace
            ]
            saved = try await request("save", fields)
        } catch NastoolAPIError.serverMessage(let message) {
            saveIssue = message
        } catch {
            // A transport failure may follow a successful write. Discard the ticket before rechecking.
            saveIssue = "未能确认保存结果，请核对字幕列表。\n" + error.localizedDescription
        }
        candidate = nil
        self.selected = nil
        options = []
        results = []
        format = ""
        page = .library
        busy = nil
        await refresh()
    }
}
