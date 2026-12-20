import SwiftUI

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
    let store: WatchLaterStore
    let target: WatchTarget
    let season: Int
    @Binding var notice: WatchNotice?
    var onTicket = false
    var inProgress = false
    @State private var showing = false
    @State private var pick: WatchRequest?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let state = store.snapshot
        let entries = state?.entries(for: target) ?? []
        let selected = !entries.isEmpty
        Button {
            if store.error != nil {
                Task { await store.reload() }
            } else if !selected, let request = state?.request(target) {
                choose(request)
            } else {
                showing = true
            }
        } label: {
            if onTicket {
                Label(selected ? "已加入待播" : "加入待播", systemImage: selected ? "checkmark" : "plus")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .foregroundStyle(Cinema.paper)
                    .background(selected ? Cinema.accent : Cinema.ink, in: Capsule())
            } else {
                FilmControlLabel(title: selected ? "已加入" : inProgress ? "续播中" : "待播",
                                 symbol: selected ? "checkmark.circle.fill" : inProgress ? "play.circle" : "text.badge.plus",
                                 selected: selected)
            }
        }
        .accessibilityIdentifier(onTicket ? "tonight.watchLater" : "detail.watchLater")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "管理待播记录" : "轻点按默认方式加入，长按更换本次待播方式")
        .disabled(store.busy || (state == nil && store.error == nil))
        .contextMenu {
            if let state {
                ForEach(WatchMode.allCases, id: \.self) { mode in
                    if let request = state.request(target, once: mode),
                       request.needsEpisode || !entries.contains(where: { $0.mode == mode }) {
                        Button("本次 · \(mode.label)", systemImage: mode.symbol) { choose(request) }
                    }
                }
            }
            Button(selected ? "管理待播" : "本次待播方式", systemImage: "list.bullet") { showing = true }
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
                            Task {
                                if await store.remove(entry, revision: revision), let new = store.snapshot {
                                    notice = WatchNotice(message: "已移出待播", undo: nil, revision: new.revision)
                                }
                            }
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
        notice = nil
        Task { notice = await store.add(request, episode: episode) }
    }
}

struct WatchFeedback: View {
    let store: WatchLaterStore
    @Binding var notice: WatchNotice?

    var body: some View {
        if let error = store.error {
            WatchRetry(store: store, message: error)
        } else if let state = store.snapshot, let current = notice, state.revision == current.revision {
            HStack(spacing: 8) {
                Label(current.message, systemImage: "checkmark.circle").foregroundStyle(Cinema.ink)
                Spacer()
                if let entry = current.undo, state.items.contains(entry), state.allows(entry.mode) {
                    Button("撤销") {
                        Task {
                            if await store.remove(entry, revision: current.revision), let updated = store.snapshot {
                                notice = WatchNotice(message: "已撤销", undo: nil, revision: updated.revision)
                            }
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(store.busy)
                    .accessibilityIdentifier("detail.watchLater.undo")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 12))
            .task(id: current.message + (current.undo?.entry_id ?? "")) {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                notice = nil
            }
        }
    }
}

private struct WatchRetry: View {
    let store: WatchLaterStore
    let message: String
    var body: some View {
        HStack {
            Text(message).foregroundStyle(Cinema.quiet)
            Spacer()
            Button("刷新") { Task { await store.reload() } }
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
                                    WatchModeLabel(mode: mode, selected: false,
                                                   hint: request?.needsEpisode == true ? "选择要加入的单集。" : mode.hint)
                                }
                                .disabled(request == nil)
                            }
                        }
                    } header: {
                        Text("默认方式 · \(state.mode.label)")
                    } footer: {
                        Text("Jellyfin · \(state.name)　不会修改偏好或播放进度。")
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

    var body: some View {
        if !store.valid(request) {
            ContentUnavailableView("待播方式或账号已变更", systemImage: "arrow.clockwise", description: Text("请返回详情重新选择。"))
        } else if let items, !items.isEmpty {
            let seasons = Set(items.map(\.season)).sorted()
            let current = selected ?? (seasons.contains(season) ? season : seasons.first ?? season)
            List {
                Picker("季度", selection: Binding(get: { current }, set: { selected = $0 })) {
                    ForEach(seasons, id: \.self) { number in Text("第 \(number) 季").tag(number) }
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
    var hint: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: mode.symbol).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(mode.label).font(.body.weight(.medium))
                if let hint { Text(hint).font(.footnote).foregroundStyle(Cinema.quiet) }
            }.multilineTextAlignment(.leading)
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(Cinema.accent).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Cinema.ink)
        .contentShape(Rectangle())
        .padding(.vertical, 9)
    }
}

struct WatchPreferences: View {
    let store: WatchLaterStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var choice: WatchMode?

    private var currentValue: String {
        if let state = store.snapshot { return state.enabled ? state.mode.label : "不可用" }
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
                    Label("待播方式", systemImage: "text.badge.plus")
                    Spacer(minLength: 0)
                    if store.busy { CinemaLoading("正在更新待播设置", iconOnly: true) }
                    Text(currentValue).font(.subheadline).foregroundStyle(Cinema.quiet)
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(Cinema.quiet)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
            .accessibilityIdentifier("settings.watchLater")
            .accessibilityLabel("待播方式")
            .accessibilityValue([currentValue, expanded ? "已展开" : "已收起"].filter { !$0.isEmpty }.joined(separator: "，"))

            VStack(alignment: .leading, spacing: 0) {
                if let state = store.snapshot, state.enabled {
                    ForEach(WatchMode.allCases, id: \.self) { mode in
                        let selected = state.mode == mode
                        Button { if !selected { choice = mode } } label: {
                            WatchModeLabel(mode: mode, selected: selected)
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.busy || !state.allows(mode))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("settings.watchLater." + mode.rawValue)
                    }
                }
                if !store.busy {
                    if let state = store.snapshot, !state.enabled || !state.available {
                        WatchRetry(store: store, message: state.reason.filmText ?? "暂时无法连接跨端待播插件。")
                    } else if let error = store.error {
                        WatchRetry(store: store, message: error)
                    }
                }
            }
            .cinemaReveal(expanded)
        }
        .task(id: phase) { if phase == .active { await store.reload() } }
        .onChange(of: store.snapshot?.revision) { choice = nil }
        .confirmationDialog("更改默认待播方式？", isPresented: Binding(
            get: { choice != nil }, set: { if !$0 { choice = nil } }
        ), titleVisibility: .visible, presenting: choice) { mode in
            Button("保存偏好") {
                if let revision = store.snapshot?.revision {
                    Task { await store.save(mode, revision: revision) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { mode in
            Text("Jellyfin · \(store.snapshot?.name ?? "")\n下次轻点「待播」将使用「\(mode.label)」，原有条目保持不变。")
        }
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
                            ContentUnavailableView("暂无待播", systemImage: "text.badge.plus",
                                                   description: Text("在已入库的影片详情中轻点「待播」。"))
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
                                Menu {
                                    Button("移出待播", systemImage: "minus.circle", role: .destructive) {
                                        Task { _ = await store.remove(item, revision: state.revision) }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis").foregroundStyle(Cinema.quiet)
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .accessibilityLabel("管理《\(item.title)》的待播记录")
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
