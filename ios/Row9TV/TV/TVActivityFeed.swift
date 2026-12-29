import Foundation
import Observation

enum TVDownloadView: String, CaseIterable {
    case queue = "队列", seed = "做种", tasks = "下载历史", submissions = "提交记录"
    var history: DownloadHistory.Scope? {
        switch self {
        case .tasks: .tasks
        case .submissions: .submissions
        default: nil
        }
    }
}

struct TVActivityQuery: Hashable {
    var tab = "all"
    var term = ""
    var item: Int?
    var aliases = false

    func fields(before: Int?) -> [String: String] {
        if let item { return ["item": String(item)] }
        var fields = ["tab": tab]
        if !term.isEmpty {
            fields["q"] = term
            if aliases && (tab == "completed" || tab == "issues") { fields["queue"] = "1" }
        }
        if let before { fields["before"] = String(before) }
        return fields
    }
}

// The recent feed is also used by film details. A filtered view must never replace it.
@MainActor @Observable
final class TVActivityFeed {
    private(set) var query: TVActivityQuery?
    private(set) var page: InboxPage?
    private(set) var records: [InboxItem] = []
    private(set) var before: Int?
    private(set) var error: String?
    private(set) var pageError: String?
    private(set) var loading = false
    private(set) var appending = false
    private var ticket = 0
    private var pageCount = 0
    private var cursors = Set<Int>()

    // Late imports keep their original timestamp. The next event ID may be larger.
    private static func cursor(after page: InboxPage, seen: inout Set<Int>) -> Int? {
        guard page.more, let last = page.items.last?.revision, last > 0, seen.insert(last).inserted else { return nil }
        return last
    }

    func receive(_ result: InboxPage, for request: TVActivityQuery, next: Bool = false, keepTail: Bool = false) {
        let continuing = query == request
        let keep = continuing && keepTail && (pageCount > 1 || pageError != nil) && result.more
        let old = continuing && (next || keep) ? records : []
        var seen = Set<Int>()
        let incoming = result.items.filter { request.item == nil || $0.id == request.item }
        records = (next ? old + incoming : incoming + old).filter { seen.insert($0.id).inserted }
        if !next { page = result }
        if !keep {
            if !continuing || !next { cursors.removeAll() }
            before = Self.cursor(after: result, seen: &cursors)
            pageError = nil
            pageCount = continuing && next ? pageCount + 1 : 1
        }
        query = request
    }

    enum Load { case first, next, monitor, refreshLoaded }

    func load(_ request: TVActivityQuery, session: CompanionSession, mode: Load = .first) async {
        let next = mode == .next
        let keepTail = mode == .monitor
        guard session.hasInbox, !session.legacy, !Task.isCancelled else { return }
        if next && (loading || query != request || before == nil) { return }
        if keepTail && loading { return }
        ticket += 1
        let current = ticket
        if query != request {
            query = request
            page = nil
            records = []
            before = nil
            pageCount = 0
            cursors.removeAll()
            pageError = nil
        }
        loading = true
        appending = next
        error = nil
        defer { if current == ticket { loading = false } }
        do {
            let depth = mode == .refreshLoaded ? max(1, pageCount) : 1
            // A read/undo on another screen can finish during this request. Reissue
            // only while this is still the active query, never commit a stale badge.
            retry: while current == ticket && !Task.isCancelled && session.hasInbox {
                let revision = session.revision
                var cursor = next ? before : nil
                var replayed = Set<Int>()
                var pages = [InboxPage]()
                // A read can change an episode on a later page. Publish all refreshed
                // pages together so the selected episode never disappears mid-request.
                for _ in 0..<depth {
                    let fields = request.fields(before: cursor)
                    let result: InboxPage = try await session.api.companion("activity", query: session.activityQuery(fields))
                    guard current == ticket, !Task.isCancelled, session.hasInbox else { return }
                    guard revision == session.revision else { continue retry }
                    pages.append(result)
                    guard pages.count < depth, let last = Self.cursor(after: result, seen: &replayed) else { break }
                    cursor = last
                }
                for (index, result) in pages.enumerated() {
                    receive(result, for: request, next: next || index > 0, keepTail: keepTail)
                }
                if !next, request.item == nil, let first = pages.first { session.observe(first) }
                return
            }
        } catch {
            guard current == ticket, !Task.isCancelled, !error.isRequestCancellation else { return }
            if next { pageError = error.displayMessage }
            else { self.error = error.displayMessage }
        }
    }
}

