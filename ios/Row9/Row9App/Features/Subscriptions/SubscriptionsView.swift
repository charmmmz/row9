import SwiftUI

struct SubscriptionsView: View {
    @State private var store: SubscriptionsStore
    @State private var isShowingAddSheet = false
    @State private var detail: CompanionFilm?
    private let companion: CompanionSession?

    private let imageBaseURL: URL?
    @Environment(\.scenePhase) private var phase
    @State private var selectedDay = BroadcastDay.calendar.startOfDay(for: .now)
    @State private var filter = "schedule"
    @State private var calendarKind = "all"
    @State private var movieQuery = ""
    private var movieTerm: String { movieQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canLookUpMovies: Bool {
        filter == "schedule" && snapshot && companion?.movieReleases == true && companion?.can("资源搜索") == true
    }
    @State private var region = "US"
    @State private var releaseFormat = ""
    @State private var showFilters = false
    @State private var subscriptionKind = "all"
    @State private var onlySubscribed = false
    @State private var month: CalendarMonth?
    @State private var loadedMonth = ""
    @State private var retry = 0
    @State private var failed = false
    @State private var busy = false
    @State private var history = false
    private enum RefreshPhase { case idle, starting, waiting }
    private struct RefreshStatus: Decodable { let refreshing: Bool }
    @State private var refreshPhase = RefreshPhase.idle
    @State private var refreshNote: String?
    private var snapshot: Bool { companion?.calendarSnapshot == true }
    private var enabled: Bool { snapshot || companion?.releaseCalendar == true }
    private var canFollow: Bool { !snapshot || companion?.can("订阅管理") == true }
    private var canAdd: Bool { canFollow && (!enabled || companion?.subscriptionSettings == true) }
    private var monthKey: String { snapshot ? "agenda" : String(BroadcastDay.iso(selectedDay).prefix(7)) }
    private var feed: CalendarMonth? { enabled && loadedMonth == monthKey ? month : nil }
    private var entries: [CalendarEntry] {
        CalendarEntry.merge(month: feed, scheduled: canFollow ? store.events : [], movies: canFollow ? store.movies : [],
                            shows: canFollow ? store.tvShows : [], kind: calendarKind,
                            only: canFollow && onlySubscribed, digitalOnly: enabled,
                            region: snapshot ? region : "GLOBAL", format: snapshot ? releaseFormat : "")
    }
    private var missing: [SubscriptionItem] {
        store.tvShows.filter { !$0.upgrading && ($0.missingEpisodes ?? 0) > 0 }
    }

    init(api: SubscriptionsAPI, imageBaseURL: URL? = nil, companion: CompanionSession? = nil) {
        _store = State(initialValue: SubscriptionsStore(api: api))
        self.imageBaseURL = imageBaseURL
        self.companion = companion
    }

    @ViewBuilder var body: some View {
        if let issue = companion?.initialConnectionIssue, store.errorMessage != nil,
           store.movies.isEmpty, store.tvShows.isEmpty, feed == nil {
            ServerUnavailableView(issue: issue)
        } else {
            calendar
        }
    }

    private var calendar: some View {
        content
            .task(id: "\(snapshot)-\(canFollow)-\(companion?.changes ?? 0)-\(companion?.legacy == true)") {
                guard companion == nil || companion?.permissions != nil || companion?.legacy == true else { return }
                store.useSnapshot = snapshot
                if canFollow { await store.load() }
                else { filter = "schedule"; history = false }
            }
            .task(id: "\(enabled)-\(monthKey)-\(retry)-\(companion?.changes ?? 0)-\(history)") {
                await refreshCalendar()
            }
            .onChange(of: phase) { _, value in
                if value == .active { retry += 1 }
            }
            .onChange(of: filter) { history = false }
            .onChange(of: calendarKind) { if calendarKind != "MOV" { releaseFormat = "" } }
            .sheet(isPresented: $showFilters) { filterSheet }
            .sheet(isPresented: $isShowingAddSheet) { addSheet }
            .sheet(item: $detail) { film in
                if let companion {
                    MovieSheet(session: companion, film: film, initialSection: .calendar(film),
                               size: !film.isTV && (film.releaseSchedule != nil || film.calendarNote != nil) ? .medium : .large)
                }
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("日历").font(Cinema.heading()).accessibilityAddTraits(.isHeader)
                Spacer()
                if filter == "schedule", snapshot, feed?.canRefresh == true {
                    Button(action: startRefresh) {
                        Group {
                            if refreshPhase == .idle {
                                Image(systemName: "arrow.clockwise")
                            } else {
                                CinemaLoading("正在刷新排期", iconOnly: true)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background(Cinema.ink.opacity(0.08), in: Circle())
                    }
                    .foregroundStyle(Cinema.ink)
                    .disabled(refreshPhase != .idle)
                    .accessibilityLabel(refreshPhase == .idle ? "立即刷新" : "正在刷新排期")
                    .accessibilityHint("重新获取电影和剧集排期")
                }
                if canAdd {
                    Button { isShowingAddSheet = true } label: {
                        Image(systemName: "plus").frame(width: 44, height: 44)
                            .foregroundStyle(Cinema.paper).background(Cinema.ink, in: Circle())
                    }.accessibilityLabel("添加订阅")
                }
            }.padding(.horizontal, 18).padding(.top, 8)
            if canFollow {
                CinemaFilter(items: [("schedule", "日程"), ("all","订阅 \(store.movies.count + store.tvShows.count)"),
                                 ("missing","缺集 \(missing.reduce(0) { $0 + ($1.missingEpisodes ?? 0) })")],
                         selection: $filter)
                .padding(.horizontal, 18).padding(.bottom, 6)
            }
            Divider().padding(.horizontal, 18)
            if filter == "schedule", let refreshNote {
                HStack {
                    Text(refreshNote).font(.subheadline).foregroundStyle(Cinema.quiet)
                    Spacer()
                    Button { self.refreshNote = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("关闭刷新提示")
                }.padding(.horizontal, 18)
            }
            if canLookUpMovies {
                CompanionField(text: $movieQuery, placeholder: "搜索电影，查看发行日期")
                    .padding(.top, 6)
            }
            if canLookUpMovies, !movieTerm.isEmpty, let companion {
                CalendarMovieSearch(session: companion, term: movieTerm, updated: feed?.updated) { detail = $0 }
                    .id(movieTerm)
            } else {
                scheduleContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Cinema.ink)
        .background(Cinema.paper.ignoresSafeArea())
    }

    @ViewBuilder private var scheduleContent: some View {
        if filter != "missing" { tools }
        if canFollow, let message = store.errorMessage {
            ServerNotice(message: message) { await store.load(refresh: true) }
                .padding(.horizontal, 18)
        }
        if filter == "schedule" || !canFollow {
            SubscriptionCalendar(store: store, imageBaseURL: imageBaseURL, entries: entries, snapshot: snapshot,
                                 feed: feed, canFollow: canFollow,
                                 serverDay: feed.flatMap { BroadcastDay.parse($0.today) },
                                 loading: busy, failed: failed || (!snapshot && !onlySubscribed && feed?.partial == true),
                                 only: onlySubscribed, refresh: { retry += 1 },
                                 selection: $selectedDay, open: calendarAction, resetFilters: resetFilters)
        } else if history {
            historyList
        } else if shows.isEmpty && movies.isEmpty {
            ScrollView {
                if store.isLoading {
                    CinemaLoading("正在加载订阅").frame(maxWidth: .infinity).padding(.top, 44)
                } else if store.errorMessage == nil {
                    if filter == "missing" {
                        SubscriptionEmpty(title: "没有缺集", symbol: "checkmark.circle", text: "当前没有需要补齐的剧集。")
                    } else {
                        SubscriptionEmpty(title: subscriptionKind == "TV" ? "暂无剧集订阅" : subscriptionKind == "MOV" ? "暂无电影订阅" : "暂无订阅",
                                          symbol: "bookmark", text: canAdd ? "添加想追的电影或剧集。" : "",
                                          add: canAdd ? { isShowingAddSheet = true } : nil)
                    }
                }
            }
            .refreshable { await store.load(refresh: true) }
        } else {
            List {
                if !movies.isEmpty { rows(movies, kind: .movie) }
                if !shows.isEmpty { rows(shows, kind: .tv) }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .refreshable { await store.load(refresh: true) }
        }
    }

    @ViewBuilder private var addSheet: some View {
        if let companion, companion.subscriptionSettings {
            FilmBrowser(session: companion, library: false, onSubscribed: { isShowingAddSheet = false })
        } else {
            AddSubscriptionSheet { request in Task { await store.add(request) } }
        }
    }

    private var resetFilters: (() -> Void)? {
        guard snapshot && (onlySubscribed || calendarKind != "all" || region != "US") else { return nil }
        return {
            onlySubscribed = false
            region = "US"
            calendarKind = "all"
            releaseFormat = ""
        }
    }

    private var calendarAction: ((CompanionFilm) -> Void)? {
        guard enabled || companion?.subscriptionSettings == true else { return nil }
        return { detail = $0 }
    }

    private func startRefresh() {
        guard let companion, feed?.canRefresh == true, refreshPhase == .idle else { return }
        refreshPhase = .starting
        refreshNote = nil
        Task {
            do {
                let _: RefreshStatus = try await companion.api.companion("following/agenda/refresh", body: [:])
                refreshPhase = .waiting
                retry += 1
            } catch {
                refreshPhase = .idle
                refreshNote = "未能确认排期刷新，请稍后重试"
            }
        }
    }

    private func refreshCalendar() async {
        guard let companion, enabled else { month = nil; busy = false; failed = false; return }
        let key = monthKey
        let waiting = refreshPhase == .waiting
        let previous = feed?.updated
        busy = !waiting
        failed = false
        defer {
            if !Task.isCancelled {
                busy = false
                if waiting { refreshPhase = .idle }
            }
        }
        do {
            if waiting {
                while true {
                    let status: RefreshStatus = try await companion.api.companion("following/agenda/refresh")
                    if !status.refreshing { break }
                    try await Task.sleep(for: .seconds(3))
                }
            }
            for _ in 0..<40 {
                var query = ["history": history ? "1" : "0"]
                if !snapshot { query["month"] = key }
                let result: CalendarMonth = try await companion.api.companion(
                    snapshot ? "following/agenda" : "following/calendar", query: query)
                try Task.checkCancellation()
                guard key == monthKey else { return }
                loadedMonth = key
                month = result
                if snapshot && canFollow { store.applySchedule(result.schedules ?? [:]) }
                if waiting { refreshNote = result.refreshMessage(previous: previous) }
                if !result.pending || history { return }
                try await Task.sleep(for: .seconds(snapshot ? 10 : 3))
            }
            failed = true
        } catch { if !Task.isCancelled { failed = true } }
    }

    private var tools: some View {
        let schedule = filter == "schedule"
        let selected = schedule ? $calendarKind : $subscriptionKind
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                if history { Text("执行历史").font(Cinema.heading(21)) } else { types(selected) }
                Spacer(minLength: 0)
                toolButton(schedule)
            }
            VStack(alignment: .leading, spacing: 0) {
                if !history { types(selected) }
                toolButton(schedule)
            }
        }
        .padding(.horizontal, 18).padding(.top, 6)
    }

    private func types(_ selected: Binding<String>) -> some View {
        HStack(spacing: 0) {
            ForEach(["all", "MOV", "TV"], id: \.self) { type in
                Button { selected.wrappedValue = type } label: {
                    HStack(spacing: 5) {
                        if type != "all" { CalendarDot(tv: type == "TV") }
                        Text(type == "all" ? "全部" : type == "MOV" ? "电影" : "剧集")
                    }
                    .foregroundStyle(type == selected.wrappedValue ? Cinema.paper : Cinema.quiet)
                    .font(.footnote.weight(.medium)).padding(.horizontal, 11).frame(height: 30)
                    .background(type == selected.wrappedValue ? Cinema.ink : .clear, in: Capsule())
                    .frame(minHeight: 44)
                }.accessibilityAddTraits(type == selected.wrappedValue ? .isSelected : [])
            }
        }
        .fixedSize().padding(.horizontal, 3)
        .background { Capsule().fill(Cinema.wash).frame(height: 36) }
        .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private func toolButton(_ schedule: Bool) -> some View {
        if snapshot && schedule {
            HStack(spacing: 0) {
                if canFollow && companion?.can("探索") == true {
                    Button { onlySubscribed.toggle() } label: {
                        Image(systemName: onlySubscribed ? "bell.fill" : "bell")
                            .foregroundStyle(onlySubscribed ? Cinema.accent : Cinema.quiet)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("只看已订阅")
                    .accessibilityAddTraits(onlySubscribed ? .isSelected : [])
                }
                if calendarKind != "TV" {
                    Button { showFilters = true } label: {
                        HStack(spacing: 5) {
                            Text(CalendarEntry.markets[region] ?? region)
                            Image(systemName: "slider.horizontal.3")
                        }
                        .font(.footnote).foregroundStyle(releaseFormat.isEmpty ? Cinema.quiet : Cinema.accent)
                        .frame(minHeight: 44)
                    }
                    .accessibilityLabel("筛选日程")
                    .accessibilityValue([CalendarEntry.markets[region] ?? region, releaseFormat].joined(separator: " "))
                }
            }.fixedSize(horizontal: true, vertical: false)
        } else if enabled && schedule && companion?.can("探索") == true {
            Button { onlySubscribed.toggle() } label: {
                Label("只看已订阅", systemImage: onlySubscribed ? "bell.fill" : "bell")
                    .foregroundStyle(onlySubscribed ? Cinema.accent : Cinema.quiet).font(.footnote).frame(minHeight: 44)
            }.accessibilityAddTraits(onlySubscribed ? .isSelected : [])
        } else if enabled && !schedule {
            Button { history.toggle() } label: {
                Label(history ? "返回订阅" : "执行历史", systemImage: history ? "chevron.left" : "clock.arrow.circlepath")
                    .font(.footnote).foregroundStyle(Cinema.quiet).frame(minHeight: 44)
            }
        }
    }

    private var filterSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("电影发行地区", selection: $region) {
                        ForEach(CalendarEntry.regions, id: \.self) { code in
                            Text(CalendarEntry.markets[code] ?? code).tag(code)
                        }
                    }
                    Picker("发行类型", selection: $releaseFormat) {
                        Text("全部发行").tag("")
                        ForEach(CalendarEntry.formats, id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: releaseFormat) { calendarKind = releaseFormat.isEmpty ? "all" : "MOV" }
                    if canFollow && companion?.can("探索") == true { Toggle("只看已订阅", isOn: $onlySubscribed) }
                } footer: {
                    Text("地区仅筛选电影。已订阅电影仍按全球最早数字发行日自动搜索。")
                }
            }
            .navigationTitle("筛选日程").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { showFilters = false } }
        }
        .tint(Cinema.accent)
        .presentationDetents([.medium, .large])
    }

    private var historyList: some View {
        List {
            if failed {
                Button("读取失败，重试") { retry += 1 }
            } else if busy && month?.history.isEmpty != false {
                CinemaLoading("正在读取执行历史")
            } else if month?.history.isEmpty != false {
                Text("暂无执行记录")
            }
            ForEach(month?.history ?? []) { log in
                HStack(spacing: 12) {
                    HomeRemoteImage(path: log.image, baseURL: imageBaseURL)
                        .frame(width: 40, height: 56).clipShape(RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(log.title).font(.headline).lineLimit(2)
                        Text(log.label + " · " + log.time).font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                    Spacer(minLength: 0)
                    if let outcome = log.outcome { Text(outcome).font(.footnote).foregroundStyle(Cinema.quiet) }
                }.listRowBackground(Color.clear)
            }
        }.listStyle(.plain).scrollContentBackground(.hidden).background(Cinema.paper)
            .refreshable { retry += 1 }
    }

    private func open(_ item: SubscriptionItem, _ source: SubscriptionSource) {
        detail = CompanionFilm(subscription: item, source: source)
    }

    private var shows: [SubscriptionItem] {
        if filter == "missing" { return missing }
        if subscriptionKind == "MOV" { return [] }
        return store.tvShows
    }

    private var movies: [SubscriptionItem] {
        filter == "all" && subscriptionKind != "TV" ? store.movies : []
    }

    private func release(_ item: SubscriptionItem, movie: Bool) -> String? {
        guard movie && enabled else { return nil }
        guard let entry = store.events.first(where: { $0.source.isMovie && $0.item.id == item.id && $0.broadcast.label == "数字发行" }) else {
            return store.isLoadingSchedule ? nil : "数字发行日期待定"
        }
        let date = entry.broadcast.date
        let status = month?.searches.first { $0.tmdbid == item.tmdbID && $0.date == BroadcastDay.iso(date) }
        return [BroadcastDay.label(date) + "数字发行", status?.label].compactMap { $0 }.joined(separator: " · ")
    }

    private func rows(_ items: [SubscriptionItem], kind: AddSubscriptionRequest.MediaType) -> some View {
        Section(kind == .movie ? "电影" : "剧集") {
            ForEach(items) { item in
                Group {
                    if companion?.subscriptionSettings == true, let source = SubscriptionSource(item, kind: kind) {
                        Button { open(item, source) } label: {
                            SubscriptionRow(item: item, imageBaseURL: imageBaseURL, release: release(item, movie: kind == .movie))
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    } else {
                        SubscriptionRow(item: item, imageBaseURL: imageBaseURL, release: release(item, movie: kind == .movie))
                    }
                }
                    .listRowBackground(Color.clear)
                    .swipeActions(allowsFullSwipe: false) {
                        Button("取消订阅", role: .destructive) {
                            Task { await store.remove(item, mediaType: kind) }
                        }
                    }
            }
        }
    }
}

struct SubscriptionEmpty: View {
    let title: String
    let symbol: String
    let text: String
    var add: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light))
                .foregroundStyle(Cinema.accent).accessibilityHidden(true).padding(.bottom, 6)
            Text(title).font(Cinema.heading(23))
            Text(text).font(.subheadline).foregroundStyle(Cinema.quiet)
            if let add {
                Button(action: add) {
                    Label("添加订阅", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Cinema.ink)
                        .padding(.horizontal, 20).frame(minHeight: 44)
                        .background(Cinema.wash, in: Capsule())
                }.buttonStyle(.plain).padding(.top, 10)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16).padding(.vertical, 46)
    }
}

