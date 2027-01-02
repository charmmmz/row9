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
    private var keepingRetry = false
    var loading: Bool { refreshID != nil }
    var awaitingUpdate: Bool { issue == nil && subscriptions.errorMessage == nil && feed?.pending == true }
    var canRetry: Bool { loading ? keepingRetry : note != nil && !awaitingUpdate }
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

    private func outsideRange(_ day: Date) -> Bool {
        guard let start = feed?.start, let end = feed?.end, start <= end else { return false }
        return !(start...end).contains(BroadcastDay.iso(day))
    }

    func showsCount(_ count: Int, on day: Date) -> Bool {
        // Missing coverage cannot tell us that a day has zero releases.
        if count > 0 { return true }
        guard let feed, !feed.pending, !feed.partial, !outsideRange(day) else { return false }
        return !canFollow || subscriptions.errorMessage == nil
    }

    var note: String? {
        if let issue { return issue }
        if let error = subscriptions.errorMessage { return "订阅读取失败 · " + error }
        if feed?.pending == true { return "服务器正在更新日程" }
        if outsideRange(selected) { return "超出已保存的发行日程范围" }
        if feed?.partial == true { return "部分日期暂时不可用" }
        if feed?.stale == true { return "显示上一次更新的日程" }
        return nil
    }

    func week(_ offset: Int) {
        advance(by: offset * 7)
    }

    func advance(by days: Int) {
        if let day = BroadcastDay.calendar.date(byAdding: .day, value: days, to: selected) { selected = day }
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
        // Both the agenda and subscriptions clear their errors before awaiting.
        // Keep the same retry control in the focus tree throughout both requests.
        keepingRetry = canRetry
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

// Build the index once per feed or filter change. Moving the remote should not
// merge every release and subscription again.
struct TVCalendarDays {
    private let entries: [CalendarEntry]
    private let days: [Date: [CalendarEntry]]

    init(_ entries: [CalendarEntry]) {
        self.entries = entries
        days = Dictionary(grouping: entries, by: \.date)
    }

    func count(on day: Date) -> Int { days[day]?.count ?? 0 }

    func adjacentPreviews(to day: Date) -> [CalendarEntry] {
        [1, -1].compactMap { offset in
            guard let date = BroadcastDay.calendar.date(byAdding: .day, value: offset, to: day) else { return nil }
            return days[date]?.first
        }
    }

    func next(after day: Date) -> Date? { entries.first { $0.date > day }?.date }

    func rows(on day: Date) -> [CalendarEntry] {
        let items = days[day] ?? []
        guard items.count == 1 else { return items }
        return items + entries.lazy.filter { $0.date > day }.prefix(3)
    }
}

struct TVCalendar: View {
    let headerFocused: Bool
    @State private var agenda: TVAgenda
    @State private var reload = 0
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase

    init(session: CompanionSession, headerFocused: Bool) {
        self.headerFocused = headerFocused
        _agenda = State(initialValue: TVAgenda(session: session))
    }

    private var active: Bool { phase == .active && nav.tab == .calendar && nav.path.isEmpty }

    var body: some View {
        TVCalendarWeek(agenda: agenda, days: TVCalendarDays(agenda.entries), active: active, headerFocused: headerFocused) {
            if !agenda.loading { reload += 1 }
        }
        .task(id: active ? reload : nil) {
            guard active else { return }
            while !Task.isCancelled {
                await agenda.refresh()
                do { try await Task.sleep(for: .seconds(agenda.awaitingUpdate ? 15 : 600)) }
                catch { return }
            }
        }
    }
}

// Keep the seven focus targets alive when a turn crosses Sunday or a year boundary.
private extension Date {
    var weekColumn: Int {
        let calendar = BroadcastDay.calendar
        return (calendar.component(.weekday, from: self) - calendar.firstWeekday + 7) % 7
    }
}

private struct TVCalendarWeek: View {
    private enum EmptyAction { case retry, next, reset }
    private struct ListSelection: Hashable {
        let date: Date
        let kind, format: String
        let onlySubscribed: Bool
    }

    let agenda: TVAgenda
    let days: TVCalendarDays
    let active: Bool
    let headerFocused: Bool
    let refresh: () -> Void
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var inControls: Bool
    @FocusState private var inWeek: Bool
    @FocusState private var dayFocus: Int?
    @FocusState private var kindFocus: String?
    @FocusState private var eventFocus: CalendarEntry.ID?
    @FocusState private var actionFocus: EmptyAction?
    @State private var lastEvent: CalendarEntry.ID?
    @State private var cover = CoverStage<CalendarEntry>()
    @Environment(\.displayScale) private var scale

    private var filtered: Bool {
        agenda.filters.kind != "all" || (agenda.canExplore && agenda.canFollow && agenda.filters.onlySubscribed)
    }

    private var selection: ListSelection {
        ListSelection(date: agenda.selected, kind: agenda.filters.kind,
                      format: agenda.filters.format, onlySubscribed: agenda.filters.onlySubscribed)
    }

    var body: some View {
        let dates = BroadcastDay.days(around: agenda.selected, month: false)
        let rows = days.rows(on: agenda.selected)
        let preview = rows.first { $0.id == lastEvent } ?? rows.first
        let source = preview.map { TVListFilm(film: $0.film).pageCover }
        let index = rows.firstIndex { $0.id == preview?.id } ?? 0
        let nearbyDays = dayFocus == nil ? [] : days.adjacentPreviews(to: agenda.selected)
        let nearbyEvents = [index + 1, index - 1, index + 2].compactMap { i in
            rows.indices.contains(i) ? rows[i] : nil
        }
        let neighbours = (nearbyDays + nearbyEvents).map { TVListFilm(film: $0.film).pageCover }
        VStack(alignment: .leading, spacing: 0) {
            controls(dates: dates, showNote: preview != nil).focused($inControls)
            HStack(spacing: 17) {
                changeWeek(-1)
                ForEach(dates, id: \.weekColumn) { day in
                    dayButton(day)
                }
                changeWeek(1)
            }
            .padding(.top, 24).focusSection().focused($inWeek)
            if let preview, let source {
                let frame = cover.frame(preview, source: source)
                HStack(alignment: .bottom, spacing: 66) {
                    events(rows, preview: preview.id)
                    TVCalendarPreview(entry: frame.value).padding(.bottom, 31)
                }
                .padding(.top, 30).focusSection()
            } else {
                empty
            }
        }
        .padding(.horizontal, 24)
        .tvCover(cover, value: preview, source: source, neighbours: neighbours,
                 pixels: nav.coverPixels(activity: false, scale: scale), session: agenda.session, active: active)
        .tvVerticalMove { direction in
            guard active, !nav.remoteDial.blocksMovement else { return nil }
            if direction == .down {
                if headerFocused || inControls { return { dayFocus = agenda.selected.weekColumn } }
                guard inWeek else { return nil }
                if let preview { return { eventFocus = preview.id } }
                if agenda.canRetry { return { actionFocus = .retry } }
                if days.next(after: agenda.selected) != nil { return { actionFocus = .next } }
                if filtered { return { actionFocus = .reset } }
            } else {
                if inWeek { return { kindFocus = agenda.filters.kind } }
                if actionFocus != nil || (eventFocus != nil && eventFocus == rows.first?.id) {
                    return { dayFocus = agenda.selected.weekColumn }
                }
            }
            return nil
        }
        .tvDial(active: active && dayFocus != nil && !voiceOver, steps: 7) { agenda.advance(by: $0) }
        .onChange(of: dayFocus) { previous, column in
            guard active, let column, dates.indices.contains(column) else { return }
            // Align entry from the header or controls with the selected day.
            if previous == nil || nav.remoteDial.blocksMovement {
                if column != agenda.selected.weekColumn { dayFocus = agenda.selected.weekColumn }
            } else if dates[column] != agenda.selected {
                agenda.selected = dates[column]
            }
        }
        .onChange(of: selection) { _, selection in
            lastEvent = nil
            if active, dayFocus != nil, dayFocus != selection.date.weekColumn { dayFocus = selection.date.weekColumn }
        }
        .onChange(of: agenda.loading) { _, loading in
            guard active, !loading, actionFocus == .retry else { return }
            if let preview { eventFocus = preview.id }
            else if !agenda.canRetry { dayFocus = agenda.selected.weekColumn }
        }
        .onChange(of: eventFocus) { previous, id in
            guard active, let id else { return }
            // tvOS may enter at the top visible row after Back, even when a
            // different row is still previewed. Keep selection and focus together.
            if previous == nil, let lastEvent, id != lastEvent, rows.contains(where: { $0.id == lastEvent }) {
                eventFocus = lastEvent
            } else {
                lastEvent = id
            }
        }
    }

    private func events(_ rows: [CalendarEntry], preview: CalendarEntry.ID) -> some View {
        ScrollView {
            LazyVStack(spacing: 11) {
                ForEach(rows) { entry in
                    let later = entry.date != agenda.selected
                    VStack(alignment: .leading, spacing: 11) {
                        if later && rows.dropFirst().first?.id == entry.id {
                            Text("接下来").font(.system(size: 27, weight: .semibold)).foregroundStyle(Cinema.quiet)
                                .accessibilityAddTraits(.isHeader).padding(.vertical, 6)
                        }
                        Button {
                            nav.push(.detail(entry.tvDetailFilm, episode: entry.film.spec_episode))
                        } label: {
                            TVCalendarRow(entry: entry, later: later, focused: eventFocus == entry.id,
                                          previewed: preview == entry.id && eventFocus == nil)
                        }
                        .buttonStyle(TVMediaButton())
                        .focused($eventFocus, equals: entry.id)
                        .accessibilityAddTraits(preview == entry.id ? .isSelected : [])
                        .accessibilityLabel(filmLine(BroadcastDay.label(entry.date), entry.film.title, entry.label, entry.status))
                        .accessibilityIdentifier(later ? "upcoming." + entry.id : "event." + entry.film.id)
                        .tvAlignRow(when: eventFocus == entry.id)
                    }
                }
            }.padding(.vertical, 5)
        }
        .scrollIndicators(.hidden).frame(width: 777)
        .id(selection)
    }

    private var empty: some View {
        VStack(spacing: 24) {
            if agenda.loading && agenda.feed == nil && !agenda.canRetry {
                CinemaLoading("正在读取日历")
            } else {
                Text(agenda.loading ? "" : (agenda.note ?? "当天没有符合条件的日程"))
                    .font(.system(size: 35, weight: .medium)).multilineTextAlignment(.center)
                    .foregroundStyle(Cinema.quiet)
                    .frame(minHeight: 52).accessibilityHidden(agenda.loading)
                HStack(spacing: 24) {
                    if agenda.canRetry {
                        Button(action: refresh) {
                            Label {
                                Text("重试")
                            } icon: {
                                Group {
                                    if agenda.loading {
                                        CinemaIndicator(tint: actionFocus == .retry ? Cinema.paper : Cinema.accent)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                }.frame(width: 32, height: 32)
                            }
                        }
                        .focused($actionFocus, equals: .retry)
                        .accessibilityLabel(agenda.loading ? "正在重试" : "重试")
                        .accessibilityIdentifier("calendar.retry")
                    }
                    if let later = days.next(after: agenda.selected) {
                        Button("下一项日程") { agenda.selected = later; dayFocus = later.weekColumn }
                            .focused($actionFocus, equals: .next)
                    }
                    if filtered {
                        Button("清空筛选") { agenda.filters.reset(); dayFocus = agenda.selected.weekColumn }
                            .focused($actionFocus, equals: .reset)
                            .accessibilityIdentifier("calendar.reset")
                    }
                }.buttonStyle(TVButton()).frame(maxWidth: .infinity).focusSection()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(dates: [Date], showNote: Bool) -> some View {
        let note = agenda.note
        let retry = agenda.canRetry
        let refreshing = agenda.loading && (showNote || agenda.feed != nil)
        return HStack(spacing: 16) {
            if let first = dates.first, let last = dates.last {
                Text([first, last].map { BroadcastDay.label($0).replacingOccurrences(of: " ", with: "") }
                    .joined(separator: " – "))
                    .font(Cinema.heading(39)).fixedSize().shadow(radius: 4)
            }
            Button("今天") { agenda.selected = agenda.today; dayFocus = agenda.today.weekColumn }
                .buttonStyle(TVButton()).fixedSize().accessibilityIdentifier("calendar.today")
            Spacer(minLength: 0)
            if showNote, let note, !agenda.loading {
                Label(note, systemImage: agenda.awaitingUpdate ? "clock" : "exclamationmark.circle")
                    .font(.system(size: 24, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2).minimumScaleFactor(0.85).shadow(color: .black, radius: 5)
            }
            kinds
            if agenda.filters.kind == "MOV", agenda.canExplore {
                format
            }
            if agenda.canExplore && agenda.canFollow {
                let subscribed = agenda.filters.onlySubscribed
                Button { agenda.filters.onlySubscribed.toggle() } label: {
                    Label("只看已订阅", systemImage: subscribed ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(subscribed ? Cinema.accent : Cinema.ink)
                        .calendarControl()
                }
                .buttonStyle(TVMastButton())
                .accessibilityAddTraits(subscribed ? .isSelected : [])
                .accessibilityIdentifier("calendar.subscribed")
            }
            if showNote || !retry {
                Button(action: refresh) {
                    Group {
                        if refreshing {
                            CinemaLoading("正在刷新日历", iconOnly: true)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 29, weight: .medium))
                        }
                    }.frame(width: 70, height: 70).background(.black.opacity(0.52), in: .circle)
                        .background(.thinMaterial, in: .circle)
                }
                .buttonStyle(TVMastButton())
                .accessibilityLabel(refreshing ? "正在刷新日历" : retry ? "重试" : "刷新日历")
                .accessibilityIdentifier(retry ? "calendar.retry" : "calendar.refresh")
            }
        }
        .frame(height: 73)
    }

    private var kinds: some View {
        HStack(spacing: 0) {
            ForEach(["all", "MOV", "TV"], id: \.self) { kind in
                let selected = agenda.filters.kind == kind
                Button { agenda.filters.selectKind(kind) } label: {
                    Text(kind == "all" ? "全部" : kind == "MOV" ? "电影" : "剧集")
                        .font(.system(size: 29, weight: .medium)).frame(width: 105, height: 59)
                }
                .buttonStyle(TVSegmentButton(selected: selected))
                .focused($kindFocus, equals: kind)
                .accessibilityIdentifier("calendar.kind." + kind)
            }
        }.padding(6).background(.black.opacity(0.52), in: .capsule).background(.thinMaterial, in: .capsule)
    }

    private var format: some View {
        Menu {
            ForEach([""] + CalendarEntry.formats, id: \.self) { value in
                Button { agenda.selectFormat(value) } label: {
                    let title = value.filmText ?? "全部发行"
                    if value == agenda.filters.format { Label(title, systemImage: "checkmark") }
                    else { Text(title) }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Text(agenda.filters.format.filmText ?? "发行类型")
                Image(systemName: "chevron.down").font(.system(size: 18, weight: .semibold))
            }.calendarControl()
        }.buttonStyle(TVMastButton())
        .accessibilityIdentifier("calendar.format")
        .accessibilityLabel("发行类型")
        .accessibilityValue(agenda.filters.format.filmText ?? "全部发行")
    }

    private func changeWeek(_ offset: Int) -> some View {
        Button { agenda.week(offset) } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 25, weight: .semibold)).frame(width: 59, height: 59)
                .background(.black.opacity(0.5), in: .circle).background(.thinMaterial, in: .circle)
        }
        .buttonStyle(TVMastButton())
        .accessibilityLabel(offset < 0 ? "上周" : "下周")
        .accessibilityIdentifier(offset < 0 ? "calendar.previous" : "calendar.next")
    }

    private func dayButton(_ day: Date) -> some View {
        let calendar = BroadcastDay.calendar
        let weekday = ["日","一","二","三","四","五","六"][calendar.component(.weekday, from: day) - 1]
        let title = day == agenda.today ? "今天" : "周" + weekday
        let count = days.count(on: day)
        let known = agenda.showsCount(count, on: day)
        let selected = day == agenda.selected
        // SwiftUI completes the focus transfer after the selection change.
        // Paint the focus fill and the underline from the same date in that frame.
        let focused = dayFocus != nil && selected
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        return Button { agenda.selected = day } label: {
            HStack(spacing: 18) {
                Text(String(calendar.component(.day, from: day)))
                    .font(.system(size: 46, weight: .semibold, design: .rounded))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 24, weight: .medium))
                    Text(known ? "\(count) 项" : "—").font(.system(size: 22)).opacity(0.73)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 99)
            .foregroundStyle(focused ? Cinema.paper : .white)
            .background(focused ? Cinema.ink : .black.opacity(0.55), in: shape)
            .background(.thinMaterial, in: shape)
            .overlay {
                if selected { TVCalendarIndicator(feedback: nav.remoteDial.feedback, column: day.weekColumn) }
            }
        }
        .buttonStyle(TVMediaButton())
        .focused($dayFocus, equals: day.weekColumn)
        .accessibilityIdentifier("day." + BroadcastDay.iso(day))
        .accessibilityLabel(filmLine(BroadcastDay.label(day), title, known ? "\(count) 项日程" : "日程数未知"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TVCalendarIndicator: View {
    let feedback: TVCalendarDialFeedback
    let column: Int
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let touching = feedback.offset != nil
        let offset = min(Double(6 - column), max(-Double(column), feedback.offset ?? 0))
        GeometryReader { box in
            RoundedRectangle(cornerRadius: 21).stroke(Cinema.accent, lineWidth: touching ? 3 : 0)
            Capsule()
                .fill(Cinema.accent)
                .frame(width: 124, height: touching ? 7 : 5)
                .position(x: box.size.width / 2 + (reduced ? 0 : offset * (box.size.width + 17) * 0.7),
                          y: box.size.height + 9.5)
                .animation(TVMotion.press(reduced), value: touching)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private extension View {
    func calendarControl() -> some View {
        font(.system(size: 27, weight: .medium)).frame(height: 70).padding(.horizontal, 18).fixedSize()
            .background(.black.opacity(0.54), in: .capsule).background(.thinMaterial, in: .capsule)
    }
}

private struct TVCalendarRow: View {
    let entry: CalendarEntry
    let later: Bool
    let focused: Bool
    let previewed: Bool

    var body: some View {
        HStack(spacing: 21) {
            TVArtwork(path: entry.film.art ?? entry.film.image, size: .thumbnail,
                      posterFallback: TVListFilm(film: entry.film))
                .frame(width: 159, height: 89).clipShape(.rect(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 9) {
                Text(entry.film.title).font(.system(size: 32, weight: .semibold))
                HStack(spacing: 16) {
                    Text(filmLine(later ? BroadcastDay.label(entry.date) : nil, entry.label))
                        .foregroundStyle(focused ? Cinema.paper.opacity(0.78) : Cinema.quiet)
                    if !entry.status.isEmpty {
                        Text(entry.status).foregroundStyle(focused ? Cinema.paper : Cinema.accent)
                    }
                }.font(.system(size: 24, weight: .medium))
            }.lineLimit(1)
            Spacer(minLength: 0)
            // Keep the focus target and title width stable when entering the list.
            Image(systemName: "chevron.right").font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Cinema.accent).opacity(previewed ? 1 : 0).accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
        .background(focused ? Cinema.ink : previewed ? Cinema.ink.opacity(0.13) : Color.black.opacity(0.62),
                    in: .rect(cornerRadius: 20))
    }
}

private struct TVCalendarPreview: View {
    let entry: CalendarEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(entry.film.title).font(Cinema.heading(69))
                .lineLimit(2).minimumScaleFactor(0.62)
                .shadow(color: .black.opacity(0.75), radius: 6, y: 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("calendar.preview.title")
            HStack(spacing: 20) {
                Text(filmLine(BroadcastDay.label(entry.date), entry.film.kind, entry.label))
                if !entry.status.isEmpty {
                    Label(entry.status, systemImage: entry.film.local == true ? "checkmark.circle.fill" :
                          entry.subscribed ? "bookmark.fill" : "magnifyingglass")
                        .foregroundStyle(Cinema.accent)
                }
            }
            .font(.system(size: 28, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            .shadow(color: .black, radius: 5)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
