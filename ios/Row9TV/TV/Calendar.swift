import SwiftUI

extension CalendarEntry {
    var tvDetailFilm: CompanionFilm {
        var result = film
        if let schedule = film.releaseSchedule {
            // The highlighted date can be a different release from the next one.
            result.calendarNote = filmLine(label, BroadcastDay.iso(date), schedule.region, status)
        }
        return result
    }
}

@MainActor @Observable
final class TVAgenda {
    let session: CompanionSession
    let subscriptions: SubscriptionsStore
    var selected = BroadcastDay.calendar.startOfDay(for: .now)
    var today = BroadcastDay.calendar.startOfDay(for: .now)
    private let defaults: UserDefaults
    private let filtersKey: String?
    var filters: CalendarFilters {
        didSet {
            if filters != oldValue { filters.save(key: filtersKey, defaults: defaults) }
        }
    }
    private(set) var feed: CalendarMonth?
    private(set) var issue: String?
    private var refreshID: UUID?
    var loading: Bool { refreshID != nil }
    var canFollow: Bool { session.can("订阅管理") }
    var canExplore: Bool { session.can("探索") }

    init(session: CompanionSession, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
        let key = session.api.calendarFiltersKey
        filtersKey = key
        filters = CalendarFilters(key: key, defaults: defaults)
        subscriptions = SubscriptionsStore(api: session.api)
        subscriptions.useSnapshot = true
    }

    func selectFormat(_ value: String) {
        // The TV's release menu belongs to the movie filter, even for all formats.
        var updated = filters
        updated.selectFormat(value)
        if value.isEmpty { updated.selectKind("MOV") }
        filters = updated
    }

    var entries: [CalendarEntry] {
        CalendarEntry.merge(month: feed, scheduled: canFollow ? subscriptions.events : [],
                            movies: canFollow ? subscriptions.movies : [], shows: canFollow ? subscriptions.tvShows : [],
                            kind: filters.kind, only: !canExplore || (canFollow && filters.onlySubscribed),
                            digitalOnly: true, region: session.tmdbRegion, format: canExplore ? filters.format : "")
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

    func apply(_ result: CalendarMonth) throws {
        guard let serverDay = BroadcastDay.parse(result.today) else { throw NastoolAPIError.invalidResponse }
        if selected == today { selected = serverDay }
        today = serverDay
        feed = result
        if canFollow { subscriptions.applySchedule(result.schedules ?? [:]) }
    }

    func refresh() async {
        guard !Task.isCancelled, session.calendarSnapshot else { return }
        // A new visit may start before the cancelled request has unwound.
        let id = UUID()
        refreshID = id
        issue = nil
        defer { if refreshID == id { refreshID = nil } }
        if canFollow { await subscriptions.load() }
        guard !Task.isCancelled, refreshID == id else { return }
        do {
            let result: CalendarMonth = try await session.api.companion("following/agenda", query: ["history": "0"])
            guard !Task.isCancelled, refreshID == id else { return }
            try apply(result)
        } catch {
            if !Task.isCancelled, refreshID == id { issue = error.displayMessage }
        }
    }
}

struct TVCalendar: View {
    @State private var agenda: TVAgenda
    @State private var reload = 0
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @FocusState private var dayFocus: Date?

    init(session: CompanionSession) {
        _agenda = State(initialValue: TVAgenda(session: session))
    }

    private var active: Bool { phase == .active && nav.tab == .calendar && nav.path.isEmpty }

    var body: some View {
        let rows = agenda.entries
        let days = Dictionary(grouping: rows, by: \.date)
        let items = days[agenda.selected] ?? []
        VStack(alignment: .leading, spacing: 33) {
            controls
            HStack(spacing: 20) {
                Button("上周", systemImage: "chevron.left") { agenda.week(-1) }
                    .labelStyle(.iconOnly).buttonStyle(TVButton())
                    .accessibilityIdentifier("calendar.previous")
                ForEach(BroadcastDay.days(around: agenda.selected, month: false), id: \.self) { day in
                    dayButton(day, count: days[day]?.count ?? 0)
                }
                Button("下周", systemImage: "chevron.right") { agenda.week(1) }
                    .labelStyle(.iconOnly).buttonStyle(TVButton())
                    .accessibilityIdentifier("calendar.next")
            }.focusSection()
            TVHeading(title: BroadcastDay.label(agenda.selected), note: agenda.note ?? "\(items.count) 项日程")
            if !items.isEmpty {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 32), count: 4), spacing: 35) {
                        ForEach(items) { entry in
                            Button { nav.push(.detail(entry.tvDetailFilm, episode: entry.film.spec_episode)) } label: {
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
                    if agenda.filters.kind != "all" || (agenda.canExplore && agenda.canFollow && agenda.filters.onlySubscribed) {
                        Button("清空筛选") { agenda.filters.reset() }
                            .accessibilityIdentifier("calendar.reset")
                    }
                }.buttonStyle(TVButton()).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }
        .onChange(of: dayFocus) { previous, day in
            guard active, let day else { return }
            // Enter the strip on the date being viewed, even when the control above is off-centre.
            if previous == nil && day != agenda.selected { dayFocus = agenda.selected }
            else { agenda.selected = day }
        }
        .task(id: active ? reload : nil) {
            guard active else { return }
            while !Task.isCancelled {
                await agenda.refresh()
                let pending = agenda.issue == nil && agenda.subscriptions.errorMessage == nil && agenda.feed?.pending == true
                do { try await Task.sleep(for: .seconds(pending ? 15 : 600)) }
                catch { return }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 19) {
            Text(String(BroadcastDay.iso(agenda.selected).prefix(7)).replacingOccurrences(of: "-", with: " 年 ") + " 月")
                .font(Cinema.heading(49))
            Button("今天") { agenda.selected = agenda.today }.buttonStyle(TVButton())
                .accessibilityIdentifier("calendar.today")
            Spacer()
            ForEach(["all", "MOV", "TV"], id: \.self) { type in
                Button(type == "all" ? "全部" : type == "MOV" ? "电影" : "剧集") {
                    agenda.filters.selectKind(type)
                }.buttonStyle(TVButton(selected: agenda.filters.kind == type))
                    .accessibilityIdentifier("calendar.kind." + type)
            }
            if agenda.filters.kind == "MOV", agenda.canExplore {
                Menu(agenda.filters.format.filmText ?? "发行类型") {
                    Button("全部发行") { agenda.selectFormat("") }
                    ForEach(CalendarEntry.formats, id: \.self) { value in
                        Button(value) { agenda.selectFormat(value) }
                    }
                }.accessibilityIdentifier("calendar.format")
            }
            if agenda.canExplore && agenda.canFollow {
                Button("只看已订阅") { agenda.filters.onlySubscribed.toggle() }
                    .buttonStyle(TVButton(selected: agenda.filters.onlySubscribed))
                    .accessibilityIdentifier("calendar.subscribed")
            }
            Button("刷新日历", systemImage: "arrow.clockwise") { if !agenda.loading { reload += 1 } }
                .labelStyle(.iconOnly).buttonStyle(TVButton())
                .accessibilityIdentifier("calendar.refresh")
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
        .accessibilityLabel("\(BroadcastDay.label(day))，\(count) 项日程")
    }
}
