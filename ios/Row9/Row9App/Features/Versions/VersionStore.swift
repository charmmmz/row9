import Foundation
import Observation

struct VersionEntry: Identifiable {
    let id = UUID()
    let title: String
    var year: String?
    var original: String?
    var backdrop: String?
    var poster: String?
    let searchID: String
    var subject: ResourceSearchSubject?
    var upgrade: LibraryVersionTarget?
    var season: Int? { subject?.season }
    var episode: Int? { subject?.episode }

    var validID: Bool { searchID.wholeMatch(of: /[a-zA-Z0-9_-]{1,128}/) != nil }
}

struct ResourceSearchSubject: Hashable {
    let type: String
    let mediaID: String
    let season: Int?
    var episode: Int?
}

// The server only writes history after completion. Keep the receipt with the
// authenticated session so leaving a film doesn't lose an in-flight search.
@MainActor @Observable
final class ResourceSearches {
    private(set) var submitted: [VersionEntry] = []
    private(set) var submitting: Set<ResourceSearchSubject> = []

    func entry(for subject: ResourceSearchSubject) -> VersionEntry? {
        submitted.first { $0.subject == subject }
    }

    func register(_ entry: VersionEntry) {
        guard entry.validID else { return }
        submitted.removeAll { $0.searchID == entry.searchID }
        submitted.insert(entry, at: 0)
    }

    func submit(_ subject: ResourceSearchSubject, film: CompanionFilm, backdrop: String?,
                api: NastoolAPIClient) async throws {
        guard entry(for: subject) == nil, submitting.insert(subject).inserted else { return }
        defer { submitting.remove(subject) }
        struct Start: Decodable { let search_id: String }
        var fields: [String: any Sendable] = ["title": film.title, "type": subject.type, "id": subject.mediaID]
        if let season = subject.season { fields["season"] = season }
        if let episode = subject.episode { fields["episode"] = episode }
        let started: Start = try await api.companion("searches", body: fields)
        let receipt = VersionEntry(title: film.title, year: film.released, original: film.original_title,
                                   backdrop: backdrop, poster: film.image, searchID: started.search_id,
                                   subject: subject)
        guard receipt.validID else { throw NastoolAPIError.invalidResponse }
        register(receipt)
    }

    func finish(_ entry: VersionEntry) {
        // A repeat can reuse the search ID while an older GET is still returning.
        submitted.removeAll { $0.id == entry.id }
    }

    // Keep local artwork and season information for known receipts. Only retire
    // entries present before the request, after the saved history is refreshed.
    func synchronize(api: NastoolAPIClient) async throws -> [VersionEntry] {
        struct Tasks: Decodable {
            struct Row: Decodable { let search_id, title: String }
            let items: [Row]
        }
        let previous = submitted
        let tasks: Tasks = try await api.companion("search-tasks")
        try Task.checkCancellation()
        let running = Set(tasks.items.map(\.search_id))
        for task in tasks.items.reversed() where !submitted.contains(where: { $0.searchID == task.search_id }) {
            register(VersionEntry(title: task.title, searchID: task.search_id))
        }
        return previous.filter { !running.contains($0.searchID) }
    }

    // Older servers can only report the state of a known search.
    func completed(api: NastoolAPIClient) async -> [VersionEntry] {
        struct Status: Decodable { let running: Bool }
        var finished: [VersionEntry] = []
        for entry in submitted {
            if Task.isCancelled { break }
            let status: Status? = try? await api.companion("searches/" + entry.searchID)
            if status?.running == false { finished.append(entry) }
        }
        return finished
    }
}

private struct ReleasePage: Decodable {
    let running: Bool
    let failed: Bool?
    let stopped, expired: Bool?
    let items: [ReleaseOption]
    let backdrop, title: String?
}

