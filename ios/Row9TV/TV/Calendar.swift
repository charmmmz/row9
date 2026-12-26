import SwiftUI

@MainActor @Observable
final class TVAgenda {
    let session: CompanionSession
    let subscriptions: SubscriptionsStore
    var selected = BroadcastDay.calendar.startOfDay(for: .now)
    var today = BroadcastDay.calendar.startOfDay(for: .now)
    var kind = "all"
    var onlySubscribed = false
    var format = ""
    private(set) var feed: CalendarMonth?
    private(set) var issue: String?
    private(set) var loading = false
    var canFollow: Bool { session.can("订阅管理") }
    var canExplore: Bool { session.can("探索") }

    init(session: CompanionSession) {
        self.session = session
        subscriptions = SubscriptionsStore(api: session.api)
        subscriptions.useSnapshot = true
    }

    var entries: [CalendarEntry] {
        CalendarEntry.merge(month: feed, scheduled: canFollow ? subscriptions.events : [],
                            movies: canFollow ? subscriptions.movies : [], shows: canFollow ? subscriptions.tvShows : [],
                            kind: kind, only: !canExplore || (canFollow && onlySubscribed), digitalOnly: true,
                            region: session.tmdbRegion, format: format)
    }

    var note: String? {
        if let issue { return issue }
        if let error = subscriptions.errorMessage { return "订阅读取失败 · " + error }
        if feed?.pending == true { return "服务器正在更新日程" }
        if let start = feed?.start, let end = feed?.end, start <= end,
           !(start...end).contains(BroadcastDay.iso(selected)) { return "超出已保存的发行日程范围" }
        if feed?.partial == true { return "部分日期暂时不可用" }
        if feed?.stale == true { return "显示上一次更新的日程" }
        return nil
    }

    func week(_ offset: Int) {
        if let day = BroadcastDay.calendar.date(byAdding: .day, value: offset * 7, to: selected) { selected = day }
    }

    func refresh() async {
        guard !loading, session.calendarSnapshot else { return }
        loading = true
        issue = nil
        defer { loading = false }
        if canFollow { await subscriptions.load() }
        guard !Task.isCancelled else { return }
        do {
            let result: CalendarMonth = try await session.api.companion("following/agenda", query: ["history": "0"])
            try Task.checkCancellation()
            guard let serverDay = BroadcastDay.parse(result.today) else { throw NastoolAPIError.invalidResponse }
            if feed == nil || selected == today { selected = serverDay }
            today = serverDay
            feed = result
            if canFollow { subscriptions.applySchedule(result.schedules ?? [:]) }
        } catch {
            if !Task.isCancelled { issue = error.displayMessage }
        }
    }
}

struct TVCalendar: View {
    @State private var agenda: TVAgenda
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @FocusState private var dayFocus: Date?

    init(session: CompanionSession) {
        _agenda = State(initialValue: TVAgenda(session: session))
    }

