import Foundation
import Observation

enum TVDownloadView: String, CaseIterable {
    case queue = "队列", seed = "做种", tasks = "任务记录", submissions = "提交记录"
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
    private var extended = false

    func receive(_ result: InboxPage, for request: TVActivityQuery, next: Bool = false, keepTail: Bool = false) {
        let continuing = query == request
        let keep = continuing && keepTail && (extended || pageError != nil) && result.more
        let old = continuing && (next || keep) ? records : []
        var seen = Set<Int>()
        let incoming = result.items.filter { request.item == nil || $0.id == request.item }
        records = (next ? old + incoming : incoming + old).filter { seen.insert($0.id).inserted }
        if !next { page = result }
        if !keep {
            let last = result.items.last?.revision
            if result.more, let last, last > 0, !next || last != before {
                before = last
            } else {
                before = nil
            }
            pageError = nil
            extended = next
        }
        query = request
    }

    func load(_ request: TVActivityQuery, session: CompanionSession, next: Bool = false, keepTail: Bool = false) async {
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
            extended = false
            pageError = nil
        }
        loading = true
        appending = next
        error = nil
        defer { if current == ticket { loading = false } }
        do {
            let fields = request.fields(before: next ? before : nil)
            // A read/undo on another screen can finish during this request. Reissue
            // only while this is still the active query, never commit a stale badge.
            while current == ticket && !Task.isCancelled && session.hasInbox {
                let revision = session.revision
                let result: InboxPage = try await session.api.companion("activity", query: session.activityQuery(fields))
                guard current == ticket, !Task.isCancelled, session.hasInbox else { return }
                guard revision == session.revision else { continue }
                receive(result, for: request, next: next, keepTail: keepTail)
                if !next && request.item == nil { session.observe(result) }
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
        case .transfer(let row), .history(let row): row.info?.activity
        default: nil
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
