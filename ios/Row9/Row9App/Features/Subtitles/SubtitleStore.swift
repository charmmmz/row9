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

struct SubtitleSync: Decodable, Sendable {
    struct Adjustment: Decodable, Sendable {
        struct Segment: Decodable, Sendable, Identifiable {
            let first, start_ms, offset_ms, count: Int
            var id: Int { first }
            var timestamp: String {
                String(format: "%02d:%02d:%02d.%03d", start_ms / 3600000, start_ms / 60000 % 60,
                       start_ms / 1000 % 60, start_ms % 1000)
            }
        }

        let total, changed, resized, min_ms, max_ms: Int
        let segments: [Segment]?
    }

    let state: String
    let offset_ms: Int?
    let confidence: Double?
    let output: String?
    let adjustment: Adjustment?

    private static func seconds(_ ms: Int) -> String {
        String(format: "%.3f", abs(Double(ms)) / 1000)
    }

    static func shiftText(_ ms: Int) -> String {
        guard ms != 0 else { return "未调整" }
        return "\(ms > 0 ? "延后" : "提前") \(seconds(ms)) 秒"
    }

    var adjustmentText: String? {
        if state == "aligned" || state == "review" { return "未调整时间轴" }
        guard state == "synced" else { return nil }
        guard let change = adjustment else {
            guard let offset_ms, offset_ms != 0 else { return "无法核对调整量" }
            return "整体" + Self.shiftText(offset_ms)
        }
        guard change.changed > 0 else { return "时间码未变化" }
        let low = change.min_ms, high = change.max_ms
        let total = change.total.formatted()
        let count = change.changed == change.total ? total : "\(change.changed.formatted()) / \(total)"
        if low == high { return "整体\(Self.shiftText(low)) · \(count) 条" }
        let range: String
        if low < 0 && high > 0 {
            range = "\(Self.shiftText(low))至\(Self.shiftText(high))"
        } else {
            let start = Self.seconds(high > 0 ? low : high)
            let end = Self.seconds(high > 0 ? high : low)
            range = "\(high > 0 ? "延后" : "提前") \(start)–\(end) 秒"
        }
        let mode = change.resized > 0 ? "起止时间" : change.segments.map { "分 \($0.count) 段" } ?? "逐条"
        return "\(mode)\(range) · \(count) 条"
    }

    var active: Bool { state == "queued" || state == "running" || state == "stopping" }
    var summary: String {
        switch state {
        case "queued": return "等待校准"
        case "stopping": return "正在停止校准"
        case "stopped": return "已停止，原字幕已保留"
        case "running": return "正在校准时间轴"
        case "aligned": return "时间轴已匹配"
        case "synced":
            guard let offset_ms, offset_ms != 0 else { return "已生成校时版" }
            return "已生成校时版 · " + Self.shiftText(offset_ms)
        case "review": return "匹配不确定，请核对片源"
        case "failed": return "校准失败，原字幕已保留"
        default: return "校准状态未知"
        }
    }
}

final class SubtitleListing: Decodable, Identifiable, Sendable {
    struct Entry: Decodable, Identifiable {
        let id: Int
        let track: FilmHoldings.Version.Subtitle
        let sync: SubtitleSync?
        let sync_ticket: String?
        let synced_copy: Bool?
        let cue_ms: [Int]?
        private enum Keys: CodingKey { case sync, sync_ticket, synced_copy, cue_ms }
        init(from decoder: Decoder) throws {
            id = decoder.codingPath.last?.intValue ?? 0
            track = try .init(from: decoder)
            let fields = try decoder.container(keyedBy: Keys.self)
            sync = try fields.decodeIfPresent(SubtitleSync.self, forKey: .sync)
            sync_ticket = try fields.decodeIfPresent(String.self, forKey: .sync_ticket)
            synced_copy = try fields.decodeIfPresent(Bool.self, forKey: .synced_copy)
            cue_ms = try fields.decodeIfPresent([Int].self, forKey: .cue_ms)
        }
    }
    let known: Bool
    let chinese: Bool?
    let tracks: [Entry]
    let reason: String
    let sources: [String]?

    var searchNote: String {
        let active = (sources ?? ["assrt"]).map(SubtitleCandidate.providerName)
        return active.isEmpty ? "" : "可用来源 · " + active.joined(separator: "、")
    }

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
    let source, video_rate: String?
    let hash_match, filename_match, rate_mismatch: Bool?
    var id: String { candidate }
    static func providerName(_ source: String) -> String {
        switch source {
        case "assrt": "Assrt"
        case "opensubtitles": "OpenSubtitles"
        default: source
        }
    }
    var sourceID: String { source ?? "assrt" }
    var provider: String { Self.providerName(sourceID) }
    var matched: Bool { rate_mismatch != true && (hash_match == true || filename_match == true || match) }
    var matchLabel: String {
        if rate_mismatch == true { return "帧率不同" }
        if hash_match == true { return "文件哈希匹配" }
        if filename_match == true { return "文件名匹配" }
        return match ? "片源规格相符" : "待核对"
    }
    var rateWarning: String? {
        guard rate_mismatch == true, let video_rate, !rate.isEmpty else { return nil }
        return "视频 \(video_rate)，字幕 \(rate)，播放时可能逐渐不同步。"
    }
}