    var body: some View {
        let rows = agenda.entries
        let days = Dictionary(grouping: rows, by: \.date)
        let items = days[agenda.selected] ?? []
        VStack(alignment: .leading, spacing: 33) {
            controls
            HStack(spacing: 20) {
                Button("上周", systemImage: "chevron.left") { agenda.week(-1) }
                    .labelStyle(.iconOnly).buttonStyle(TVButton())
                ForEach(BroadcastDay.days(around: agenda.selected, month: false), id: \.self) { day in
                    dayButton(day, count: days[day]?.count ?? 0)
                }
                Button("下周", systemImage: "chevron.right") { agenda.week(1) }
                    .labelStyle(.iconOnly).buttonStyle(TVButton())
            }.focusSection()
            TVHeading(title: dateLabel(agenda.selected), note: agenda.note ?? "\(items.count) 项日程")
            if !items.isEmpty {
                ScrollView {
                    LazyVGrid(columns: TVLibrary.columns, spacing: 35) {
                        ForEach(items) { entry in
                            Button { nav.push(.detail(entry.film, episode: entry.film.spec_episode)) } label: {
                                TVFilmCard(film: entry.film, caption: filmLine(entry.label, entry.status))
                            }
                            .buttonStyle(TVButton(tile: true))
                            .accessibilityIdentifier("event." + entry.film.id)
                        }
                    }.padding(14)
                }.focusSection()
            } else if agenda.loading && agenda.feed == nil {
                CinemaLoading("正在读取日历")
            } else if agenda.note == nil {
                TVMessage(text: "当天没有符合条件的日程")
                HStack(spacing: 24) {
                    if let later = rows.first(where: { $0.date > agenda.selected }) {
                        Button("下一次更新") { agenda.selected = later.date }
                    }
                    if agenda.kind != "all" || agenda.onlySubscribed || !agenda.format.isEmpty {
                        Button("清空筛选") {
                            agenda.kind = "all"; agenda.onlySubscribed = false; agenda.format = ""
                        }
                    }
                }.buttonStyle(TVButton()).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }
        .onChange(of: dayFocus) { previous, day in
            guard let day else { return }
            // Enter the strip on the date being viewed, even when the control above is off-centre.
            if previous == nil && day != agenda.selected { dayFocus = agenda.selected }
            else { agenda.selected = day }
        }
        .task(id: phase) {
            while phase == .active && !Task.isCancelled {
                await agenda.refresh()
                do { try await Task.sleep(for: .seconds(agenda.feed?.pending == true ? 15 : 600)) }
                catch { return }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 19) {
            Text(String(BroadcastDay.iso(agenda.selected).prefix(7)).replacingOccurrences(of: "-", with: " 年 ") + " 月")
                .font(Cinema.heading(49))
            Button("今天") { agenda.selected = agenda.today }.buttonStyle(TVButton())
            Spacer()
            ForEach(["all", "MOV", "TV"], id: \.self) { type in
                Button(type == "all" ? "全部" : type == "MOV" ? "电影" : "剧集") {
                    agenda.kind = type
                    if type != "MOV" { agenda.format = "" }
                }.buttonStyle(TVButton(selected: agenda.kind == type))
            }
            if agenda.kind == "MOV", agenda.canExplore {
                Menu(agenda.format.filmText ?? "发行类型") {
                    Button("全部发行") { agenda.format = "" }
                    ForEach(CalendarEntry.formats, id: \.self) { value in
                        Button(value) { agenda.format = value }
                    }
                }
            }
            if agenda.canExplore && agenda.canFollow {
                Button("只看已订阅") { agenda.onlySubscribed.toggle() }
                    .buttonStyle(TVButton(selected: agenda.onlySubscribed))
            }
            Button("刷新日历", systemImage: "arrow.clockwise") { Task { await agenda.refresh() } }
                .labelStyle(.iconOnly).buttonStyle(TVButton())
        }
    }

    private func dayButton(_ day: Date, count: Int) -> some View {
        let cal = BroadcastDay.calendar
        let weekday = ["日","一","二","三","四","五","六"][cal.component(.weekday, from: day) - 1]
        return Button { agenda.selected = day } label: {
            VStack(spacing: 10) {
                Text(day == agenda.today ? "今天" : "周" + weekday).font(.system(size: 26))
                Text(String(cal.component(.day, from: day))).font(.system(size: 45, weight: .semibold))
                HStack(spacing: 7) {
                    ForEach(0..<min(count, 4), id: \.self) { _ in Circle().fill(Cinema.accent).frame(width: 8, height: 8) }
                }.frame(height: 8)
            }.frame(maxWidth: .infinity).padding(.vertical, 23)
        }
        .buttonStyle(TVButton(selected: day == agenda.selected, tile: true))
        .focused($dayFocus, equals: day)
        .accessibilityIdentifier("day." + BroadcastDay.iso(day))
        .accessibilityLabel("\(dateLabel(day))，\(count) 项日程")
    }

    private func dateLabel(_ day: Date) -> String {
        let cal = BroadcastDay.calendar
        return "\(cal.component(.month, from: day)) 月 \(cal.component(.day, from: day)) 日"
    }
}