@MainActor @Observable
final class VersionStore: Identifiable {
    enum Page: String {
        case list = "选择版本"
        case compare = "版本比较"
        case score = "推荐分"
        case confirm = "确认下载"
    }
    enum Sort: String, CaseIterable {
        case score = "推荐优先"
        case seeds = "做种最多"
        case small = "体积最小"
        case large = "体积最大"
        case original = "原始顺序"
    }
    let entry: VersionEntry
    let session: CompanionSession
    private(set) var releases: [ReleaseOption] = []
    private(set) var selected: [ReleaseOption] = []
    private(set) var current: ReleaseOption? {
        didSet {
            if oldValue?.target != current?.target {
                library = nil
                fileIndex = 0
                shelfNote = ""
            }
        }
    }
    private(set) var page = Page.list
    private(set) var plan: DownloadPlan?
    #if os(iOS)
    var sheet: VersionSheet?
    #endif
    private(set) var loading = false
    private(set) var failure: String?
    private(set) var canRetryLoad = false
    private(set) var emptyTitle: String?
    private(set) var preferences = ScorePreferences()
    private(set) var saving = false
    private(set) var preferencesReady = false
    private(set) var preferenceError: String?
    private var library: FilmHoldings?
    private(set) var shelfNote = ""
    private(set) var backdrop: String?
    private(set) var title: String
    private var scoreFrom = Page.list
    private var confirmFrom = Page.list
    private var beforeScore: ReleaseOption?
    var fileIndex = 0
    var differences = false
    var order = Sort.score
    var filter = ""
    var listPosition: Int?

    init(session: CompanionSession, entry: VersionEntry) {
        self.session = session
        self.entry = entry
        title = entry.title
        backdrop = entry.backdrop
    }

    var target: ReleaseTarget? { current?.target }
    var versions: [FilmHoldings.Version] { target?.versions(in: library) ?? [] }
    var file: FilmHoldings.Version? { versions.indices.contains(fileIndex) ? versions[fileIndex] : nil }
    var shelf: VersionSpecs? { file.map { VersionSpecs($0, server: library?.server) } }
    var scoreFromList: Bool { page == .score && scoreFrom == .list }
    var canCompare: Bool { !selected.isEmpty }
    var baselineReady: Bool {
        entry.upgrade == nil || (library?.local == true && library?.complete == true && file != nil)
    }
    var canPick: Bool { page == .compare || (page == .score && !scoreFromList) }
    var stage: String { page == .confirm && plan?.step != .preview ? "下载任务" : page.rawValue }

    func score(_ x: ReleaseOption) -> RecommendationScore {
        RecommendationScore(x, weight: preferences.weight)
    }

