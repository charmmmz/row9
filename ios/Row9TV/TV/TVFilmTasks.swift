import SwiftUI

@MainActor
struct TVFilmTasks: View {
    let film: CompanionFilm
    let origin: InboxItem?
    let season: Int
    let episode: Int?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var records = FilmTaskStore()
    private enum Target: Hashable { case item(String), more, refresh }
    @FocusState private var focused: Target?
    @FocusState private var episodeFocus: String?
    @FocusState private var openFocused: Bool
    @State private var selected: String?
    @State private var returnTo: Target?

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
                if records.scope == scope && records.checked {
                    rows(scope)
                } else {
                    CinemaLoading("正在核对任务")
                }
            }
            .task(id: scope) {
                if records.scope != scope {
                    selected = nil
                    returnTo = nil
                }
                if records.scope != scope || !records.checked {
                    await records.load(scope, session: session)
                }
                await finishQueue(scope)
            }
            .onAppear {
                if records.scope == scope, let returnTo { focused = returnTo }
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
                // An older page may only extend a season already on screen.
                let additions = records.page.tasks.dropFirst(previousCount)
                if let next = additions.first(where: { matches($0) }).map(TVActivityEntry.record),
                   let group = sections.groups.first(where: { $0.contains(next.id) }) {
                    selected = next.id
                    focused = .item(group.id)
                } else if records.page.before == nil {
                    focused = .refresh
                }
            }
            await finishQueue(requested)
        }
    }

    private var sections: (groups: [TVActivityGroup], notes: [QueueTransfer]) {
        let tasks = records.page.tasks.filter { matches($0) }
        var seen = Set(tasks.map(\.id))
        var entries = tasks.map(TVActivityEntry.record)
        var notes: [QueueTransfer] = []
        for row in records.transfers {
            if let id = row.info?.activity, id > 0 {
                if seen.insert(id).inserted { entries.append(.transfer(row)) }
            } else {
                notes.append(row)
            }
        }
        return (TVActivityGroup.collect(entries, bySeason: film.isTV), notes)
    }

    private func isCurrent(_ entry: TVActivityEntry) -> Bool {
        guard film.isTV, let episode, case .record(let item) = entry, let part = item.singleEpisode else { return false }
        return part.season == season && part.episode == episode
    }

    private func preview(in group: TVActivityGroup) -> TVActivityEntry {
        group.members.first { $0.id == selected } ?? group.members.first(where: { isCurrent($0) }) ?? group.first
    }

    private func returns(_ entry: TVActivityEntry) -> Bool {
        guard let origin else { return false }
        return origin.id == entry.taskID && matches(origin)
    }

    private func open(_ entry: TVActivityEntry, from target: Target? = nil) {
        guard let scope, scope == records.scope, let id = entry.taskID, id > 0 else { return }
        if returns(entry) { dismiss() }
        else {
            returnTo = target
            nav.push(.activity(id))
        }
    }

    private func rows(_ scope: FilmTaskStore.Scope) -> some View {
        let (list, notes) = sections
        let current = selected.flatMap { id in list.first { $0.contains(id) } } ?? list.first
        let canDial = current.map { $0.acceptsDial(rowFocused: focused == .item($0.id), episodeFocus: episodeFocus) } ?? false
        return HStack(alignment: .top, spacing: 58) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(list) { group in
                        row(group, active: current?.id == group.id)
                    }
                    ForEach(notes) { row in
                        TVTaskNote(title: row.title, note: filmLine(row.detailStatus, row.tvAmount, row.queueLabel))
                    }
                    if list.isEmpty && notes.isEmpty && records.page.history.isEmpty && records.page.before == nil
                        && !records.loading && !records.queuePending && !records.failed {
                        Text("这部作品还没有任务记录").foregroundStyle(Cinema.quiet)
                    }
                    footer(scope)
                }.padding(.vertical, 5)
            }
            .scrollIndicators(.hidden)
            .frame(width: current == nil ? nil : 750, height: 371, alignment: .top)
            .focusSection()
            if let current {
                let entry = preview(in: current)
                TVFilmTaskPreview(group: current, entry: entry, series: film.isTV, current: isCurrent(entry),
                                  returns: returns(entry), episodeFocus: $episodeFocus, openFocus: $openFocused,
                                  open: { open($0) })
                    .frame(width: 904, alignment: .topLeading)
                    .focusSection()
                    .onExitCommand { focused = .item(current.id) }
            }
        }
        .tvDial(active: canDial, steps: 5) { delta in
            guard let current, let next = current.dialEntry(from: preview(in: current).id, by: delta) else { return }
            selected = next.id
            if episodeFocus != nil { episodeFocus = next.id }
        }
        .tvHorizontalMove { direction in
            guard let current else { return nil }
            if direction == .right, focused == .item(current.id) {
                let entry = preview(in: current)
                if current.isSeason { return { episodeFocus = entry.id } }
                return { openFocused = true }
            }
            // Left traverses the episode chips before it leaves the preview.
            if direction == .left, openFocused || episodeFocus == current.members.first?.id {
                return { focused = .item(current.id) }
            }
            return nil
        }
        .tvVerticalMove { direction in
            guard direction == .up, openFocused, let current, current.isSeason else { return nil }
            let entry = preview(in: current)
            return { episodeFocus = entry.id }
        }
        .onChange(of: focused) { _, target in
            if case .item(let id) = target, let group = list.first(where: { $0.id == id }) {
                selected = preview(in: group).id
            }
        }
        .onChange(of: episodeFocus) { _, id in
            guard let id, let current, current.contains(id) else { return }
            selected = id
        }
    }

    private func row(_ group: TVActivityGroup, active: Bool) -> some View {
        let entry = preview(in: group)
        let target = Target.item(group.id)
        return Button {
            if group.isSeason { episodeFocus = entry.id }
            else { open(entry, from: target) }
        } label: {
            TVFilmTaskRow(group: group, series: film.isTV, current: isCurrent(entry),
                          focused: focused == target, selected: active)
        }
        .buttonStyle(TVMediaButton())
        .focused($focused, equals: target)
        .tvAlignRow(when: focused == target)
        .accessibilityIdentifier("task.\(group.first.taskID ?? 0)")
    }

    @ViewBuilder private func footer(_ scope: FilmTaskStore.Scope) -> some View {
        let page = records.page
        let busy = records.loading || records.queuePending
        HStack(spacing: 22) {
            let retryPage = records.historyFailed && records.appending
            if page.before != nil && (!records.historyFailed || records.appending) {
                Button {
                    reload(scope, more: true)
                } label: {
                    if busy && records.appending { CinemaLoading("正在加载更多") }
                    else { Text(retryPage ? "加载失败，重试本页" : "更早的任务") }
                }
                .focused($focused, equals: .more)
                .accessibilityIdentifier("task.more")
            }
            Button {
                reload(scope, more: false)
            } label: {
                if busy && !records.appending { CinemaLoading("正在核对任务") }
                else {
                    Label(records.failed && !retryPage ? "部分记录加载失败，重试" : "刷新",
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