enum TVActivityEntry: Identifiable {
    case record(InboxItem)
    case transfer(QueueTransfer)
    case history(QueueTransfer)
    case release(ReleaseAlert)
    case file(ReviewFile)

    var id: String {
        switch self {
        case .record(let item): "a:\(item.id)"
        case .transfer(let row): "q:" + row.id
        case .history(let row): "h:" + row.id
        case .release(let alert): "r:" + alert.id
        case .file(let file): "f:\(file.id)"
        }
    }

    var title: String {
        switch self {
        case .record(let item): item.title
        case .transfer(let row), .history(let row): row.title
        case .release(let alert): alert.film.title
        case .file(let file): file.filename
        }
    }

    var poster: String? {
        switch self {
        case .record(let item): item.image?.filmText ?? item.backdrop
        case .transfer(let row), .history(let row): row.task.imagePath?.filmText ?? row.info?.backdrop
        case .release(let alert): alert.film.image?.filmText ?? alert.film.art
        case .file: nil
        }
    }

    var status: String {
        switch self {
        case .record(let item): item.statusTitle
        case .transfer(let row): row.detailStatus
        case .history(let row): row.info?.stage?.filmText.map(InboxItem.label) ?? "历史记录"
        case .release(let alert): alert.subtitle
        case .file: "待识别"
        }
    }

    var unread: Bool {
        switch self {
        case .record(let item): item.unread
        case .release(let alert): alert.unread
        default: false
        }
    }

    var progress: Double? {
        switch self {
        case .record(let item): ["running", "paused", "copying"].contains(item.state) ? item.progress : nil
        case .transfer(let row): row.seeding ? nil : row.progress
        default: nil
        }
    }

    var taskID: Int? {
        switch self {
        case .record(let item): item.id
        case .transfer(let row), .history(let row): row.info?.activity.flatMap { $0 > 0 ? $0 : nil }
        default: nil
        }
    }

    var opensOnSelect: Bool {
        switch self {
        case .file: false
        case .transfer, .history: taskID != nil
        case .record, .release: true
        }
    }

    // The downloader removes a finished transfer before the inbox can report it.
    // Keep the preview on that task even when the two responses arrive separately.
    struct Selection {
        let id: String
        let activity: Int?

        func resolve(in rows: [TVActivityEntry]) -> TVActivityEntry? {
            if let current = rows.first(where: { $0.id == id }) { return current }
            guard let activity else { return nil }
            return rows.first {
                if case .record(let item) = $0 { return item.id == activity }
                return false
            }
        }
    }

    var selection: Selection {
        if case .transfer = self { return Selection(id: id, activity: taskID) }
        return Selection(id: id, activity: nil)
    }

    // Pair only by the server's task identifier. Different versions can have the same title.
    static func forReceipt(_ id: Int, transfers: [QueueTransfer], records: [InboxItem]) -> [Self] {
        if let job = transfers.first(where: { $0.info?.activity == id }) { return [.transfer(job)] }
        if let record = records.filter({ $0.id == id }).max(by: { $0.revision < $1.revision }) {
            return [.record(record)]
        }
        return []
    }
}