private struct SubscriptionRow: View {
    let item: SubscriptionItem
    let imageBaseURL: URL?
    let release: String?

    var body: some View {
        HStack(spacing: 14) {
            HomeRemoteImage(path: item.posterPath, baseURL: imageBaseURL)
                .frame(width: 56, height: 79).clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 7) {
                Text(item.name).font(.headline).lineLimit(2)
                Text(subtitle).font(.subheadline).foregroundStyle(Cinema.quiet)
                if let progress = item.progress {
                    HStack {
                        ProgressView(value: Double(progress.completed), total: Double(progress.total))
                        Text("\(progress.completed) / \(progress.total)").font(.caption.monospacedDigit())
                    }
                }
            }
        }.padding(.vertical, 6)
    }

    private var subtitle: String {
        var parts = [release ?? item.year].compactMap { $0?.nilIfEmpty }
        if let season = item.season?.nilIfEmpty {
            parts.append(season.uppercased().hasPrefix("S") ? season : "S" + season)
            if item.firstEpisode > 1 { parts.append("第 \(item.firstEpisode) 集起") }
        }
        if item.isPaused {
            parts.append("订阅已暂停")
        } else if item.upgrading {
            parts.append("洗版中")
        } else if let missing = item.missingEpisodes {
            parts.append(missing > 0 ? "缺 \(missing) 集" : "已收齐")
        } else if let state = item.state?.nilIfEmpty, state.count > 1 { parts.append(state) }
        return parts.joined(separator: " · ")
    }
}

