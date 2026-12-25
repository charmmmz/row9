import SwiftUI
import EventKitUI

struct SubscriptionCalendar: View {
    let store: SubscriptionsStore
    let imageBaseURL: URL?
    let entries: [CalendarEntry]
    let snapshot: Bool
    let feed: CalendarMonth?
    let canFollow: Bool
    let serverDay: Date?
    let loading, failed, only: Bool
    let refresh: () -> Void
    @Binding var selection: Date
    let open: ((CompanionFilm) -> Void)?
    var resetFilters: (() -> Void)? = nil
    @State private var expanded = false
    @State private var showFuture = false
    @State private var showMore = false
    @State private var span = 45
    @State private var showUpdate = false
    @State private var reminder: CalendarEntry?
    @State private var saved: Set<String> = []
    @State private var today = BroadcastDay.calendar.startOfDay(for: .now)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    private var incomplete: Bool { failed || (canFollow && store.scheduleFailures > 0) }
    private var outdated: Bool { feed?.partial == true || feed?.stale == true }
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
        let info = outdated ? "部分日程未更新，将沿用上次可用的排期。" : "更新失败时保留上次排期。"
        let next = feed?.nextUpdate.map { "下次更新　" + $0.replacingOccurrences(of: "T", with: " ") + "\n" } ?? ""
        return "上次保存　\(updated)\n" + next + "每天凌晨 3 点按服务器时间更新。\n" + info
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
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
        .padding(.bottom, 6)
        if !current.isEmpty {
            if showFuture {
                ForEach(current.prefix(6)) { row in entry(row, dated: true) }
                more(current.dropFirst(6))
            } else {
                let feature = CalendarEntry.featured(current)
                if let feature { entry(feature, feature: true) }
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

    private func remind(_ row: CalendarEntry) -> some View {
        Button { reminder = row } label: {
            Image(systemName: saved.contains(row.id) ? "calendar.badge.checkmark" : "calendar.badge.plus")
                .foregroundStyle(saved.contains(row.id) ? Cinema.accent : Cinema.ink)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel((saved.contains(row.id) ? "已设提醒" : "提醒我") + " · " + row.film.title)
        .disabled(saved.contains(row.id))
    }

    private func entry(_ row: CalendarEntry, feature: Bool = false, dated: Bool = false) -> some View {
        let content = HStack(spacing: 10) {
            if dated {
                VStack(spacing: 3) {
                    Text("\(BroadcastDay.calendar.component(.month, from: row.date))/\(BroadcastDay.calendar.component(.day, from: row.date))")
                        .font(.footnote.weight(.semibold))
                    Text("周" + weekday(row.date)).font(.caption).foregroundStyle(Cinema.quiet)
                }.frame(minWidth: 40)
            }
            CalendarTile(row: row, baseURL: imageBaseURL, feature: feature, today: today, canOpen: open != nil, upcoming: dated)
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
                remind(row).background(Cinema.paper.opacity(0.9), in: Circle()).padding(8)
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
    var dashed = true

    var body: some View {
        GeometryReader { bounds in
            Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: bounds.size.width, y: 0)) }
                .stroke(Cinema.line, style: StrokeStyle(lineWidth: 1, dash: dashed ? [3, 3] : []))
        }.frame(minWidth: 4, maxWidth: .infinity).frame(height: 1).layoutPriority(-1).accessibilityHidden(true)
    }
}

struct FilmReleaseTimeline: View {
    let schedule: MovieReleaseSchedule
    let subscription: FilmSubscription?
    let checked: Bool
    @State private var market: String?
    @State private var expanded = true
    @Environment(\.dynamicTypeSize) private var typeSize

    private var region: String { market ?? schedule.region }
    private var dates: [String: String] { schedule.dates[region] ?? [:] }
    private var paused: Bool { subscription?.state == "P" || subscription?.state == "Q" }
    private var searching: Bool {
        (checked ? subscription != nil && !paused : schedule.activeSubscription) &&
            (schedule.digital ?? "") > schedule.today
    }
    private var note: String {
        let other = schedule.otherDigitalDate(in: region)
        var parts = [String]()
        if checked && ["", "已订阅", "订阅已暂停"].contains(schedule.status) {
            if subscription != nil { parts.append(paused ? "订阅已暂停" : "已订阅") }
        } else if !schedule.status.isEmpty { parts.append(schedule.status) }
        if let other { parts.append("全球最早数字发行 " + schedule.dateLabel(other, full: true)) }
        if searching { parts.append((other == nil ? "数字发行当天" : "当天") + "自动搜索 1 次") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 10) {
                Text("发行日程").font(Cinema.heading(18)).padding(.trailing, 22).frame(minHeight: 44)
                    .accessibilityHidden(true)
                    .overlay {
                        CinemaDisclosureButton(expanded: $expanded, title: "发行日程",
                                               alignment: .trailing, iconOnly: true, color: Cinema.quiet)
                    }
                CalendarRule()
                Menu {
                    Picker("电影发行地区", selection: Binding(get: { region }, set: { market = $0 })) {
                        ForEach(CalendarEntry.regions, id: \.self) { key in
                            Text(CalendarEntry.markets[key] ?? key).tag(key)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                        Text(CalendarEntry.markets[region] ?? region)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(.footnote).foregroundStyle(Cinema.quiet).frame(minHeight: 44)
                }.accessibilityLabel("电影发行地区").accessibilityValue(CalendarEntry.markets[region] ?? region)
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
            VStack(spacing: 7) {
                layout {
                    ForEach(CalendarEntry.formats, id: \.self) { format in
                        milestone(format, day: dates[format])
                    }
                }
                if !note.isEmpty {
                    HStack(spacing: 6) {
                        if searching { Image(systemName: "bell").accessibilityHidden(true) }
                        else if schedule.otherDigitalDate(in: region) != nil { Image(systemName: "globe").accessibilityHidden(true) }
                        Text(note)
                    }.font(.footnote).foregroundStyle(Cinema.quiet)
                }
            }.padding(.bottom, 5).cinemaReveal(expanded)
            if !expanded {
                let day = dates["数字发行"]
                HStack {
                    Text(day == nil ? "数字发行日期待定" : schedule.dateLabel(day, full: true) + " · 数字发行")
                    Spacer()
                    if let day {
                        Text(MovieReleaseSchedule.relative(day, today: schedule.today, cinema: false))
                            .foregroundStyle(Cinema.accent)
                    } else if let digital = schedule.digital {
                        Text("全球最早 " + schedule.dateLabel(digital, full: true)).foregroundStyle(Cinema.accent)
                    }
                }.font(.subheadline).transition(.identity)
            }
            Divider().padding(.top, 7)
        }.foregroundStyle(Cinema.ink).padding(.top, 8)
    }

    private func milestone(_ format: String, day: String?) -> some View {
        let active = schedule.nextFormat(in: region) == format
        let past = day.map { $0 < schedule.today } ?? false
        let tone = active ? Cinema.accent : Cinema.quiet
        let relative = MovieReleaseSchedule.relative(day, today: schedule.today, cinema: format == "影院上映")
        return VStack(spacing: 5) {
            Text(format).font(.footnote.weight(active ? .semibold : .regular))
            if !typeSize.isAccessibilitySize {
                ZStack {
                    HStack(spacing: 0) {
                        CalendarRule(dashed: day == nil || dates[format == "实体发行" ? "数字发行" : "影院上映"] == nil)
                            .opacity(format == "影院上映" ? 0 : 1)
                        CalendarRule(dashed: day == nil || dates[format == "影院上映" ? "数字发行" : "实体发行"] == nil)
                            .opacity(format == "实体发行" ? 0 : 1)
                    }
                    Circle().fill(past || active ? tone : Cinema.paper)
                        .stroke(tone, lineWidth: 1).frame(width: 8, height: 8)
                        .padding(4).background(Cinema.paper, in: Circle())
                        .overlay { if active { Circle().stroke(tone, lineWidth: 1.5) } }
                }.frame(height: 21).accessibilityHidden(true)
            }
            Text(schedule.dateLabel(day)).font(.subheadline.weight(.semibold))
                .monospacedDigit().foregroundStyle(day == nil || active ? tone : Cinema.ink)
                .minimumScaleFactor(0.8)
            if let day {
                Text(day.prefix(4) == schedule.today.prefix(4) ? relative : "\(day.prefix(4)) 年")
                    .font(.caption.weight(active ? .semibold : .regular))
            }
        }
        .foregroundStyle(tone)
        .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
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
                    HomeRemoteImage(path: row.film.art ?? row.film.image?.nilIfEmpty, baseURL: baseURL)
                        .background(Color(white: 0.16))
                        .overlay(LinearGradient(colors: [.clear, .black.opacity(0.12), .black.opacity(0.88), .black.opacity(0.94)],
                                                startPoint: .top, endPoint: .bottom))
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
