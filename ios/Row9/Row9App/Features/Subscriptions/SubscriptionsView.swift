import SwiftUI

struct SubscriptionsView: View {
    @State private var store: SubscriptionsStore
    @State private var isShowingAddSheet = false
    @State private var detail: CompanionFilm?
    private let companion: CompanionSession?

    private let imageBaseURL: URL?
    @State private var filter = "schedule"
    @State private var selectedDay = BroadcastDay.calendar.startOfDay(for: .now)

    init(api: SubscriptionsAPI, imageBaseURL: URL? = nil, companion: CompanionSession? = nil) {
        _store = State(initialValue: SubscriptionsStore(api: api))
        self.imageBaseURL = imageBaseURL
        self.companion = companion
    }

    var body: some View {
        content
            .task(id: companion?.changes) { await store.load() }
            .sheet(isPresented: $isShowingAddSheet) { addSheet }
            .sheet(item: $detail) { film in
                if let companion { MovieSheet(session: companion, film: film) }
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionHeading(title: "追更", eyebrow: "我的订阅", detail: "\(store.movies.count + store.tvShows.count) 部")
                Button { isShowingAddSheet = true } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                        .foregroundStyle(Cinema.paper).background(Cinema.ink, in: Circle())
                }.accessibilityLabel("添加订阅")
            }.padding(18)
            CinemaFilter(items: [("schedule", "日程"), ("all","全部"), ("missing","缺集"), ("tv","剧集"), ("movies","电影")],
                         selection: $filter)
                .padding(.horizontal, 18)
            if let message = store.errorMessage {
                HStack {
                    Text(message).foregroundStyle(Cinema.accent)
                    Spacer()
                    Button("重试") { Task { await store.load(refresh: true) } }.disabled(store.isLoading)
                }
                .font(.subheadline).padding(.horizontal, 18).frame(minHeight: 44)
            }
            if filter == "schedule" {
                SubscriptionCalendar(store: store, imageBaseURL: imageBaseURL,
                                     add: { isShowingAddSheet = true }, showAll: { filter = "all" },
                                     selection: $selectedDay, open: calendarAction)
            } else if shows.isEmpty && movies.isEmpty {
                ScrollView {
                    if store.isLoading {
                        CinemaLoading("正在加载订阅").frame(maxWidth: .infinity).padding(.top, 44)
                    } else if store.errorMessage == nil {
                        if filter == "missing" {
                            SubscriptionEmpty(title: "没有缺集", symbol: "checkmark.circle", text: "当前没有需要补齐的剧集。")
                        } else {
                            SubscriptionEmpty(title: filter == "tv" ? "暂无剧集订阅" : filter == "movies" ? "暂无电影订阅" : "暂无订阅",
                                              symbol: "bookmark", text: "添加想追的电影或剧集。", add: { isShowingAddSheet = true })
                        }
                    }
                }
                .refreshable { await store.load(refresh: true) }
            } else {
                List {
                    if !shows.isEmpty { rows(shows, kind: .tv) }
                    if !movies.isEmpty { rows(movies, kind: .movie) }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .refreshable { await store.load(refresh: true) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Cinema.ink)
        .background(Cinema.paper.ignoresSafeArea())
    }

    @ViewBuilder private var addSheet: some View {
        if let companion, companion.subscriptionSettings {
            FilmBrowser(session: companion, library: false, onSubscribed: { isShowingAddSheet = false })
        } else {
            AddSubscriptionSheet { request in Task { await store.add(request) } }
        }
    }

    private var calendarAction: ((SubscriptionItem, SubscriptionSource) -> Void)? {
        guard companion?.subscriptionSettings == true else { return nil }
        return { item, source in open(item, source) }
    }

    private func open(_ item: SubscriptionItem, _ source: SubscriptionSource) {
        detail = CompanionFilm(subscription: item, source: source)
    }

    private var shows: [SubscriptionItem] {
        if filter == "movies" { return [] }
        if filter == "missing" { return store.tvShows.filter { !$0.upgrading && ($0.missingEpisodes ?? 0) > 0 } }
        return store.tvShows
    }

    private var movies: [SubscriptionItem] {
        filter == "all" || filter == "movies" ? store.movies : []
    }

    private func rows(_ items: [SubscriptionItem], kind: AddSubscriptionRequest.MediaType) -> some View {
        Section(kind == .movie ? "电影" : "剧集") {
            ForEach(items) { item in
                Group {
                    if companion?.subscriptionSettings == true, let source = SubscriptionSource(item, kind: kind) {
                        Button { open(item, source) } label: {
                            SubscriptionRow(item: item, imageBaseURL: imageBaseURL)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    } else {
                        SubscriptionRow(item: item, imageBaseURL: imageBaseURL)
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
        var parts = [item.year].compactMap { $0?.nilIfEmpty }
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
