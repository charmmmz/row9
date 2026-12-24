import ActivityKit
import SwiftUI

struct NoticeRoute: Identifiable, Equatable {
    let id = UUID()
    let notice: ActivityNotice?
    let ticket: DownloadTicket?
    let add: Bool
    var inboxOnly: Bool { notice == nil && ticket == nil }
}

@MainActor @Observable
final class NoticeRouter {
    static let shared = NoticeRouter()
    var pending: NoticeRoute?

    func open(_ notice: ActivityNotice, add: Bool) {
        pending = NoticeRoute(notice: notice, ticket: nil, add: add)
    }

    func openInbox() {
        pending = NoticeRoute(notice: nil, ticket: nil, add: false)
    }

    func openLive(_ url: URL) {
        guard url.scheme == "row9", url.host == "live", url.pathComponents.count == 2 else { return }
        let live = Activity<DownloadActivityAttributes>.activities.first { $0.id == url.lastPathComponent }
        pending = NoticeRoute(notice: nil, ticket: live?.attributes.ticket, add: false)
    }
}

struct NoticeDestination: View {
    let route: NoticeRoute
    let session: CompanionSession

    @Environment(\.dismiss) private var dismiss
    @State private var queue = ActivityQueue()
    @State private var jobID: String?
    @State private var record: InboxItem?
    @State private var film: CompanionFilm?
    @State private var message: String?
    @State private var loaded = false

    var body: some View {
        Group {
            if !loaded {
                CinemaLoading(route.add ? "正在加入待播" : "正在读取任务")
            } else if let jobID {
                TransferDetail(session: session, queue: queue, id: jobID) { dismiss() }
            } else if let film {
                MovieSheet(session: session, film: film, originTaskID: record?.id)
            } else if let record {
                TaskRecord(session: session, initial: record, backTitle: nil) { dismiss() }
            } else {
                ContentUnavailableView(message ?? "任务已不可用", systemImage: "tray")
            }
        }
        .alert("待播", isPresented: Binding(get: { loaded && record != nil && message != nil },
                                           set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
        .task(id: route.id) { await open() }
    }

    private func open() async {
        defer { loaded = true }
        let scope = session.api.notificationScope(deviceID: MobilePushRegistrar.stableDeviceID())
        guard let scope, scope == (route.notice?.scope ?? route.ticket?.scope) else {
            message = "请切换到收到提醒时的服务器和账号"
            return
        }
        await session.connect()
        guard session.hasInbox, !Task.isCancelled else {
            message = session.connectionError ?? "当前账号无法查看这项任务"
            return
        }
        if let ticket = route.ticket, let identity = ticket.identity, let client = ticket.client,
           session.can("下载管理"), session.activityTools {
            await queue.refresh(session)
            if queue.client != client { await queue.selectClient(client, session: session) }
            if queue.entries.contains(where: { $0.id == identity && $0.info?.client == client }) {
                jobID = identity
                return
            }
        }
        guard let id = route.notice?.task ?? route.ticket?.taskID else { return }
        do {
            let page: InboxPage = try await session.api.companion("activity", query: ["item": String(id)])
            guard let item = page.items.first, item.id == id, !Task.isCancelled else { return }
            record = item
            guard item.watchable == true, let film = CompanionFilm(task: item), session.can("我的媒体库") else {
                if route.add { message = "任务已变化，请在影片详情中确认。" }
                return
            }
            if route.add {
                guard item.revision == route.notice?.revision, session.canWatchLater else {
                    message = "待播不可用或任务已变化，请在影片详情中确认。"
                    return
                }
                message = try await addToWatchLater(film, item: item)
            }
            self.film = film
            if item.unread { _ = try? await session.mark("read", item: item) }
        } catch {
            message = error.localizedDescription
        }
    }

    private func addToWatchLater(_ film: CompanionFilm, item: InboxItem) async throws -> String? {
        let store = session.watchLater
        let holdings = try await session.api.holdings(film, season: film.seasonNumber)
        await store.reload()
        guard let target = WatchTarget(film: film, holdings: holdings),
              let request = store.snapshot?.request(target) else {
            return store.error ?? "当前版本无法加入待播。"
        }
        var episode: WatchEpisode?
        if request.needsEpisode {
            guard let code = item.episode?.uppercased().wholeMatch(of: /S(\d+)E(\d+)/),
                  let season = Int(code.1), let number = Int(code.2) else { return "请在详情页选择要加入的单集。" }
            let matches = try await store.episodes(request).filter { $0.season == season && $0.episode == number }
            guard matches.count == 1, let match = matches.first, match.canAdd else {
                return "该集无法直接加入待播，请在详情页确认。"
            }
            episode = match
        }
        try Task.checkCancellation()
        guard await store.add(request, episode: episode) != nil else {
            return store.error ?? "未能加入待播，请稍后重试。"
        }
        return nil
    }
}
