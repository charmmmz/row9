import SwiftUI
import EventKitUI

struct SubscriptionCalendar: View {
    let store: SubscriptionsStore
    var session: CompanionSession? = nil
    let imageBaseURL: URL?
    let entries: [CalendarEntry]
    let snapshot: Bool
    let feed: CalendarMonth?
    let canFollow: Bool
    let serverDay: Date?
    let loading, failed, only: Bool
    let refresh: () -> Void
    @Binding var selection: Date
    @Binding var showFuture: Bool
    @Binding var span: Int
    let open: ((CompanionFilm) -> Void)?
    var resetFilters: (() -> Void)? = nil
    @State private var expanded = false
    @State private var showMore = false
    @State private var showUpdate = false
    @State private var reminder: CalendarEntry?
    @State private var sync = CalendarSync()
    @State private var cover = CoverStage<CalendarEntry>()
    @State private var pixels = 0
    @Environment(\.displayScale) private var scale
    @State private var saved: Set<String> = []
    @State private var today = BroadcastDay.calendar.startOfDay(for: .now)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    private var incomplete: Bool { failed || (canFollow && store.scheduleFailures > 0) }
    private var outdated: Bool { feed?.partial == true || feed?.stale == true }
    private var canSync: Bool { session != nil && feed?.calendarSync == true }
    var body: some View {
        GeometryReader { space in
            let wide = space.size.width >= 760 && !typeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 32))
                              : AnyLayout(VStackLayout(spacing: 0))
            ScrollViewReader { proxy in
                ScrollView {
                    layout {
                        VStack(alignment: .leading, spacing: 0) {
                            calendar(month: expanded || wide, wide: wide)
                            if wide && snapshot { updateButton }
                        }.frame(width: wide ? min(406, space.size.width * 0.43) : nil)
                        VStack(alignment: .leading, spacing: 0) {
                            agenda
                            if !showFuture { upcoming }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, wide ? 8 : 22)
                    }
                    .frame(maxWidth: 1100)
                    .padding(.horizontal, wide ? 26 : 18)
                    .padding(.bottom, 36)
                    .frame(maxWidth: .infinity)
                    .id("calendar")
                }
                .refreshable { refresh(); if canFollow { await store.load(refresh: true) } }
                .onChange(of: selection) {
                    showMore = false
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo("calendar", anchor: .top)
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh(); updateToday() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { updateToday() } }
        .task(id: "\(canSync)-\(feed?.updated ?? "")-\(session?.tmdbRegion ?? "")-\(scenePhase == .active)") {
            if canSync, let session, scenePhase == .active { await sync.load(session.api) }
        }
        .sheet(isPresented: $sync.presented) {
            if let session { CalendarSyncSheet(sync: sync, session: session) }
        }
        .onChange(of: serverDay) { if serverDay != nil { updateToday() } }
        .onAppear { updateToday() }
        .onChange(of: span) { showMore = false }
        .sheet(item: $reminder) { row in
            ReleaseReminder(row: row) { saved.insert(row.id) }
        }
        .alert("排期更新", isPresented: $showUpdate) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(updateMessage)
        }
    }

    private func updateToday() {
        let now = serverDay ?? BroadcastDay.calendar.startOfDay(for: .now)
        if selection == today { selection = now }
        today = now
    }

    private func calendar(month: Bool, wide: Bool) -> some View {
        let cal = BroadcastDay.calendar
        let byDay = Dictionary(grouping: entries, by: \.date)
        let year = String(cal.component(.year, from: selection))
        let monthTitle = "\(year) 年 \(cal.component(.month, from: selection)) 月"
        return VStack(spacing: 8) {
            HStack(spacing: 0) {
                if wide {
                    Text(monthTitle).font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                } else {
                    Button {
                        withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Text(monthTitle).font(Cinema.heading(20))
                            Image(systemName: "chevron.down").font(.caption.weight(.bold))
                                .rotationEffect(.degrees(month ? 180 : 0)).foregroundStyle(Cinema.quiet)
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
                    .accessibilityLabel(month ? "收起月历" : "展开月历")
                    .accessibilityValue(monthTitle)
                    .accessibilityIdentifier("following.month")
                }
                Spacer(minLength: 2)
                changePeriod(-1, month: month)
                Button("今天") {
                    showFuture = false
                    selection = today
                    expanded = false
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(Cinema.accent)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("回到今天")
                changePeriod(1, month: month)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 7), spacing: 4) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { title in
                    Text(title).font(.caption).foregroundStyle(Cinema.quiet).accessibilityHidden(true)
                }
                ForEach(BroadcastDay.days(around: selection, month: month), id: \.self) { date in
                    day(date, rows: byDay[date] ?? [], month: month)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .padding(.bottom, 8)
            Rectangle().fill(Cinema.line).frame(height: 1).accessibilityHidden(true)
        }
        .buttonStyle(.plain)
    }

    private func changePeriod(_ delta: Int, month: Bool) -> some View {
        Button {
            if let next = BroadcastDay.calendar.date(byAdding: month ? .month : .weekOfYear,
                                                      value: delta, to: selection) {
                showFuture = false
                selection = next
            }
        } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.subheadline.weight(.medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(month ? (delta < 0 ? "上个月" : "下个月") : (delta < 0 ? "上一周" : "下一周"))
    }

    private func day(_ date: Date, rows: [CalendarEntry], month: Bool) -> some View {
        let count = rows.count
        let cal = BroadcastDay.calendar
        let picked = date == selection
        let isToday = date == today
        let outside = month && !cal.isDate(date, equalTo: selection, toGranularity: .month)
        return Button {
            showFuture = false
            selection = date
            if expanded {
                withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded = false }
            }
        } label: {
            VStack(spacing: 3) {
                Text("\(cal.component(.day, from: date))")
                    .font(.body.weight(isToday || picked ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(picked ? Cinema.paper : isToday ? Cinema.accent : Cinema.ink)
                    .frame(maxWidth: 36, minHeight: 36)
                    .background(picked ? Cinema.ink : .clear, in: Circle())
                    .overlay { if isToday && !picked { Circle().stroke(Cinema.accent.opacity(0.65)) } }
                HStack(spacing: 3) {
                    if rows.contains(where: { !$0.film.isTV }) { CalendarDot(tv: false) }
                    if rows.contains(where: { $0.film.isTV }) { CalendarDot(tv: true) }
                }
                .frame(height: 5)
            }
            .opacity(outside && !isToday && count == 0 ? 0.45 : 1)
            .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
        }
        .accessibilityLabel("\(isToday ? "今天，" : "")\(BroadcastDay.label(date))，周\(weekday(date))")
        .accessibilityValue("\(count) 条日程")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func weekday(_ date: Date) -> String {
        ["日", "一", "二", "三", "四", "五", "六"][BroadcastDay.calendar.component(.weekday, from: date) - 1]
    }

    private var updated: String {
        guard let raw = feed?.updated else { return "尚未生成" }
        return String(raw.prefix(16)).replacingOccurrences(of: "T", with: " ")
    }

    private var updateMessage: String {
        var lines = ["上次保存　\(updated)"]
        if let next = feed?.nextUpdate {
            lines.append("下次更新　" + next.replacingOccurrences(of: "T", with: " "))
        }
        if outdated { lines.append(feed?.partial == true ? "部分排期未更新" : "排期尚未更新") }
        return lines.joined(separator: "\n")
    }

    private var updateButton: some View {
        Button { showUpdate = true } label: {
            Label(outdated ? "使用上次保存的排期" : "上次保存  " + updated,
                  systemImage: outdated ? "clock" : "checkmark.circle")
                .font(.caption).foregroundStyle(outdated ? Cinema.accent : Cinema.quiet).frame(minHeight: 44)
        }
    }

    private var rangePicker: some View {
        Menu {
            Picker("未来天数", selection: $span) {
                ForEach(CalendarEntry.ranges, id: \.self) { days in Text("未来 \(days) 天").tag(days) }
            }
        } label: {
            HStack(spacing: 5) { Text("未来 \(span) 天"); Image(systemName: "chevron.down") }
                .font(.subheadline).frame(minHeight: 44)
        }
        .foregroundStyle(Cinema.accent)
    }

    @ViewBuilder private var agenda: some View {
        let end = BroadcastDay.calendar.date(byAdding: .day, value: span, to: today) ?? today
        let current = entries.filter { showFuture ? $0.date >= today && $0.date < end : $0.date == selection }
        HStack(spacing: 7) {
            if showFuture {
                Button { showFuture = false } label: { Label("单日", systemImage: "chevron.left") }
                    .font(.subheadline).frame(minHeight: 44)
                CalendarRule()
                rangePicker
            } else {
                Text(selection == today ? "今天" : BroadcastDay.label(selection))
                    .font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                Text((selection == today ? BroadcastDay.label(selection) + " · " : "") + "周" + weekday(selection))
                    .font(.caption).foregroundStyle(Cinema.quiet)
                CalendarRule()
                if !current.isEmpty && !typeSize.isAccessibilitySize {
                    Text("\(current.count) 项日程").font(.caption).foregroundStyle(Cinema.quiet)
                }
            }
            if snapshot {
                Button { showUpdate = true } label: {
                    Image(systemName: outdated ? "clock" : "info.circle")
                        .foregroundStyle(outdated ? Cinema.accent : Cinema.quiet).frame(width: 44, height: 44)
                }.accessibilityLabel("查看排期更新")
            }
            if canSync {
                Button { sync.open() } label: {
                    Image(systemName: "calendar.badge.clock")
                        .foregroundStyle(Cinema.accent).frame(width: 44, height: 44)
                }
                .accessibilityLabel("同步到日历")
                .accessibilityIdentifier("following.sync")
            }
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
        .padding(.bottom, 6)
        if canSync && !sync.presented {
            if sync.saving {
                CinemaLoading("正在保存提醒").padding(.bottom, 8)
            } else if let error = sync.error, let session {
                ServerNotice(message: error) { await sync.load(session.api) }
            }
        }
        if !current.isEmpty {
            if showFuture {
                ForEach(current.prefix(6)) { row in entry(row, dated: true) }
                more(current.dropFirst(6))
            } else {
                let feature = CalendarEntry.featured(current)
                if let feature {
                    if let session { featuredCard(feature, session: session) }
                    else { entry(feature, feature: true) }
                }
                ForEach(current.filter { $0.id != feature?.id }) { row in entry(row) }
            }
        } else if !incomplete && (!canFollow || store.errorMessage == nil) {
            if loading || (canFollow && (store.isLoadingSchedule || store.isLoading)) {
                CinemaLoading("正在读取日程").frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                Text(emptyLabel).foregroundStyle(Cinema.quiet).font(.subheadline).padding(.vertical, 16)
                if let resetFilters {
                    Button("重置筛选", action: resetFilters).foregroundStyle(Cinema.accent)
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
        }
        if incomplete {
            Button("部分日程暂不可用，重试") {
                refresh()
                if canFollow { Task { await store.load(refresh: true) } }
            }
            .disabled(loading || store.isLoadingSchedule)
            .foregroundStyle(Cinema.accent).font(.subheadline).frame(minHeight: 44)
        }
    }

    private var emptyLabel: String {
        if snapshot, feed?.updated == nil, feed?.partial == true { return "排期暂不可用，服务器将自动重试" }
        if !showFuture, let start = feed?.start, let end = feed?.end,
           !(start...end).contains(BroadcastDay.iso(selection)) { return "当天超出已保存的公开排期范围" }
        return only ? "暂无已订阅的日程" : "暂无符合条件的日程"
    }

    @ViewBuilder private func remind(_ row: CalendarEntry) -> some View {
        if canSync, let session, let id = row.reminderID() {
            let checked = sync.settings?.included.contains(id) == true
            HStack(spacing: 0) {
                Button {
                    Task { await sync.change(session.api, action: "set", id: id, enabled: !checked) }
                } label: {
                    reminderIcon(checked)
                }
                .accessibilityLabel((checked ? "取消提醒" : "提醒我") + " · " + row.film.title)
                .disabled(sync.saving || sync.settings == nil)
                Menu {
                    if row.film.isTV, let season = row.reminderID(season: true) {
                        let tracked = sync.settings?.items.contains { $0.id == season } == true
                        Button(tracked ? "取消整季提醒" : "提醒我整季") {
                            Task { await sync.change(session.api, action: "set", id: season, enabled: !tracked) }
                        }.disabled(sync.settings == nil || sync.saving)
                    }
                    Button("同步到日历") { sync.open() }
                    Button(saved.contains(row.id) ? "已单独保存" : "单独保存到系统日历") {
                        reminder = row
                    }.disabled(saved.contains(row.id))
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).foregroundStyle(Cinema.ink)
                }
                .accessibilityLabel("更多提醒选项 · " + row.film.title)
            }
        } else {
            Button { reminder = row } label: { reminderIcon(saved.contains(row.id)) }
                .accessibilityLabel((saved.contains(row.id) ? "已设提醒" : "提醒我") + " · " + row.film.title)
                .disabled(saved.contains(row.id))
        }
    }

    private func reminderIcon(_ checked: Bool) -> some View {
        Image(systemName: checked ? "calendar.badge.checkmark" : "calendar.badge.plus")
            .foregroundStyle(checked ? Cinema.accent : Cinema.ink)
            .frame(width: 44, height: 44)
    }

    private func featuredCard(_ row: CalendarEntry, session: CompanionSession) -> some View {
        let source = CoverSource(path: row.film.art, poster: row.film.image)
        let request = CoverRequest(source: source, pixels: pixels, framed: false)
        let frame = cover.frame(row, source: source)
        let neighbours = [1, -1].compactMap { offset -> CoverSource? in
            guard let day = BroadcastDay.calendar.date(byAdding: .day, value: offset, to: selection),
                  let other = CalendarEntry.featured(entries.filter { $0.date == day }) else { return nil }
            return CoverSource(path: other.film.art, poster: other.film.image)
        }
        return CoverLayers(identity: frame.source.identity) {
            entry(frame.value, feature: true, prepared: frame)
        }
        .coverInteraction(frame.source.identity == source.identity)
        .onGeometryChange(for: Int.self) { [scale] in BackdropSize.pixels($0.size, scale: scale) } action: { pixels = $0 }
        .task(id: request) {
            guard pixels > 0 else { return }
            await cover.present(row, request: request, session: session)
        }
        .preloadCovers(scenePhase == .active ? CoverArtwork.neighbours(neighbours, excluding: source) : [],
                       pixels: pixels, framed: false, session: session)
    }

    private func entry(_ row: CalendarEntry, feature: Bool = false, dated: Bool = false,
                       prepared: CoverFrame<CalendarEntry>? = nil) -> some View {
        let content = HStack(spacing: 10) {
            if dated {
                VStack(spacing: 3) {
                    Text("\(BroadcastDay.calendar.component(.month, from: row.date))/\(BroadcastDay.calendar.component(.day, from: row.date))")
                        .font(.footnote.weight(.semibold))
                    Text("周" + weekday(row.date)).font(.caption).foregroundStyle(Cinema.quiet)
                }.frame(minWidth: 40)
            }
            CalendarTile(row: row, baseURL: imageBaseURL, feature: feature, today: today,
                         canOpen: open != nil, upcoming: dated, prepared: prepared)
        }
        return HStack(spacing: 2) {
            if let open {
                Button { open(row.film) } label: { content }.buttonStyle(.plain)
            } else if dated {
                Button { selection = row.date } label: { content }.buttonStyle(.plain)
            } else { content }
            if !feature && snapshot && row.date > today { remind(row) }
        }
        .overlay(alignment: .topTrailing) {
            if feature && snapshot && row.date > today {
                remind(row).background(Cinema.paper.opacity(0.9), in: Capsule()).padding(8)
            }
        }
    }

    @ViewBuilder private func more(_ rest: ArraySlice<CalendarEntry>) -> some View {
        if !rest.isEmpty {
            CinemaDisclosureButton(expanded: $showMore, title: showMore ? "收起" : "查看其余 \(rest.count) 项")
            VStack(spacing: 0) {
                ForEach(rest) { row in entry(row, dated: true) }
            }.cinemaReveal(showMore)
        }
    }

    @ViewBuilder private var upcoming: some View {
        let later = entries.drop { $0.date <= selection }
        if snapshot || !later.isEmpty {
            HStack {
                Text("接下来").font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                CalendarRule()
                if snapshot {
                    Button {
                        selection = today
                        showMore = false
                        showFuture = true
                    } label: {
                        HStack(spacing: 4) { Text("未来 \(span) 天"); Image(systemName: "chevron.right") }
                            .foregroundStyle(Cinema.accent).font(.footnote).frame(minHeight: 44)
                    }
                }
            }.padding(.top, 14)
            ForEach(later.prefix(snapshot ? 2 : 8)) { row in entry(row, dated: true) }
            if !snapshot { more(later.dropFirst(8)) }
        }
    }
}

// The system editor owns confirmation and cancellation. Row 9 never reads the user's calendars.
private struct ReleaseReminder: UIViewControllerRepresentable {
    let row: CalendarEntry
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let editor = EKEventEditViewController()
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = row.film.title + " · " + row.label
        event.startDate = row.date
        event.endDate = BroadcastDay.calendar.date(byAdding: .day, value: 1, to: row.date)
        event.isAllDay = true
        event.addAlarm(EKAlarm(relativeOffset: -6 * 3600))
        editor.eventStore = store
        editor.event = event
        editor.editViewDelegate = context.coordinator
        return editor
    }

    func updateUIViewController(_ editor: EKEventEditViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, @preconcurrency EKEventEditViewDelegate {
        let parent: ReleaseReminder
        init(_ parent: ReleaseReminder) { self.parent = parent }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            if action == .saved { parent.saved() }
            parent.dismiss()
        }
    }
}

struct CalendarDot: View {
    let tv: Bool
    var body: some View {
        Circle().fill(tv ? Color.teal : Cinema.vermilion).frame(width: 5, height: 5).accessibilityHidden(true)
    }
}

private struct CalendarRule: View {
    var body: some View {
        GeometryReader { bounds in
            Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: bounds.size.width, y: 0)) }
                .stroke(Cinema.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }.frame(minWidth: 4, maxWidth: .infinity).frame(height: 1).layoutPriority(-1).accessibilityHidden(true)
    }
}

/// One response per detail screen, independent of the selected tab and library status.
struct MovieReleaseQuery: DynamicProperty {
    @State private var response: MovieReleaseSchedule.Response?
    @State private(set) var failed = false
    @State private(set) var retry = 0

    func schedule(for film: CompanionFilm, region: String) -> MovieReleaseSchedule? {
        let seed = film.releaseSchedule
        if let response { return response.schedule(preserving: seed, region: region) }
        guard let seed else { return nil }
        return MovieReleaseSchedule(dates: seed.dates, region: region, today: seed.today, status: seed.status)
    }

    func reload() {
        failed = false
        retry += 1
    }

    func load(_ mid: String?, session: CompanionSession) async {
        guard let mid, response == nil else { return }
        do {
            let data: MovieReleaseSchedule.Response = try await session.api.companion("films/MOV/\(mid)/releases")
            try Task.checkCancellation()
            response = data
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct MovieReleaseHint: View {
    let session: CompanionSession
    let film: CompanionFilm
    var releases = MovieReleaseQuery()

    var body: some View {
        let mid = session.movieReleases && film.type == "MOV" ? film.mediaID : nil
        Group {
            if let schedule = releases.schedule(for: film, region: session.tmdbRegion) {
                let upcoming = (schedule.digital ?? "") >= schedule.today
                ViewThatFits(in: .horizontal) {
                    Text(schedule.digitalHint()).fixedSize(horizontal: true, vertical: false)
                    Text(schedule.digitalHint(twoLines: true))
                }
                .font(.footnote.weight(upcoming ? .medium : .regular)).monospacedDigit()
                .foregroundStyle(upcoming ? Cinema.ink : Cinema.quiet)
            } else if mid != nil {
                if releases.failed {
                    Text("发行日程暂不可用").font(.footnote).foregroundStyle(Cinema.quiet)
                } else {
                    CinemaLoading("正在查询发行日程")
                }
            }
        }.task(id: mid) { await releases.load(mid, session: session) }
    }
}

struct MovieReleaseInfo: View {
    @Binding var expanded: Bool
    let schedule: MovieReleaseSchedule?
    let subscription: FilmSubscription?
    let checked: Bool
    let note: String?
    let failed: Bool
    let retry: () -> Void

    var body: some View {
        if let schedule {
            if let phase = schedule.overviewPhase {
                FilmReleaseTimeline(schedule: schedule, subscription: subscription, checked: checked, phase: phase,
                                    expanded: $expanded)
            }
        } else if let note {
            Label(note, systemImage: "calendar").font(.subheadline).foregroundStyle(Cinema.quiet).padding(.vertical, 10)
        } else if failed {
            Button("发行日程暂不可用，重试", action: retry).font(.subheadline).frame(minHeight: 44)
        } else {
            CinemaLoading("正在查询发行日程").padding(.vertical, 12)
        }
    }
}

struct FilmReleaseTimeline: View {
    let schedule: MovieReleaseSchedule
    let subscription: FilmSubscription?
    let checked: Bool
    let phase: MovieReleaseSchedule.Phase
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var paused: Bool { subscription?.state == "P" || subscription?.state == "Q" }
    private var status: String? {
        return MovieReleaseSchedule.detailStatus(schedule.status, paused: checked ? paused : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            toggle(phase)
            VStack(spacing: 12) {
                FilmReleaseColumns(schedule: schedule, region: schedule.region)
                if let status { Text(status).font(.footnote).foregroundStyle(Cinema.quiet) }
            }
            .padding(.top, 5).padding(.bottom, 20)
            .cinemaReveal(expanded)
            Divider()
        }.foregroundStyle(Cinema.ink)
    }

    private func toggle(_ current: MovieReleaseSchedule.Phase) -> some View {
        Button {
            withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded.toggle() }
        } label: {
            HStack(spacing: 7) {
                Text(expanded ? "发行日程" : current.name)
                    .font(.subheadline.weight(.medium))
                    .contentTransition(.identity)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if !expanded { summary(current).transition(.identity) }
                Image(systemName: "chevron.down").font(.caption2.bold())
                    .foregroundStyle(Cinema.quiet)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
        .accessibilityValue(expanded ? "已展开" : "已收起")
    }

    private func summary(_ current: MovieReleaseSchedule.Phase) -> some View {
        HStack(spacing: 6) {
            Text(schedule.dateLabel(current.day, full: true))
            if let countdown = current.countdown {
                Text("·").foregroundStyle(Cinema.quiet)
                Text(countdown).font(.footnote.weight(.medium)).foregroundStyle(Cinema.accent)
            }
        }
        .font(.subheadline).monospacedDigit()
        .multilineTextAlignment(.trailing)
        .minimumScaleFactor(0.82)
    }

}

struct FilmReleaseColumns: View {
    let schedule: MovieReleaseSchedule
    let region: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let current = schedule.phase(in: region)?.name
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
        layout {
            ForEach(CalendarEntry.formats, id: \.self) { format in
                column(format, current: format == current)
            }
        }
    }

    private func column(_ format: String, current: Bool) -> some View {
        let day = schedule.dates[region]?[format]
        let detail = schedule.columnDetail(format, in: region)
        let alignment: HorizontalAlignment = typeSize.isAccessibilitySize || format == "影院上映"
            ? .leading : format == "数字发行" ? .center : .trailing
        return VStack(alignment: alignment, spacing: 6) {
            HStack(spacing: 0) {
                Text(format)
                if let detail { Text(" · " + detail) }
            }
            .font(.footnote.weight(current ? .semibold : .regular))
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.78)
            if let date = BroadcastDay.parse(day) {
                let parts = BroadcastDay.calendar.dateComponents([.month, .day], from: date)
                let font = Font.custom(current ? "Baskerville-SemiBold" : "Baskerville", size: 22, relativeTo: .title2)
                let month = Text(String(parts.month ?? 0)).font(font)
                let number = Text(String(parts.day ?? 0)).font(font)
                Text("\(month) 月 \(number) 日")
                    .font(.footnote.weight(.medium))
                    .minimumScaleFactor(0.8)
            } else {
                Text("待定").font(.subheadline)
            }
        }
        .foregroundStyle(current ? (schedule.overviewPhase?.countdown == nil ? Cinema.ink : Cinema.accent) : Cinema.quiet)
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityElement(children: .combine)
    }
}

private struct CalendarTile: View {
    let row: CalendarEntry
    let baseURL: URL?
    let feature: Bool
    let today: Date
    var canOpen = true
    var upcoming = false
    var prepared: CoverFrame<CalendarEntry>?
    @ScaledMetric private var height: CGFloat = 164

    private var label: some View {
        HStack(spacing: 5) {
            CalendarDot(tv: row.film.isTV)
            Text(row.label).font(.caption).minimumScaleFactor(0.8)
        }
    }

    private var status: some View {
        Label(row.status.isEmpty ? "查看详情" : row.status,
              systemImage: row.status.isEmpty ? "arrow.up.right" : (row.searched || row.film.local == true) ? "checkmark.circle" : "bell.fill")
            .font(.caption).lineLimit(2).minimumScaleFactor(0.8)
    }

    var body: some View {
        Group {
            if feature {
                VStack(alignment: .leading, spacing: 5) {
                    label.foregroundStyle(row.film.isTV ? Color(red: 0.54, green: 0.92, blue: 0.9) : Color(red: 1, green: 0.65, blue: 0.48))
                    Text(row.film.title).font(Cinema.heading(18)).lineLimit(2)
                    HStack(spacing: 10) {
                        Text(row.date < today ? BroadcastDay.label(row.date) :
                            MovieReleaseSchedule.relative(BroadcastDay.iso(row.date), today: BroadcastDay.iso(today), cinema: false))
                            .font(.caption.weight(.semibold))
                        if canOpen || !row.status.isEmpty { status }
                    }
                }
                .foregroundStyle(.white).padding(11)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
                .background {
                    ZStack {
                        Color(white: 0.16)
                        if let still = prepared?.still {
                            GeometryReader { box in
                                Image(decorative: still.pixels, scale: 1).resizable().scaledToFill()
                                    .frame(width: box.size.width, height: box.size.height).clipped()
                            }
                        } else if prepared == nil || prepared?.settled == true {
                            HomeRemoteImage(path: prepared == nil ? row.film.art : row.film.image, baseURL: baseURL,
                                            isBackdrop: prepared == nil)
                        }
                        LinearGradient(colors: [.clear, .black.opacity(0.12), .black.opacity(0.88), .black.opacity(0.94)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 11))
            } else {
                HStack(spacing: 10) {
                    HomeRemoteImage(path: row.film.image?.nilIfEmpty ?? row.film.art, baseURL: baseURL)
                        .frame(width: 40, height: 56).clipShape(RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.film.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        label.foregroundStyle(Cinema.quiet)
                    }
                    Spacer(minLength: 0)
                    if !upcoming && !row.status.isEmpty { status.foregroundStyle(Cinema.quiet) }
                    if canOpen && !upcoming { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet) }
                }
                .padding(.vertical, 10)
                .overlay(alignment: .bottom) { Rectangle().fill(Cinema.line).frame(height: 0.5) }
            }
        }
        .multilineTextAlignment(.leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