private struct AddSubscriptionSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var mediaType: AddSubscriptionRequest.MediaType = .movie
    @State private var name = ""
    @State private var year = ""
    @State private var keyword = ""
    @State private var season = 1

    let onSave: (AddSubscriptionRequest) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $mediaType) {
                        Text("电影").tag(AddSubscriptionRequest.MediaType.movie)
                        Text("剧集").tag(AddSubscriptionRequest.MediaType.tv)
                    }
                    .pickerStyle(.segmented)

                    TextField("片名", text: $name)
                    TextField("年份", text: $year)
                        .keyboardType(.numberPad)
                    TextField("关键词", text: $keyword)

                    if mediaType == .tv {
                        Stepper("第 \(season) 季", value: $season, in: 1...99)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(.clear)
            .navigationTitle("添加订阅")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(
                            AddSubscriptionRequest(
                                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                mediaType: mediaType,
                                year: emptyToNil(year),
                                keyword: emptyToNil(keyword),
                                season: mediaType == .tv ? season : nil,
                                mediaID: nil
                            )
                        )
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func emptyToNil(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct CalendarMovieSearch: View {
    let session: CompanionSession
    let term: String
    let updated: String?
    let open: (CompanionFilm) -> Void

    @State private var items: [CompanionFilm] = []
    @State private var limit = 5
    @State private var page = 1
    @State private var more = false
    @State private var loading = true
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("数字发行日仅供参考，资源可能更晚出现。")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
                ForEach(items.prefix(limit)) { film in
                    Button { open(film) } label: {
                        HStack(spacing: 12) {
                            HomeAuthenticatedRemoteImage(path: film.image, baseURL: session.api.baseURL, api: session.api)
                                .frame(width: 46, height: 69).clipShape(RoundedRectangle(cornerRadius: 6))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(filmLine(film.title, film.released)).font(.headline)
                                MovieReleaseHint(session: session, film: film)
                                    .id(updated)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Cinema.quiet)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
                if loading {
                    CinemaLoading("正在搜索电影")
                } else if failed {
                    Button("暂时无法搜索电影，重试") { retry += 1 }.frame(minHeight: 44)
                } else if limit < items.count || more {
                    Button("更多电影") {
                        if limit >= items.count { page += 1 }
                        limit += 5
                    }.frame(maxWidth: .infinity, minHeight: 44)
                } else if items.isEmpty {
                    Text("没有找到相关电影，试试原名或在片名后加上（年份）。").foregroundStyle(Cinema.quiet)
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: "\(page)-\(retry)") {
            loading = true
            failed = false
            do {
                if page == 1 { try await Task.sleep(for: .milliseconds(450)) }
                let response: CompanionPage = try await session.api.companion(
                    "following/agenda/search", query: ["q": term, "page": String(page)])
                try Task.checkCancellation()
                var seen = Set(items.map(\.id))
                items.append(contentsOf: response.items.filter { seen.insert($0.id).inserted })
                more = response.more == true
            } catch {
                if Task.isCancelled { return }
                failed = true
            }
            loading = false
        }
    }
}