struct TVActivityGroup: Identifiable {
    let first: TVActivityEntry
    let members: [TVActivityEntry]
    let episodeCount: Int?
    var caption: String? {
        guard let count = episodeCount, case .record(let item) = first, let part = item.singleEpisode else { return nil }
        return filmLine(String(format: "S%02d", part.season), "\(count) 集",
                        count < members.count ? "\(members.count) 条记录" : nil)
    }
    var id: String { first.id }
    var isSeason: Bool { members.count > 1 }
    var unread: Bool { members.contains(where: \.unread) }

    func contains(_ id: String) -> Bool { members.contains { $0.id == id } }

    func acceptsDial(rowFocused: Bool, episodeFocus: String?) -> Bool {
        isSeason && (rowFocused || episodeFocus.map(contains) == true)
    }

    // Step through the displayed tasks, not the numeric range of the season.
    // Two versions of the same episode have separate histories and unread flags.
    func dialEntry(from id: String, by delta: Int) -> TVActivityEntry? {
        guard isSeason, let index = members.firstIndex(where: { $0.id == id }) else { return nil }
        let step = max(-index, min(members.count - 1 - index, delta))
        return step == 0 ? nil : members[index + step]
    }

    var previewSeries: CompanionFilm? {
        guard isSeason, case .record(let item) = first, item.state == "ready" || item.state == "indexed",
              let film = CompanionFilm(task: item), film.mediaID != nil else { return nil }
        return film
    }

    private struct Season: Hashable {
        let day: Date
        let series: String
        let number: Int
        let status: String
    }

    private static func status(_ item: InboxItem) -> String {
        // The inbox can report the same visible outcome at different processing stages.
        // Keep unrecognized states separate even when their fallback label is identical.
        switch item.state {
        case "ready", "indexed", "sorted", "complete": item.statusTitle
        default: item.state
        }
    }

    static func collect(_ entries: [TVActivityEntry], bySeason: Bool, calendar: Calendar = .current) -> [Self] {
        typealias Episode = (number: Int, index: Int)
        var seasons: [Season: (position: Int, episodes: [Episode])] = [:]
        var groups: [Self] = []
        for (index, entry) in entries.enumerated() {
            if bySeason, case .record(let item) = entry, let single = item.singleEpisode,
               let series = CompanionFilm(task: item)?.catalogID, item.state.filmText != nil,
               item.date.timeIntervalSince1970 > 0, item.date < .distantFuture {
                let key = Season(day: calendar.startOfDay(for: item.date), series: series,
                                 number: single.season, status: status(item))
                if seasons[key] != nil {
                    seasons[key]?.episodes.append((single.episode, index))
                    continue
                }
                seasons[key] = (groups.count, [(single.episode, index)])
            }
            groups.append(Self(first: entry, members: [entry], episodeCount: nil))
        }
        for batch in seasons.values where batch.episodes.count > 1 {
            // Stable sorting keeps separate tasks for the same episode in feed order.
            let members = batch.episodes.sorted { $0.number < $1.number }.map { entries[$0.index] }
            let count = Set(batch.episodes.map(\.number)).count
            let first = groups[batch.position].first
            groups[batch.position] = Self(first: first, members: members, episodeCount: count)
        }
        return groups
    }
}

// Keep only stills and titles for the last browsed season. A film can have the
// same episode number in multiple seasons, or records for files no longer owned.
struct TVActivitySeasonPreview {
    let key: String
    private let details: [String: FilmHoldings.EpisodeDetail]

    static func key(_ film: CompanionFilm) -> String { "\(film.id):\(film.seasonNumber)" }

    init(film: CompanionFilm, library: FilmHoldings) {
        key = Self.key(film)
        details = (library.episode_details ?? [:]).filter { library.episodes[$0.key]?.isEmpty == false }
    }

    func episode(for entry: TVActivityEntry) -> FilmHoldings.EpisodeDetail? {
        guard case .record(let item) = entry, let part = item.singleEpisode,
              let film = CompanionFilm(task: item), Self.key(film) == key else { return nil }
        return details[String(part.episode)]
    }
}
