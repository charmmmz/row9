import SwiftUI

private extension WatchMode {
    func destination(series: Bool = false) -> String {
        let name = self == .plugin ? "Jellyfin「继续观看」" : label
        return series ? filmLine(name, self == .plugin ? "单集" : "整剧") : name
    }
}

extension WatchSnapshot {
    func oneTimeModes(for target: WatchTarget) -> [WatchMode] {
        let added = entries(for: target)
        return WatchMode.allCases.filter { mode in
            guard let choice = request(target, once: mode) else { return false }
            return choice.needsEpisode || !added.contains { $0.mode == mode }
        }
    }
}

struct FilmControlLabel: View {
    let title: String
    let symbol: String
    var selected = false
    var mediaServer: String?
    @ScaledMetric(relativeTo: .subheadline) private var icon: CGFloat = 21
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 7) {
            Group {
                if let mediaServer {
                    MediaServerBrandLabel(mediaServer: mediaServer, iconSize: icon).labelStyle(.iconOnly)
                } else {
                    Image(systemName: symbol)
                }
            }
            .font(.system(size: icon)).frame(height: icon + 3).accessibilityHidden(true)
            Text(title).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(selected ? Cinema.accent : Cinema.ink)
        .environment(\.colorScheme, typeSize.isAccessibilitySize ? scheme : .dark)
        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 64)
        .contentShape(Rectangle())
    }
}

struct WatchLaterButton: View {
    enum Placement: String { case detail, tonight, festival }

    let store: WatchLaterStore
    let target: WatchTarget
    let season: Int
    var placement = Placement.detail
    var inProgress = false
    @State private var showing = false
    @State private var pick: WatchRequest?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let state = store.snapshot
        let entries = state?.entries(for: target) ?? []
        let selected = !entries.isEmpty
        let retry = store.error != nil
        Button {
            if retry {
                Task { await store.reload() }
            } else if !selected, let request = state?.request(target) {
                choose(request)
            } else {
                showing = true
            }
        } label: {
            if placement != .detail {
                let compact = placement == .festival
                let label = compact ? (selected ? "已待播" : "待播") : (selected ? "已加入待播" : "加入待播")
                Label(retry ? "刷新待播" : label, systemImage: retry ? "arrow.clockwise" : selected ? "checkmark" : "plus")
                    .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, compact ? 14 : 18).frame(minHeight: 44)
                    .foregroundStyle(Cinema.paper)
                    .background(selected && !compact ? Cinema.accent : Cinema.ink, in: Capsule())
            } else if retry {
                FilmControlLabel(title: "刷新待播", symbol: "arrow.clockwise")
            } else {
                FilmControlLabel(title: selected ? "已加入" : inProgress ? "续播中" : "待播",
                                 symbol: selected ? "checkmark.circle.fill" : inProgress ? "play.circle" : "text.badge.plus",
                                 selected: selected)
            }
        }
        .accessibilityIdentifier(placement.rawValue + ".watchLater")
        .accessibilityLabel(retry ? "重新读取待播" : selected ? "已加入待播" : inProgress ? "续播中" : "待播")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(store.error != nil ? "重试" : selected ? "管理待播记录" : "轻点按默认方式加入，长按更换本次待播方式")
        .disabled(store.busy || (state == nil && store.error == nil))
        .contextMenu {
            if let state {
                ForEach(state.oneTimeModes(for: target), id: \.self) { mode in
                    Button("本次 · \(mode.destination(series: target.type == "TV"))", systemImage: mode.symbol) {
                        if let request = state.request(target, once: mode) { choose(request) }
                    }
                }
            }
            if selected {
                Button("管理待播", systemImage: "list.bullet") { showing = true }
            } else if state?.allows(.local) != true {
                Button("刷新待播", systemImage: "arrow.clockwise") { Task { await store.reload() } }
            }
        }
        .sheet(isPresented: $showing, onDismiss: { pick = nil }) {
            NavigationStack {
                Group {
                    if let request = pick {
                        WatchEpisodePicker(store: store, request: request, season: season) { episode in
                            add(request, episode: episode)
                        }
                    } else {
                        WatchActions(store: store, target: target, choose: choose) { entry, revision in
                            showing = false
                            Task { _ = await store.remove(entry, revision: revision) }
                        }
                    }
                }
                .navigationTitle(pick != nil ? "选择单集" : selected ? "管理待播" : "本次待播方式")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showing = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .task(id: phase) { if phase == .active { await store.reload() } }
    }

    private func choose(_ request: WatchRequest) {
        if request.needsEpisode {
            pick = request
            showing = true
        } else {
            add(request, episode: nil)
        }
    }

    private func add(_ request: WatchRequest, episode: WatchEpisode?) {
        showing = false
        Task { _ = await store.add(request, episode: episode) }
    }
}

struct WatchLaterError: View {
    let store: WatchLaterStore

    var body: some View {
        if let error = store.error {
            WatchRetry(store: store, message: error)
        }
    }
}

