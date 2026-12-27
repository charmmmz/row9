import SwiftUI

@MainActor
struct TVFilmTasks: View {
    let film: CompanionFilm
    let origin: InboxItem?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var records = FilmTaskStore()
    private enum Target: Hashable { case item(Int), more, refresh }
    @FocusState private var focused: Target?
    @State private var returnTo: Int?

    static func supports(_ film: CompanionFilm, session: CompanionSession) -> Bool {
        scope(for: film, session: session) != nil
    }

    private static func scope(for film: CompanionFilm, session: CompanionSession) -> FilmTaskStore.Scope? {
        guard session.hasInbox, !session.legacy, let permissions = session.permissions,
              film.type == "MOV" || film.isTV, let mid = film.mediaID, mid == film.catalogID else { return nil }
        return .init(key: film.type + ":" + mid, permissions: permissions, activityTools: session.activityTools)
    }

    private var scope: FilmTaskStore.Scope? { Self.scope(for: film, session: session) }

    private func matches(_ item: InboxItem) -> Bool {
        guard item.id > 0, let title = CompanionFilm(task: item) else { return false }
        return title.type == film.type && title.mediaID == film.mediaID
    }

    var body: some View {
        if let scope {
            VStack(alignment: .leading, spacing: 20) {
                // The activity API is title-wide. Never substitute the selected episode for a task's own label.
                TVHeading(title: "任务记录", note: film.isTV ? "全部季集" : nil)
                if records.scope == scope && records.checked {
                    rows(scope)
                } else {
                    CinemaLoading("正在核对任务")
                }
            }
            .task(id: scope) {
                if records.scope != scope || !records.checked {
                    await records.load(scope, session: session)
                }
                await finishQueue(scope)
            }
            .onAppear {
                if records.scope == scope, let returnTo { focused = .item(returnTo) }
                returnTo = nil
            }
        }
    }

    private func finishQueue(_ requested: FilmTaskStore.Scope) async {
        guard !Task.isCancelled, scope == requested, records.queuePending else { return }
        await records.loadQueue(requested, session: session)
    }

    private func reload(_ requested: FilmTaskStore.Scope, more: Bool) {
        Task {
            guard requested == scope, requested == records.scope, !records.loading, !records.queuePending else { return }
            let previousCount = records.page.tasks.count
            await records.load(requested, session: session, more: more)
            if more, requested == scope, focused == .more {
                if let next = records.page.tasks.dropFirst(previousCount).first(where: { matches($0) }) {
                    focused = .item(next.id)
                } else if records.page.before == nil {
                    focused = .refresh
                }
            }
            await finishQueue(requested)
        }
    }

    @ViewBuilder private func rows(_ scope: FilmTaskStore.Scope) -> some View {
        let page = records.page
        let tasks = page.tasks.filter { matches($0) }
        let ids = Set(tasks.map(\.id))
        let transfers = records.transfers.filter { !ids.contains($0.info?.activity ?? 0) }
        let busy = records.loading || records.queuePending
        ForEach(tasks) { item in
            let note = filmLine(item.size, item.client, item.date.timeIntervalSince1970 > 0 ? taskDate(item.date) : nil)
            task(id: item.id, status: item.statusTitle, episode: item.episode, progress: item.progress,
                 note: note, formats: item.listFormats)
        }
        ForEach(transfers) { row in
            if let id = row.info?.activity, id > 0 {
                task(id: id, status: row.detailStatus, episode: row.info?.episode, progress: row.progress,
                     note: filmLine(row.amount, row.queueLabel), formats: row.advertisedFormats(record: nil))
            } else {
                TVTaskNote(title: row.title, note: filmLine(row.detailStatus, row.amount, row.queueLabel))
            }
        }
        if !busy && !records.failed && tasks.isEmpty && transfers.isEmpty && page.history.isEmpty && page.before == nil {
            Text("这部作品还没有任务记录").foregroundStyle(Cinema.quiet)
        }
        HStack(spacing: 22) {
            if page.before != nil && (!records.failed || records.appending) {
                Button {
                    reload(scope, more: true)
                } label: {
                    if busy && records.appending { CinemaLoading("正在加载更多") }
                    else { Text(records.failed ? "加载失败，重试本页" : "更早的任务") }
                }
                .focused($focused, equals: .more)
                .accessibilityIdentifier("task.more")
            }
            Button {
                reload(scope, more: false)
            } label: {
                if busy && !records.appending { CinemaLoading("正在核对任务") }
                else {
                    Label(records.failed && !records.appending ? "部分记录加载失败，重试" : "刷新",
                          systemImage: "arrow.clockwise")
                }
            }
            .focused($focused, equals: .refresh)
            .accessibilityIdentifier("task.refresh")
        }
        // reload guards repeated presses. Disabling the focused control would move focus mid-request.
        .buttonStyle(TVButton(zoom: false))
        if !page.history.isEmpty {
            Text("历史记录").font(Cinema.heading(36)).accessibilityAddTraits(.isHeader)
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(page.history.indices, id: \.self) { index in
                    TVTaskNote(event: page.history[index])
                }
            }
        }
    }

    private func task(id: Int, status: String, episode: String?, progress: Double?,
                      note: String, formats: FilmFormats?) -> some View {
        let returns = origin.map { $0.id == id && matches($0) } ?? false
        return Button {
            guard let scope, scope == records.scope else { return }
            if returns { dismiss() }
            else {
                returnTo = id
                nav.push(.activity(id))
            }
        } label: {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(filmLine(episode, status, progress.map { "\(Int($0))%" }))
                        .font(.system(size: 31, weight: .semibold))
                    if let formats, !formats.isEmpty { FilmListFormats(formats: formats, detail: true) }
                    if !note.isEmpty { Text(note).font(.system(size: 25)).foregroundStyle(Cinema.quiet) }
                }
                Spacer(minLength: 0)
                Label(returns ? "返回任务" : "查看任务", systemImage: returns ? "chevron.left" : "chevron.right")
                    .foregroundStyle(Cinema.accent).fixedSize()
            }
            .padding(26)
        }
        .buttonStyle(TVButton(tile: true, zoom: false))
        .focused($focused, equals: .item(id))
        .accessibilityIdentifier("task.\(id)")
    }
}

