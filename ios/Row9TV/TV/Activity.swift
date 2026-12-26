import SwiftUI

@MainActor @Observable
final class TVActivityStore {
    let queue = ActivityQueue()
    private(set) var records: [InboxItem] = []
    private(set) var message: String?
    private(set) var loaded = false
    private var request = UUID()

    var progress: Double {
        var bytes = 0.0, total = 0.0
        for row in queue.entries {
            guard let size = row.info?.size, size > 0, let progress = row.progress else { continue }
            total += Double(size)
            bytes += Double(size) * progress / 100
        }
        return total > 0 ? bytes / total : 0
    }

    func refresh(_ session: CompanionSession) async {
        guard session.hasInbox else { return }
        let ticket = UUID()
        request = ticket
        async let update: Void = updateQueue(session)
        do {
            let result: InboxPage = try await session.api.companion("activity", query: ["tab": "all"])
            if !Task.isCancelled, ticket == request {
                records = result.items
                message = result.searchNotice
                loaded = true
            }
        } catch {
            if !Task.isCancelled, ticket == request { message = error.displayMessage }
        }
        await update
    }

    private func updateQueue(_ session: CompanionSession) async {
        if session.can("下载管理") { await queue.refresh(session) }
    }

    func monitor(_ session: CompanionSession) async {
        while !Task.isCancelled {
            await refresh(session)
            do { try await Task.sleep(for: .seconds(queue.entries.isEmpty ? 25 : 5)) }
            catch { return }
        }
    }

    func task(for film: CompanionFilm, season: Int, episode: Int?) -> InboxItem? {
        guard let id = film.mediaID else { return nil }
        return records.first { item in
            guard let match = CompanionFilm(task: item), match.type == film.type, match.mediaID == id else { return false }
            if !film.isTV { return true }
            guard let single = item.singleEpisode, let episode else { return false }
            return single.season == season && single.episode == episode
        }
    }
}

extension InboxItem {
    var singleEpisode: (season: Int, episode: Int)? {
        guard type == "TV", let match = episode?.uppercased().wholeMatch(of: /S([0-9]{1,3})\s*E([0-9]{1,4})/),
              let s = Int(match.1), s > 0, let e = Int(match.2), e > 0 else { return nil }
        return (s, e)
    }
}

struct TVActivity: View {
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(TVActivityStore.self) private var activity
    @FocusState private var focus: String?
    @State private var selected: String?
    @State private var tracking: Int?
    private var queue: ActivityQueue { activity.queue }
    private var records: [InboxItem] {
        let live = Set(queue.entries.compactMap { $0.info?.activity })
        return activity.records.filter { !live.contains($0.id) }
    }
    private var allIDs: [String] {
        queue.entries.map { "q:" + $0.id } + records.map { "a:\($0.id)" }
    }
    private var selection: String? {
        // A receipt may precede its queue row. Never show controls for a different task while waiting.
        if let id = tracking ?? nav.taskID {
            if let row = queue.entries.first(where: { $0.info?.activity == id }) { return "q:" + row.id }
            return records.contains(where: { $0.id == id }) ? "a:\(id)" : nil
        }
        if let selected { return allIDs.contains(selected) ? selected : nil }
        return allIDs.first
    }

