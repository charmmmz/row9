import Foundation
import Observation

enum SubtitleSection: String, CaseIterable {
    case issues, all, tasks

    var label: String {
        switch self {
        case .issues: "待处理"
        case .all: "全部字幕"
        case .tasks: "任务记录"
        }
    }

    var filters: [(String, String)] {
        switch self {
        case .issues: [("missing", "缺少中文"), ("review", "待核对"), ("failed", "校准失败")]
        case .all: [("external", "外挂"), ("internal", "内嵌"), ("copy", "校时版")]
        case .tasks: [("active", "进行中"), ("review", "待核对"), ("failed", "失败"), ("done", "已完成")]
        }
    }
}

enum SubtitleBatch: String, Identifiable {
    case fill, sync, retry, duplicates, stop
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fill: "补全中文"
        case .sync: "校准"
        case .retry: "重试"
        case .duplicates: "检查重复"
        case .stop: "停止"
        }
    }
}

struct SubtitleInventory: Decodable, Sendable {
    struct Entry: Decodable, Identifiable, Sendable {
        let id, state: String
        let version: FilmHoldings.Version
        let track: FilmHoldings.Version.Subtitle?
        let season, episode: Int
        let writable: Bool
        let time: Double?
        let stop: String?
        let offset_ms: Int?

        var label: String {
            switch state {
            case "missing": "缺少中文"
            case "failed": "校准失败"
            case "review": "待核对"
            case "queued": "排队中"
            case "running": "校准中"
            case "stopping": "停止中"
            case "stopped": "已停止"
            case "synced":
                if let offset_ms, offset_ms != 0 {
                    "已校准 · \(offset_ms > 0 ? "延后" : "提前") \(abs(Double(offset_ms)) / 1000) 秒"
                } else {
                    "已校准"
                }
            case "aligned": "已对齐"
            case "ready": "未校准"
            case "saved": "已下载"
            case "copy": "校时版"
            case "external": "外挂字幕"
            case "internal": "内嵌字幕"
            default: "尚未探测"
            }
        }

        var episodeName: String? {
            episode > 0 ? String(format: "S%02dE%02d", season, episode) : nil
        }
        var subtitleName: String {
            guard let track else { return state == "missing" ? "无字幕" : "暂无信息" }
            return filmLine(track.name == track.file ? "语言未知" : track.name, track.codec,
                            track.external ? track.source?.filmText.map(SubtitleCandidate.providerName) ?? "本地" : "内嵌")
        }
        func accepts(_ operation: SubtitleBatch, engine: Bool) -> Bool {
            guard writable, state != "saved" else { return false }
            if operation == .stop { return stop != nil && ["queued", "running"].contains(state) }
            if operation == .fill { return state == "missing" }
            guard state != "missing", track?.external == true else { return false }
            if operation == .duplicates { return true }
            return engine && (operation == .retry ? state == "failed" : ["ready", "review", "failed", "stopped"].contains(state))
        }
    }
    struct Group: Decodable, Identifiable, Sendable {
        let id: String
        let film: CompanionFilm
        let entries, others: [Entry]
    }
    let items: [Group]
    let page, pages, total, issues, checked, expected, skipped: Int
    let counts: [String: Int]
    let languages, formats, sources: [String]
    let warning: String
    let scanning, active, engine: Bool
    let indexed, updating: Bool?

    var refreshing: Bool { scanning || updating == true }
    var scanLabel: String {
        let label = indexed == false ? "正在建立字幕索引" : "正在核对片库"
        return expected > 0 ? "\(label) \(checked) / \(expected)" : label
    }
}

struct SubtitleSelection: Identifiable {
    let film: CompanionFilm
    let entry: SubtitleInventory.Entry
    let target: SubtitleTarget
    var id: String { entry.id }

    init?(_ film: CompanionFilm, _ entry: SubtitleInventory.Entry) {
        guard let target = SubtitleTarget(film: film, file: entry.version, season: entry.season,
                                          episode: entry.episode) else { return nil }
        self.film = film
        self.entry = entry
        self.target = target
    }

    func fields(_ operation: SubtitleBatch, source: String, auto: Bool) -> [String: any Sendable] {
        var body = target.fields
        body["task"] = operation.rawValue
        body["selection"] = operation == .stop ? entry.stop : id
        body["source"] = source
        body["auto"] = auto
        body["confirmed"] = true
        return body
    }
}

struct SubtitleQuery: Equatable {
    var section = SubtitleSection.issues
    var filter = ""
    var text = ""
    var type = ""
    var source = ""
    var language = ""
    var format = ""
    var page = 1

    var parameters: [String: String] {
        ["tab": section.rawValue, "filter": filter, "q": String(text.prefix(120)), "page": String(page),
         "type": type, "source": source, "language": language, "format": format]
    }

    var hasFilters: Bool { !type.isEmpty || !source.isEmpty || !language.isEmpty || !format.isEmpty }
}