private struct WatchRetry: View {
    let store: WatchLaterStore
    let message: String
    var retryPreference = false
    var body: some View {
        HStack {
            Text(message).foregroundStyle(Cinema.quiet)
            Spacer()
            Button(retryPreference ? "重试" : "刷新") {
                Task {
                    if retryPreference { await store.retryPreference() }
                    else { await store.reload() }
                }
            }
                .frame(minWidth: 44, minHeight: 44).disabled(store.busy)
        }.font(.footnote)
    }
}

private struct WatchActions: View {
    let store: WatchLaterStore
    let target: WatchTarget
    let choose: (WatchRequest) -> Void
    let remove: (WatchEntry, String) -> Void
    @State private var transfer: WatchRequest?

    var body: some View {
        List {
            if let state = store.snapshot {
                let existing = state.entries(for: target)
                if !state.available || !state.enabled {
                    WatchRetry(store: store, message: state.reason.filmText ?? "请先在「观看与推荐」启用 Jellyfin 账号。")
                }
                if !existing.isEmpty {
                    Section("已加入") {
                        ForEach(existing) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(filmLine(entry.mode.label, entry.episode == nil ? nil : entry.label))
                                HStack {
                                    if let move = state.request(target, once: .plugin, moving: entry) {
                                        Button("转入跨端待播") { transfer = move }
                                    }
                                    Spacer()
                                    Button("移出待播", role: .destructive) { remove(entry, state.revision) }
                                        .disabled(!state.allows(entry.mode))
                                }.buttonStyle(.borderless).frame(minHeight: 44)
                            }
                        }
                    }
                }
                if state.enabled {
                    Section {
                        ForEach(WatchMode.allCases, id: \.self) { mode in
                            if !existing.contains(where: { $0.mode == mode }) || (mode == .plugin && target.type == "TV") {
                                let request = state.request(target, once: mode)
                                Button {
                                    if let request { choose(request) }
                                } label: {
                                    WatchModeLabel(mode: mode, selected: false, series: target.type == "TV")
                                }
                                .disabled(request == nil)
                            }
                        }
                    } header: {
                        Text("默认 · \(state.mode.destination())")
                    } footer: {
                        Text("Jellyfin · \(state.name)")
                    }
                }
            } else if let error = store.error {
                WatchRetry(store: store, message: error)
            } else {
                CinemaLoading("正在读取待播设置")
            }
        }
        .disabled(store.busy)
        .confirmationDialog("转入跨端待播？", isPresented: Binding(
            get: { transfer != nil }, set: { if !$0 { transfer = nil } }
        ), titleVisibility: .visible, presenting: transfer) { request in
            Button(request.needsEpisode ? "选择单集" : "确认转入") { choose(request) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("Jellyfin 确认接收后，才会移出 Row 9 原有的待播条目。")
        }
    }
}

private struct WatchEpisodePicker: View {
    let store: WatchLaterStore
    let request: WatchRequest
    let season: Int
    let select: (WatchEpisode) -> Void
    @State private var items: [WatchEpisode]?
    @State private var selected: Int?
    @State private var problem: String?
    @State private var attempt = 0

    private func seasonTitle(_ number: Int) -> String {
        number == 0 ? "特别篇" : "第 \(number) 季"
    }

    var body: some View {
        if !store.valid(request) {
            ContentUnavailableView("待播方式或账号已变更", systemImage: "arrow.clockwise", description: Text("请返回详情重新选择。"))
        } else if let items, !items.isEmpty {
            let seasons = Set(items.map(\.season)).sorted()
            let current = selected ?? (seasons.contains(season) ? season : seasons.first ?? season)
            List {
                if seasons.count > 1 {
                    Picker("季度", selection: Binding(get: { current }, set: { selected = $0 })) {
                        ForEach(seasons, id: \.self) { number in Text(seasonTitle(number)).tag(number) }
                    }
                } else {
                    Text(seasonTitle(current)).font(.headline).accessibilityAddTraits(.isHeader)
                }
                ForEach(items.filter { $0.season == current }) { row in
                    let queued = store.snapshot?.items.contains { $0.mode == .plugin && $0.item_id == row.item_id } == true
                    Button { select(row) } label: {
                        HStack {
                            Text(filmLine("第 \(row.episode) 集", row.title.filmText)).foregroundStyle(Cinema.ink)
                            Spacer()
                            if queued || !row.canAdd {
                                Text(queued ? "已加入" : row.played ? "已看" : "续播中").font(.caption)
                                    .foregroundStyle(Cinema.quiet)
                            } else {
                                Image(systemName: "plus.circle").accessibilityHidden(true)
                            }
                        }.frame(minHeight: 44)
                    }
                    .disabled(!row.canAdd || queued || store.busy)
                    .accessibilityIdentifier("watchLater.episode.\(row.season).\(row.episode)")
                }
            }
        } else {
            VStack(spacing: 16) {
                if let problem {
                    Text(problem)
                    Button("重新读取") { attempt += 1 }
                } else if items != nil {
                    ContentUnavailableView("暂无可选单集", systemImage: "tv")
                } else {
                    CinemaLoading("正在读取可播放单集")
                }
            }
            .task(id: attempt) {
                problem = nil
                do { items = try await store.episodes(request) }
                catch NastoolAPIError.serverMessage(let message) { problem = message }
                catch { if !Task.isCancelled { problem = "暂时无法读取剧集。" } }
            }
        }
    }
}