    private func select(_ id: String) {
        selected = id
        tracking = queue.entries.first { "q:" + $0.id == id }?.info?.activity
            ?? records.first { "a:\($0.id)" == id }?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 32) {
                TVHeading(title: "下载与入库", note: queue.totalSpeed > 0 ? QueueTransfer.speed(queue.totalSpeed) : nil)
                if queue.clients.count > 1 {
                    Menu(queue.clients.first { $0.id == queue.client }?.label ?? "下载器") {
                        ForEach(queue.clients) { client in
                            Button(client.label) { Task { await queue.selectClient(client.id, session: session) } }
                        }
                    }
                }
                Button("刷新", systemImage: "arrow.clockwise") {
                    Task { await activity.refresh(session) }
                }.buttonStyle(TVButton())
            }
            if let error = queue.error ?? activity.message {
                Text(error).foregroundStyle(Cinema.accent)
            }
            if allIDs.isEmpty {
                if queue.error == nil && activity.message == nil {
                    if tracking != nil { TVMessage(text: "正在等待这条任务的状态更新") }
                    else if activity.loaded && !queue.fetching { TVMessage(text: "还没有下载任务或入库记录") }
                    else { CinemaLoading("正在读取下载任务") }
                }
            } else {
                HStack(alignment: .top, spacing: 62) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(queue.entries) { row in
                                entry("q:" + row.id, row.title, row.detailStatus, row.progress)
                            }
                            if !records.isEmpty {
                                Text("最近动态").font(Cinema.heading(34)).padding(.vertical, 12)
                                ForEach(records) { record in
                                    entry("a:\(record.id)", record.title, record.statusTitle, record.progress)
                                }
                            }
                        }.padding(14)
                    }.frame(width: 755).focusSection()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if let row = queue.entries.first(where: { "q:" + $0.id == selection }) {
                                transfer(row)
                            } else if let record = records.first(where: { "a:\($0.id)" == selection }) {
                                event(record)
                            } else {
                                TVMessage(text: "暂未找到这条任务，请刷新或选择其他任务。") {
                                    Task { await activity.refresh(session) }
                                }
                            }
                        }.padding(12)
                    }.focusSection()
                }
            }
        }
        .onChange(of: focus) { if let focus, nav.taskID == nil { select(focus) } }
        .onChange(of: selection) { previous, next in
            if previous == nil, let next, tracking != nil { focus = next }
        }
        .task(id: nav.taskID) {
            guard let id = nav.taskID else { return }
            tracking = id
            await activity.refresh(session)
            guard !Task.isCancelled else { return }
            focus = selection
            nav.taskID = nil
        }
    }

    private func entry(_ id: String, _ title: String, _ status: String, _ progress: Double?) -> some View {
        Button { select(id) } label: {
            VStack(alignment: .leading, spacing: 13) {
                Text(title).font(.system(size: 32, weight: .semibold)).lineLimit(1)
                HStack {
                    Text(status).foregroundStyle(Cinema.quiet)
                    Spacer()
                    if let progress { Text("\(progress, specifier: "%.1f")%").monospacedDigit() }
                }
                if let progress { ProgressView(value: progress, total: 100) }
            }.padding(26)
        }
        .buttonStyle(TVButton(selected: selection == id, tile: true)).focused($focus, equals: id)
    }

    @ViewBuilder private func transfer(_ row: QueueTransfer) -> some View {
        TVCover(title: row.title, path: row.info?.backdrop ?? row.task.imagePath, note: row.queueLabel,
                formats: row.advertisedFormats(record: nil), height: 340)
        Text(filmLine(row.detailStatus, row.downloadSpeed, row.remaining.map { "剩余 " + $0 }))
            .font(.system(size: 32, weight: .medium))
        if let value = row.progress { ProgressView(value: value, total: 100) }
        if let amount = row.amount { Text(amount) }
        if let name = row.releaseName { Text(name).foregroundStyle(Cinema.quiet).font(.system(size: 25)).lineLimit(2) }
        if !session.activityTools || queue.readOnly {
            Text("当前下载队列只读").foregroundStyle(Cinema.quiet)
        }
        if let error = queue.operationErrors[row.id] ?? row.info?.failure?.filmText {
            Text(error).foregroundStyle(Cinema.accent)
        }
        if session.can("下载管理"), session.activityTools, !queue.readOnly, queue.error == nil,
           row.info?.client?.filmText != nil, ["pause", "resume"].contains(row.action ?? "") {
            Button(queue.busy.contains(row.id) ? "正在更新…" : row.actionTitle,
                   systemImage: row.paused ? "play.fill" : "pause.fill") {
                Task { await queue.perform(row, session: session) }
            }
            .accessibilityIdentifier("transfer.toggle").buttonStyle(TVButton())
        }
        if let id = row.info?.activity, let record = activity.records.first(where: { $0.id == id }) {
            detailLink(record)
        }
    }

    @ViewBuilder private func event(_ record: InboxItem) -> some View {
        TVCover(title: record.title, path: record.backdrop ?? record.image,
                note: filmLine(record.subtitle, record.client), formats: record.listFormats, height: 360)
        Text(record.statusTitle).font(Cinema.heading(40))
        detailLink(record)
        ForEach(Array(record.timeline.prefix(6).enumerated()), id: \.offset) { _, event in
            Text(filmLine(event.title, event.detail)).font(.system(size: 25)).foregroundStyle(Cinema.quiet)
        }
    }

    @ViewBuilder private func detailLink(_ record: InboxItem) -> some View {
        if let film = CompanionFilm(task: record), session.can("我的媒体库") || session.can("探索") {
            Button("查看作品", systemImage: "film") {
                nav.push(.detail(film, episode: record.singleEpisode?.episode))
            }.buttonStyle(TVButton())
        }
    }
}
