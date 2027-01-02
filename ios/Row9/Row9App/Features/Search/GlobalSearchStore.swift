import CryptoKit
import Foundation
import Observation

enum SearchSource: String, CaseIterable {
    case library = "片库"
    case online = "在线"
    case activity = "动态"

    var heading: String {
        switch self {
        case .library: "我的片库"
        case .online: "探索更多"
        case .activity: "动态"
        }
    }

    var previewCount: Int {
        switch self {
        case .library: 3
        case .online: 4
        case .activity: 2
        }
    }
}

enum SearchHit: Identifiable {
    enum ID: Hashable {
        case film(String)
        case task(Int)
    }
    case film(CompanionFilm)
    case task(InboxItem)

    var id: ID {
        switch self {
        case .film(let film): .film(film.id)
        case .task(let item): .task(item.id)
        }
    }

    var mediaType: String? {
        switch self {
        case .film(let film): film.type
        case .task(let item): item.type
        }
    }
}

@MainActor @Observable
final class GlobalSearchStore {
    struct Request: Equatable {
        let term: String
        let sources: [SearchSource]
        let unified: Bool
        let scope: SearchSource?
        let provider: FilmSearchProvider

        var visible: [SearchSource] {
            if let scope, sources.contains(scope) { return [scope] }
            return [.library, .activity, .online].filter(sources.contains)
        }
    }

    struct Group {
        var hits: [SearchHit] = []
        var cursor: Int?
        var pages = 0
        var notice: String?
        var error: String?
        var failedAppend = false
        var loading: CinemaListLoad?
        var requestID = UUID()
    }

    var feedback: [SearchFeedback] {
        guard !pending else { return [] }
        return SearchFeedback.grouped(request.visible) { source in
            guard let group = groups[source], group.loading == nil else { return (nil, nil) }
            return (group.error, group.notice)
        }
    }

    let session: CompanionSession
    private let defaults: UserDefaults
    private let historyKey: String
    private(set) var recent: [String]
    var text = ""
    var scope: SearchSource?
    var provider: FilmSearchProvider = .tmdb {
        didSet {
            if provider != oldValue { groups.removeValue(forKey: .online) }
        }
    }
    var mediaType = ""
    private(set) var groups: [SearchSource: Group] = [:]
    private var loaded: Request?

    init(session: CompanionSession, username: String, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
        let identity = session.api.baseURL.absoluteString + "\u{0}" + username
        let key = "row9.search.recent." + Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
        historyKey = key
        recent = defaults.stringArray(forKey: key) ?? []
    }

    var sources: [SearchSource] {
        SearchSource.allCases.filter { source in
            switch source {
            case .library: session.unifiedSearch && session.can("我的媒体库")
            case .online: session.can("资源搜索")
            case .activity: session.hasInbox
            }
        }
    }

    var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var prompt: String {
        switch scope ?? (sources.count == 1 ? sources.first : nil) {
        case .activity: "搜索动态"
        case .library: "搜索片库"
        case .online: "搜索在线影片或剧集"
        case nil: session.hasInbox ? "搜索影片、剧集或动态" : "搜索电影或剧集"
        }
    }

    var request: Request {
        Request(term: term, sources: sources, unified: session.unifiedSearch, scope: scope, provider: provider)
    }

    func remember() {
        let word = term
        guard !word.isEmpty, word.count <= 120 else { return }
        recent.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
        recent.insert(word, at: 0)
        recent = Array(recent.prefix(10))
        defaults.set(recent, forKey: historyKey)
    }

    func removeRecent(_ word: String) {
        recent.removeAll { $0 == word }
        defaults.set(recent, forKey: historyKey)
    }

    func clearRecent() {
        recent = []
        defaults.removeObject(forKey: historyKey)
    }

    func reset() {
        text = ""
        mediaType = ""
        scope = nil
        groups = [:]
        loaded = nil
    }

    func filtered(_ source: SearchSource) -> [SearchHit] {
        guard sources.contains(source) else { return [] }
        let owned = source == .online && scope == nil && sources.contains(.library)
            ? Set(groups[.library]?.hits.map(\.id) ?? []) : []
        return (groups[source]?.hits ?? []).filter {
            !owned.contains($0.id) && (mediaType.isEmpty || $0.mediaType == mediaType)
        }
    }

    var pending: Bool {
        loaded?.term != term || loaded?.sources != sources || loaded?.unified != session.unifiedSearch
    }