@MainActor @Observable
final class SubtitleCenterStore {
    let session: CompanionSession
    var query = SubtitleQuery()
    var selected: SubtitleSelection?
    var writing = false
    var bulk = false
    var source = ""
    var auto = true
    var stopped = false
    private(set) var picks: [String: SubtitleSelection] = [:]
    private(set) var result: SubtitleInventory?
    private(set) var error: String?
    private(set) var loading = false
    private(set) var progress: String?
    var report: String?
    private var requestID = 0
    private var loaded: SubtitleQuery?
    var engine: Bool { result?.engine == true }
    var locked: Bool { writing || progress != nil }
    var canWrite: Bool { session.subtitleCenter && session.can("下载管理") }
    var operations: [SubtitleBatch] {
        switch query.section {
        case .issues: [.fill, .sync]
        case .tasks: [.retry]
        case .all: [.fill, .sync, .duplicates]
        }
    }

    init(session: CompanionSession) { self.session = session }

    func candidates(_ group: SubtitleInventory.Group) -> [SubtitleSelection] {
        group.entries.compactMap { row in
            guard operations.contains(where: { row.accepts($0, engine: engine) }) else { return nil }
            return SubtitleSelection(group.film, row)
        }
    }

    var visible: [SubtitleSelection] { result?.items.flatMap(candidates) ?? [] }

    func toggle(_ items: [SubtitleSelection]) {
        guard canWrite, !locked else { return }
        let remove = items.allSatisfy { picks[$0.id] != nil }
        for item in items { picks[item.id] = remove ? nil : item }
    }

    func chosen(_ op: SubtitleBatch) -> [SubtitleSelection] {
        var seen = Set<String>()
        return picks.values.filter { item in
            item.entry.accepts(op, engine: engine) && (op != .duplicates || seen.insert(item.target.key).inserted)
        }.sorted { $0.id < $1.id }
    }

    func changeBatch() {
        bulk.toggle()
        selected = nil
        picks.removeAll()
    }

    func change(_ previous: SubtitleQuery) {
        var old = previous
        old.page = query.page
        if old != query {
            picks.removeAll()
            query.page = 1
        }
        if old.section != query.section {
            query = SubtitleQuery(section: query.section, text: query.text)
            bulk = false
        }
        if !writing { selected = nil }
        if loaded != query { result = nil }
    }

    enum Refresh {
        case cached, changes, rebuild
    }

    func load(_ refresh: Refresh = .cached) async {
        guard session.subtitleCenter, !Task.isCancelled else { return }
        let current = query
        requestID += 1
        let id = requestID
        loading = true
        error = nil
        defer { if id == requestID { loading = false } }
        var params = current.parameters
        switch refresh {
        case .cached: break
        case .changes: params["refresh"] = "changes"
        case .rebuild: params["refresh"] = "1"
        }
        do {
            let value: SubtitleInventory = try await session.api.companion("library/subtitle-center", query: params)
            guard current == query, id == requestID, !Task.isCancelled, session.subtitleCenter else { return }
            result = value
            loaded = current
            error = value.warning.filmText
        } catch {
            if current == query, id == requestID, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func loadQuery() async {
        if !query.text.isEmpty {
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
        }
        await load()
    }

    var pollInterval: Int? {
        guard let result, loaded == query, error == nil else { return nil }
        if result.refreshing { return 2 }
        if result.active { return 5 }
        return query.section == .tasks ? 15 : 30
    }

    func follow() async {
        while !Task.isCancelled, session.subtitleCenter, let seconds = pollInterval {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            if !loading && !Task.isCancelled { await load() }
        }
    }

    func run(_ op: SubtitleBatch, _ items: [SubtitleSelection]) async {
        guard !locked, canWrite, !items.isEmpty else { return }
        struct Response: Decodable {
            let duplicates: [[String]]?
            let skipped: String?
            let sync: SubtitleSync?
        }
        stopped = false
        report = nil
        var notes: [String] = []
        var success = 0
        for (index, item) in items.enumerated() {
            guard !stopped, !Task.isCancelled, canWrite else { break }
            guard item.entry.accepts(op, engine: engine) else { continue }
            progress = "\(op.label) \(index + 1) / \(items.count)"
            let name = filmLine(item.film.title, item.target.episodeLabel, item.entry.version.file)
            do {
                let response: Response = try await session.api.companion("library/subtitles/batch",
                    body: item.fields(op, source: source, auto: engine && auto))
                if let reason = response.skipped { notes.append(filmLine(name, reason)) }
                else {
                    success += 1
                    if response.sync?.state == "failed" { notes.append(filmLine(name, "已保存，未能启动校准")) }
                    for copies in response.duplicates ?? [] {
                        notes.append(filmLine(name, "内容相同", copies.joined(separator: "、")))
                    }
                }
            } catch { notes.append(filmLine(name, error.localizedDescription)) }
        }
        let verb = op == .duplicates ? "已检查" : op == .fill ? "已补全" : op == .stop ? "已请求停止" : "已提交校准"
        var summary = "\(verb) \(success) 项"
        if stopped { summary += "，已停止后续处理" }
        else if op == .duplicates && notes.isEmpty { summary += "，未发现重复" }
        report = ([summary] + notes).joined(separator: "\n")
        progress = nil
        picks.removeAll()
        bulk = false
        await load()
    }
}