private struct WatchModeLabel: View {
    let mode: WatchMode
    let selected: Bool
    var series = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: mode.symbol).frame(width: 26).accessibilityHidden(true)
            Text(mode.destination(series: series)).font(.body.weight(.medium)).multilineTextAlignment(.leading)
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(Cinema.accent).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Cinema.ink)
        .contentShape(Rectangle())
        .padding(.vertical, 9)
        .accessibilityHint(mode.hint)
    }
}

struct WatchPreferences: View {
    let store: WatchLaterStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    private var currentValue: String {
        if let state = store.snapshot { return state.enabled ? state.mode.destination() : "不可用" }
        if store.failedPreference != nil { return "保存待确认" }
        return store.error == nil || store.busy ? "" : "读取失败"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Label("默认待播方式", systemImage: "text.badge.plus")
                    Spacer(minLength: 0)
                    if store.busy { CinemaLoading("正在更新待播设置", iconOnly: true) }
                    Text(currentValue).font(.subheadline).foregroundStyle(Cinema.quiet)
                        .opacity(expanded ? 0 : 1).animation(nil, value: expanded)
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(Cinema.quiet)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
            .accessibilityIdentifier("settings.watchLater")
            .accessibilityLabel("默认待播方式")
            .accessibilityValue([currentValue, expanded ? "已展开" : "已收起"].filter { !$0.isEmpty }.joined(separator: "，"))

            VStack(alignment: .leading, spacing: 0) {
                if let current = store.snapshot?.enabled == true ? store.snapshot?.mode : store.failedPreference?.previous {
                    ForEach(WatchMode.allCases, id: \.self) { mode in
                        let selected = current == mode
                        let state = store.snapshot
                        Button {
                            guard !selected, let state else { return }
                            Task { await store.save(mode, revision: state.revision) }
                        } label: {
                            WatchModeLabel(mode: mode, selected: selected)
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.busy || state?.allows(mode) != true)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("settings.watchLater." + mode.rawValue)
                    }
                }
                if !store.busy {
                    if let state = store.snapshot, !state.enabled || !state.available {
                        WatchRetry(store: store, message: state.reason.filmText ?? "暂时无法连接跨端待播插件。")
                    } else if let error = store.error {
                        WatchRetry(store: store, message: error, retryPreference: store.failedPreference != nil)
                    }
                }
            }
            .cinemaReveal(expanded)
        }
        .task(id: phase) { if phase == .active { await store.reload() } }
    }
}

struct WatchLaterPage: View {
    let session: CompanionSession
    private var store: WatchLaterStore { session.watchLater }
    @Environment(\.scenePhase) private var phase
    @State private var selected: CompanionFilm?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let state = store.snapshot {
                    if !state.enabled || !state.available {
                        WatchRetry(store: store, message: state.reason.filmText ?? "跨端待播暂不可用。")
                    }
                    if state.enabled {
                        if state.items.isEmpty {
                            ContentUnavailableView("暂无待播", systemImage: "text.badge.plus")
                        }
                        ForEach(state.items) { item in
                            HStack {
                                Button { selected = CompanionFilm(watchEntry: item) } label: {
                                    HStack(spacing: 14) {
                                        HomeAuthenticatedRemoteImage(path: item.image, baseURL: session.api.baseURL, api: session.api)
                                            .frame(width: 56, height: 84).clipShape(RoundedRectangle(cornerRadius: 7))
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(item.title).font(.headline)
                                            Text(filmLine(item.label, item.mode.label))
                                                .font(.caption).foregroundStyle(Cinema.quiet)
                                        }
                                        Spacer()
                                    }
                                    .multilineTextAlignment(.leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                // A stale local entry may no longer have a playable detail page.
                                Button(role: .destructive) {
                                    Task { _ = await store.remove(item, revision: state.revision) }
                                } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(Cinema.quiet)
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移出待播《\(item.title)》")
                                .accessibilityValue(filmLine(item.label, item.mode.label))
                                .disabled(store.busy || !state.allows(item.mode))
                            }.padding(.vertical, 10)
                            Divider()
                        }
                    }
                } else if let error = store.error {
                    WatchRetry(store: store, message: error)
                } else if store.busy {
                    CinemaLoading("正在加载待播").padding()
                } else if !session.canWatchLater {
                    ContentUnavailableView("当前账号无法访问待播", systemImage: "lock")
                }
            }.padding(.horizontal, 20)
        }
        .navigationTitle("我的待播")
        .background(Cinema.paper).foregroundStyle(Cinema.ink)
        .task(id: phase) { if phase == .active { await store.reload() } }
        .refreshable { await store.reload() }
        .sheet(item: $selected) { film in MovieSheet(session: session, film: film) }
    }
}