private func taskDate(_ date: Date) -> String {
    date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day()
        .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
}

// Historical imports have no activity ID. Give them a scroll stop without inventing an action.
private struct TVTaskNote: View {
    let title: String
    let note: String
    var canFocus: Bool
    @FocusState private var focused: Bool

    init(title: String, note: String, canFocus: Bool = true) {
        self.title = title
        self.note = note
        self.canFocus = canFocus
    }

    init(event: InboxItem.Event, canFocus: Bool = true) {
        let date = event.time > 0 ? taskDate(Date(timeIntervalSince1970: event.time)) : nil
        self.init(title: filmLine(event.title, date), note: event.detail?.filmText ?? "", canFocus: canFocus)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 28, weight: .medium))
            if !note.isEmpty { Text(note).font(.system(size: 25)).foregroundStyle(Cinema.quiet) }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(focused ? Cinema.ink : Cinema.line,
                                                                 lineWidth: focused ? 5 : 1))
        .accessibilityElement(children: .combine)
        .focusable(canFocus).focused($focused)
    }
}

struct TVTaskTimeline: View {
    let events: [InboxItem.Event]
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expanded = false
    private let limit = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(events.indices.prefix(limit), id: \.self) { index in
                TVEventLine(event: events[index], latest: index == 0)
            }
        }
        if events.count > limit {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(CinemaDisclosure.motion(reduceMotion: reduced)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 14) {
                        Text(expanded ? "收起记录" : "更多记录")
                        Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(TVButton(zoom: false))
                .accessibilityIdentifier("task.timeline")
                .accessibilityValue(expanded ? "已展开" : "已收起")
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(events.indices.dropFirst(limit), id: \.self) { index in
                        TVEventLine(event: events[index], latest: false, canFocus: expanded)
                    }
                }
                .padding(.top, 20)
                .cinemaReveal(expanded)
            }
        }
    }
}

private struct TVEventLine: View {
    let event: InboxItem.Event
    let latest: Bool
    var canFocus = true
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text(event.title).font(.system(size: 26, weight: .semibold))
                Spacer(minLength: 12)
                if event.time > 0 {
                    Text(taskDate(Date(timeIntervalSince1970: event.time)))
                        .font(.system(size: 22)).monospacedDigit().foregroundStyle(Cinema.quiet)
                }
            }
            if let detail = event.detail?.filmText {
                Text(detail).font(.system(size: 24)).foregroundStyle(Cinema.quiet)
            }
        }
        .padding(.vertical, 14).padding(.leading, 38).padding(.trailing, 14)
        .overlay(alignment: .leading) {
            Rectangle().fill(Cinema.line).frame(width: 2)
                .overlay(alignment: .top) {
                    Circle().fill(latest ? Cinema.vermilion : Cinema.quiet)
                        .frame(width: 13, height: 13).padding(.top, 23)
                }.padding(.leading, 15)
        }
        .background(focused ? Cinema.wash : .clear, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(focused ? Cinema.ink : .clear, lineWidth: 4))
        .focusable(canFocus).focused($focused)
    }
}