    // Keep a completed group's pages when switching between scopes for the same query.
    func search() async {
        let key = request
        if key.term.isEmpty {
            groups = [:]
            loaded = nil
            return
        }
        if pending {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard key == request, !Task.isCancelled else { return }
            loaded = key
            groups = [:]
        }
        await refresh(onlyMissing: true)
    }

    func refresh(onlyMissing: Bool = false, pulled: Bool = false, retrying issue: SearchFeedback? = nil) async {
        guard !term.isEmpty, !pending else { return }
        let key = request
        let needed = key.visible.filter { source in
            if let issue {
                return issue.retryable && issue.sources.contains(source) && groups[source]?.error == issue.message
            }
            return !onlyMissing || (groups[source]?.pages ?? 0) == 0
        }
        async let local: Void = loadIfNeeded(.library, in: needed, for: key, pulled: pulled, retrying: issue != nil)
        async let online: Void = loadIfNeeded(.online, in: needed, for: key, pulled: pulled, retrying: issue != nil)
        async let activity: Void = loadIfNeeded(.activity, in: needed, for: key, pulled: pulled, retrying: issue != nil)
        _ = await (local, online, activity)
    }

    private func loadIfNeeded(_ source: SearchSource, in needed: [SearchSource], for key: Request,
                              pulled: Bool, retrying: Bool) async {
        guard key == request, needed.contains(source) else { return }
        await load(source, more: retrying && groups[source]?.failedAppend == true, pulled: pulled, retrying: retrying)
    }

    func load(_ source: SearchSource, more: Bool = false, pulled: Bool = false, retrying: Bool = false) async {
        let key = request
        guard !key.term.isEmpty, !pending, key.visible.contains(source), !Task.isCancelled else { return }
        var previous = groups[source] ?? Group()
        if retrying && previous.loading != nil { return }
        if more && (previous.loading != nil || previous.cursor == nil) { return }
        let id = UUID()
        previous.requestID = id
        previous.error = nil
        previous.loading = CinemaListLoad(next: more, refreshing: pulled || (!retrying && previous.pages > 0))
        groups[source] = previous
        defer {
            if groups[source]?.requestID == id { groups[source]?.loading = nil }
        }
        var updated = more ? previous : Group()
        var seen = Set(updated.hits.map(\.id))
        do {
            // A refresh replays the visible pages, including the inbox's revision cursors.
            for _ in 0..<(more ? 1 : max(1, previous.pages)) {
                let hits: [SearchHit]
                switch source {
                case .activity:
                    var fields = ["tab": "all", "q": key.term]
                    if let cursor = updated.cursor { fields["before"] = String(cursor) }
                    let page: InboxPage = try await session.api.companion("activity", query: fields)
                    hits = page.items.map(SearchHit.task)
                    updated.notice = page.searchNotice
                    updated.cursor = page.more ? page.items.last?.revision : nil
                case .library, .online:
                    let index = updated.cursor ?? 1
                    let page = try await session.filmPage(key.term, library: source == .library, page: index,
                                                          provider: key.provider)
                    hits = page.items.map(SearchHit.film)
                    updated.notice = page.notice
                    updated.cursor = (page.more ?? (index < (page.pages ?? 1))) ? index + 1 : nil
                }
                guard !Task.isCancelled, key == request, groups[source]?.requestID == id else { return }
                updated.hits.append(contentsOf: hits.filter { seen.insert($0.id).inserted })
                updated.pages += 1
                if updated.cursor == nil { break }
            }
            updated.loading = nil
            updated.failedAppend = false
            groups[source] = updated
        } catch {
            guard !Task.isCancelled, key == request, groups[source]?.requestID == id else { return }
            if !error.isRequestCancellation { groups[source]?.error = error.listMessage }
            groups[source]?.failedAppend = more
        }
    }
}

struct SearchFeedback: Identifiable {
    var sources: [SearchSource]
    let message: String
    let retryable: Bool
    var id: [SearchSource] { sources }

    func label(visibleCount: Int) -> String {
        if sources.count == visibleCount { return message }
        return filmLine(sources.map(\.rawValue).joined(separator: "、"), message)
    }

    static func grouped(
        _ sources: [SearchSource], status: (SearchSource) -> (error: String?, notice: String?)
    ) -> [Self] {
        var result: [Self] = []
        for source in sources {
            let state = status(source)
            guard let message = state.error ?? state.notice else { continue }
            let retryable = state.error != nil
            if let match = result.firstIndex(where: { $0.message == message && $0.retryable == retryable }) {
                result[match].sources.append(source)
            } else {
                result.append(Self(sources: [source], message: message, retryable: retryable))
            }
        }
        return result
    }
}
