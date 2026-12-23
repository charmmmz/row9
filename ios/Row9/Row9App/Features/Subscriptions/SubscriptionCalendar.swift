import SwiftUI

struct SubscriptionCalendar: View {
    let store: SubscriptionsStore
    let imageBaseURL: URL?
    let entries: [CalendarEntry]
    let serverDay: Date?
    let loading, failed, only: Bool
    let refresh: () -> Void
    @Binding var selection: Date
    let open: ((CompanionFilm) -> Void)?
    @State private var expanded = false
    @State private var upcomingLimit = 8
    @State private var today = BroadcastDay.calendar.startOfDay(for: .now)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    private var incomplete: Bool { failed || store.scheduleFailures > 0 }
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
                            if wide { upcoming }
                        }.frame(width: wide ? min(406, space.size.width * 0.43) : nil)
                        VStack(alignment: .leading, spacing: 0) {
                            agenda
                            if !wide { upcoming }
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
                .refreshable { refresh(); await store.load(refresh: true) }
                .onChange(of: selection) {
                    upcomingLimit = 8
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

    @ViewBuilder private var agenda: some View {
        let current = entries.filter { $0.date == selection }
        let films = current.filter { !$0.film.isTV }.count
        let series = current.count - films
        let totals = [films > 0 ? "\(films) 部电影" : "", series > 0 ? "\(series) 集更新" : ""]
        HStack(spacing: 7) {
            Text(selection == today ? "今天" : BroadcastDay.label(selection))
                .font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
            Text((selection == today ? BroadcastDay.label(selection) + " · " : "") + "周" + weekday(selection))
                .font(.caption).foregroundStyle(Cinema.quiet)
            CalendarRule()
            Text(totals.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Cinema.quiet)
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
        .padding(.bottom, 12)
        if let first = current.first {
            let rest = current.dropFirst()
            let second = rest.first { $0.film.isTV != first.film.isTV } ?? rest.first
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                entry(first, feature: true)
                if let second { entry(second, feature: true) }
            }
            ForEach(rest.filter { $0.id != second?.id }) { row in entry(row, feature: false) }
        } else if !incomplete && store.errorMessage == nil {
            if loading || store.isLoadingSchedule || store.isLoading {
                CinemaLoading("正在读取日程").frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                Text(only ? "这天没有已订阅的日程" : "这天暂无日程")
                    .foregroundStyle(Cinema.quiet).font(.subheadline).padding(.vertical, 16)
            }
        }
        if incomplete {
            Button("部分日程暂不可用，重试") { refresh(); Task { await store.load(refresh: true) } }
                .disabled(loading || store.isLoadingSchedule)
                .foregroundStyle(Cinema.accent).font(.subheadline).frame(minHeight: 44)
        }
    }

    @ViewBuilder private func entry(_ row: CalendarEntry, feature: Bool) -> some View {
        let content = CalendarTile(row: row, baseURL: imageBaseURL, feature: feature, canOpen: open != nil)
        if let open {
            Button { open(row.film) } label: { content }.buttonStyle(.plain)
        } else {
            content
        }
    }

    @ViewBuilder private var upcoming: some View {
        let later = entries.drop { $0.date <= selection }
        if !later.isEmpty {
            HStack {
                Text("接下来").font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                CalendarRule()
            }.padding(.top, 22)
            ForEach(later.prefix(upcomingLimit)) { row in
                Button {
                    expanded = false
                    selection = row.date
                } label: {
                    HStack(spacing: 10) {
                        VStack(spacing: 2) {
                            Text("\(BroadcastDay.calendar.component(.month, from: row.date)) 月").font(.caption)
                            Text("\(BroadcastDay.calendar.component(.day, from: row.date))").font(Cinema.heading(21))
                        }.frame(minWidth: 36).foregroundStyle(Cinema.accent)
                        CalendarTile(row: row, baseURL: imageBaseURL, feature: false, upcoming: true)
                    }
                }.buttonStyle(.plain).accessibilityHint("查看当天更新")
            }
            if later.count > upcomingLimit {
                Button("查看更多日程") { upcomingLimit += 8 }.foregroundStyle(Cinema.accent).frame(minHeight: 44)
            }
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

private struct CalendarTile: View {
    let row: CalendarEntry
    let baseURL: URL?
    let feature: Bool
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
              systemImage: row.status.isEmpty ? "arrow.up.right" : row.searched ? "checkmark.circle" : "bell.fill")
            .font(.caption).lineLimit(2).minimumScaleFactor(0.8)
    }

    var body: some View {
        Group {
            if feature {
                VStack(alignment: .leading, spacing: 5) {
                    label.foregroundStyle(row.film.isTV ? Color(red: 0.54, green: 0.92, blue: 0.9) : Color(red: 1, green: 0.65, blue: 0.48))
                    Text(row.film.title).font(Cinema.heading(18)).lineLimit(2)
                    if canOpen || !row.status.isEmpty { status }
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
                    if canOpen { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet) }
                }
                .padding(.vertical, 10)
                .overlay(alignment: .bottom) { Rectangle().fill(Cinema.line).frame(height: 0.5) }
            }
        }
        .multilineTextAlignment(.leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