    var ordered: [ReleaseOption] {
        let term = filter.trimmingCharacters(in: .whitespaces)
        let rows =
            term.isEmpty
            ? releases
            : releases.filter {
                [$0.name, $0.media, $0.group, $0.target.episode, $0.specs[.site], $0.title].contains {
                    $0.localizedCaseInsensitiveContains(term)
                }
            }
        switch order {
        case .original: return rows
        case .small, .large:
            let ascending = order == .small
            return rows.sorted { lhs, rhs in
                guard let a = lhs.bytes, a > 0 else { return false }
                guard let b = rhs.bytes, b > 0 else { return true }
                return ascending ? a < b : a > b
            }
        case .seeds: return rows.sorted { ($0.seeds ?? -1) > ($1.seeds ?? -1) }
        case .score:
            return rows.map { ($0, $0.recommendationOrder(weight: preferences.weight)) }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
    }

    func toggle(_ x: ReleaseOption) {
        if let index = selected.firstIndex(where: { $0.id == x.id }) {
            selected.remove(at: index)
            if current?.id == x.id { current = selected.first }
        } else {
            if selected.first?.target != x.target { selected.removeAll() }
            if selected.count == 2 { selected.removeFirst() }
            selected.append(x)
            current = x
        }
    }

    func compare() {
        guard let first = selected.first else { return }
        if !selected.contains(where: { $0.id == current?.id }) { current = first }
        page = .compare
    }

    func pageToList() {
        if canPick { page = .list }
    }

    func pick(_ x: ReleaseOption) {
        guard canPick, selected.contains(where: { $0.id == x.id }) else { return }
        current = x
    }

    func showScore(_ x: ReleaseOption) {
        scoreFrom = page
        beforeScore = current
        current = x
        page = .score
    }

    func confirm(_ option: ReleaseOption) {
        guard entry.validID, page != .confirm, session.can("下载管理") else { return }
        if let upgrade = entry.upgrade {
            guard page != .list, baselineReady, upgrade.accepts(option.target) else { return }
        }
        confirmFrom = page
        if page == .list { beforeScore = current }
        current = option
        plan = DownloadPlan(session: session, searchID: entry.searchID, option: option)
        page = .confirm
    }

    func back() {
        switch page {
        case .list: return
        case .compare:
            page = .list
            return
        case .score: page = scoreFrom
        case .confirm:
            guard plan?.busy != true else { return }
            page = confirmFrom
            plan = nil
        }
        if page == .list { current = selected.first { $0.id == beforeScore?.id } ?? selected.first }
    }

    func load() async {
        guard !loading, releases.isEmpty else { return }
        loading = true
        failure = nil
        canRetryLoad = false
        emptyTitle = nil
        defer { loading = false }
        do {
            guard entry.validID else {
                failure = "搜索记录无效，请重新搜索。"
                return
            }
            for _ in 0..<120 {
                let result: ReleasePage = try await session.api.companion("searches/" + entry.searchID)
                try Task.checkCancellation()
                if result.running {
                    try await Task.sleep(for: .seconds(1.4))
                    continue
                }
                session.resourceSearches.finish(entry)
                if let upgrade = entry.upgrade {
                    releases = result.items.filter { $0.available != false && upgrade.accepts($0.target) }
                } else {
                    releases = result.items
                }
                if entry.subject == nil { title = result.title?.filmText ?? entry.title }
                if backdrop == nil { backdrop = result.backdrop?.filmText }
                if result.stopped == true { failure = "搜索已停止。" }
                else if result.expired == true { failure = "搜索记录已失效，请重新搜索。" }
                else if releases.isEmpty {
                    if result.failed == true {
                        failure = "搜索未完成"
                        canRetryLoad = true
                    } else {
                        emptyTitle = entry.upgrade?.kind == "TV" ? "未找到本集的单集资源" : "未找到资源"
                    }
                } else if entry.upgrade != nil {
                    selected = Array(ordered.prefix(2))
                    current = selected.first
                    compare()
                }
                return
            }
            canRetryLoad = true
            #if os(tvOS)
            failure = "仍在搜索"
            #else
            failure = "仍在搜索，可稍后从搜索历史查看。"
            #endif
        } catch {
            if !Task.isCancelled {
                failure = error.localizedDescription
                canRetryLoad = true
            }
        }
    }

    func refreshLibrary(ifNeeded: Bool = false) async {
        guard let target, !ifNeeded || library == nil else { return }
        library = nil
        fileIndex = 0
        guard session.can("我的媒体库") else {
            shelfNote = "无片库权限"
            return
        }
        guard let lookup = target.lookup else {
            shelfNote = target.kind == "TV" ? "仅支持单集对照" : "无法匹配馆藏"
            return
        }
        shelfNote = "核对中…"
        do {
            var query = ["season": String(lookup.season)]
            query["item"] = entry.upgrade?.item
            let result: FilmHoldings = try await session.api.companion(
                "films/\(target.kind)/\(target.mediaID)/library", query: query)
            guard self.target == target, !Task.isCancelled else { return }
            library = result
            if let upgrade = entry.upgrade {
                fileIndex = versions.firstIndex(where: upgrade.matches) ?? -1
            }
            if entry.upgrade != nil && file == nil {
                shelfNote = "所选版本已变化，请返回影片详情重新选择"
            } else if !result.local {
                shelfNote = "未入库"
            } else if !result.complete {
                shelfNote = "馆藏信息不全"
            } else if file == nil {
                shelfNote = target.kind == "TV" ? "本集未入库" : "未找到版本"
            } else {
                shelfNote = ""
            }
        } catch {
            if !Task.isCancelled && self.target == target { shelfNote = "馆藏读取失败" }
        }
    }

    func updatePreferences(weight: Int? = nil, profile: PlaybackProfile? = nil) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        var body: [String: any Sendable]?
        if let weight { body = ["weight": weight] }
        if let p = profile {
            let values: [String: any Sendable] = [
                "device": p.device, "player": p.player, "dv": p.dv, "truehd": p.truehd, "dtsx": p.dtsx,
            ]
            body = ["profile": values]
        }
        do {
            let saved: ScorePreferences = try await session.api.companion("resource-preferences", body: body)
            preferences = saved
            preferencesReady = true
            preferenceError = nil
        } catch {
            preferenceError = body == nil ? "暂时使用默认评分，点此重试" : "未保存，仍使用原偏好"
        }
    }
}