struct SubtitleOption: Decodable, Identifiable {
    let file, copy, ticket: String
    let replace: String?
    let can_replace: Bool
    let can_sync: Bool?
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
    enum Operation: Equatable { case list, search, preview, save, sync(Int) }
    enum Choice { case ask, skip, copy, replace }

    let target: SubtitleTarget
    private let session: CompanionSession
    private(set) var page = Page.library
    private(set) var busy: Operation?
    private(set) var error: String?
    private struct Saved: Decodable {
        let file: String
        let replaced: Bool
        let sync: SubtitleSync?
    }
    private var saved: Saved?
    var notice: String? {
        guard let saved else { return nil }
        if saved.sync?.state == "failed" {
            return filmLine("已保存，校准未启动，可稍后手动校准", saved.file)
        }
        if listing?.waitingForIndex(saved.file) == true {
            return filmLine("已保存，等待媒体库更新", saved.file)
        }
        return filmLine(saved.replaced ? "已替换外挂字幕" : "已添加外挂字幕", saved.file)
    }
    private(set) var saveIssue: String?
    private(set) var listing: SubtitleListing?
    private(set) var results: [SubtitleCandidate] = []
    private(set) var sources: [String] = []
    private(set) var searchWarnings: [String] = []
    private(set) var candidate: SubtitleCandidate?
    private(set) var options: [SubtitleOption] = []
    private(set) var selected: SubtitleOption?
    private(set) var choice = Choice.copy
    private var duplicate = SubtitlePreferences.Duplicate.copy
    var language = SubtitleLanguage.all
    var sourceFilter = ""
    var format = ""
    var autoSync = true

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
        results.filter {
            (sourceFilter.isEmpty || $0.sourceID == sourceFilter) &&
            language.matches($0.language) && (format.isEmpty || format == $0.format)
        }
    }

    func resetFilters() {
        sourceFilter = ""
        language = .all
        format = ""
    }

    var formats: [String] { Set(results.map(\.format)).sorted() }

    private func request<Value: Decodable & Sendable>(_ operation: String, _ extra: [String: any Sendable] = [:]) async throws -> Value {
        try await session.api.companion("library/subtitles/" + operation, body: target.fields.merging(extra) { a, _ in a })
    }

    var followingSync: Bool {
        page == .library && error == nil && session.subtitleManagement
            && listing?.tracks.contains(where: { $0.sync?.active == true }) == true
    }

    func refresh(quiet: Bool = false) async {
        guard session.subtitleManagement, page == .library, busy == nil else { return }
        let previous = listing
        if !quiet { busy = .list }
        error = nil
        defer { if !quiet { busy = nil } }
        func stillCurrent() -> Bool {
            !Task.isCancelled && session.subtitleManagement && page == .library
                && (!quiet || (busy == nil && listing === previous))
        }
        do {
            let response: SubtitleListing = try await request("list")
            guard stillCurrent() else { return }
            listing = response
        } catch {
            if stillCurrent() { self.error = error.localizedDescription }
        }
    }

    func canSync(_ entry: SubtitleListing.Entry) -> Bool {
        session.subtitleManagement && session.can("下载管理") && entry.track.external
            && entry.synced_copy != true && entry.sync?.active != true && entry.sync_ticket?.filmText != nil
    }

    func sync(_ entry: SubtitleListing.Entry, adjusting offset: Int? = nil) async {
        guard busy == nil, error == nil, page == .library, canSync(entry), let ticket = entry.sync_ticket,
              listing?.tracks.contains(where: { $0.sync_ticket == ticket }) == true else { return }
        struct Submitted: Decodable { let sync: SubtitleSync }
        if let offset {
            guard session.subtitleCenter, entry.sync?.state == "review",
                  offset != 0, (-600000...600000).contains(offset) else { return }
        }
        busy = .sync(entry.id)
        saved = nil
        saveIssue = nil
        error = nil
        do {
            let response: Submitted
            if let offset {
                response = try await request("adjust", ["ticket": ticket, "confirmed": true, "offset_ms": offset])
            } else {
                response = try await request("sync", ["ticket": ticket])
            }
            if response.sync.state == "failed" { error = response.sync.summary }
        } catch {
            self.error = error.localizedDescription
        }
        busy = nil
        if error == nil && !Task.isCancelled { await refresh() }
    }

    func search() async {
        guard canSearch, busy == nil, page != .review else { return }
        struct Response: Decodable {
            let results: [SubtitleCandidate]
            let warnings: [String]?
            let sources: [String]?
        }
        let first = page == .library
        page = .results
        busy = .search
        searchWarnings = []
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
            if first {
                resetFilters()
                language = defaults?.language ?? .all
            }
            duplicate = defaults?.duplicate ?? .copy
            results = response.results
            sources = Set((response.sources ?? listing?.sources ?? []) + results.map(\.sourceID)).sorted()
            if !sources.contains(sourceFilter) { sourceFilter = "" }
            searchWarnings = response.warnings ?? []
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
            autoSync = true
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
            resetFilters()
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
            var fields: [String: any Sendable] = [
                "ticket": selected.ticket, "mode": choice == .replace ? "replace" : "copy",
                "confirmed": choice == .replace
            ]
            if selected.can_sync == true && autoSync { fields["sync"] = true }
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
        resetFilters()
        page = .library
        busy = nil
        await refresh()
    }
}
