import SwiftUI

/// Row 9 stores a whole series. Jellyfin stores individual episodes.
struct TVWatchSelection: Equatable {
    let target: WatchTarget
    let season: Int
    let episode: Int?

    func entries(in snapshot: WatchSnapshot) -> [WatchEntry] {
        snapshot.entries(for: target).filter { entry in
            target.type != "TV" || entry.mode == .local ||
                (episode != nil && entry.season == season && entry.episode == episode)
        }
    }

    func removals(in snapshot: WatchSnapshot) -> [TVWatchRemoval] {
        entries(in: snapshot).compactMap { entry in
            guard snapshot.allows(entry.mode), entry.entry_id.filmText != nil, entry.item_id.filmText != nil else { return nil }
            return TVWatchRemoval(entry: entry, revision: snapshot.revision)
        }
    }

    func request(in snapshot: WatchSnapshot, once: WatchMode? = nil) -> WatchRequest? {
        guard let request = snapshot.request(target, once: once),
              !entries(in: snapshot).contains(where: { $0.mode == request.mode }) else { return nil }
        if request.needsEpisode {
            guard (1...999).contains(season), let episode, (1...9999).contains(episode) else { return nil }
        }
        return request
    }

    func resolve(_ rows: [WatchEpisode]) throws -> WatchEpisode {
        let matches = rows.filter { $0.season == season && $0.episode == episode }
        guard matches.count == 1, let row = matches.first, row.item_id.filmText != nil,
              row.item_id != target.id else {
            throw NastoolAPIError.serverMessage("无法核对这一集，请检查 Jellyfin 中的季集信息。")
        }
        guard row.canAdd else {
            throw NastoolAPIError.serverMessage(row.played ? "这一集已看过，无法加入跨端待播。" : "这一集正在续播，无需加入跨端待播。")
        }
        return row
    }
}

struct TVWatchRemoval {
    let entry: WatchEntry
    let revision: String

    var title: String {
        if entry.mode == .local { return entry.type == "TV" ? "从 Row 9 移出整剧" : "从 Row 9 移出电影" }
        return entry.type == "TV" ? "移出本集的跨端待播" : "移出电影的跨端待播"
    }
}

struct TVWatchLater: View {
    private struct Operation: Equatable {
        let id = UUID()
        let removing: Bool
        var title: String { removing ? "移出中…" : "加入中…" }
    }

    let film: CompanionFilm
    let holdings: FilmHoldings?
    let season: Int
    let episode: Int?
    @Binding var issue: String?
    @Environment(CompanionSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var showing = false
    @State private var removal: TVWatchRemoval?
    @State private var operation: Operation?
    @State private var active: TVWatchSelection?
    @FocusState private var focused: Bool

    private var store: WatchLaterStore { session.watchLater }
    private var selection: TVWatchSelection? {
        guard session.canWatchLater, let target = WatchTarget(film: film, holdings: holdings) else { return nil }
        return TVWatchSelection(target: target, season: season, episode: episode)
    }

    var body: some View {
        Group {
            if let selection {
                button(selection, snapshot: store.snapshot)
                    .task(id: phase) {
                        guard phase == .active else { return }
                        active = selection
                        await refresh(selection.target)
                    }
                    .id(selection.target)
            }
        }
        .onChange(of: selection, initial: true) { _, value in
            active = value
            showing = false
            removal = nil
            operation = nil
            issue = nil
        }
        .onDisappear {
            active = nil
            removal = nil
            operation = nil
            showing = false
            issue = nil
        }
    }

    private func button(_ selection: TVWatchSelection, snapshot: WatchSnapshot?) -> some View {
        let entries = snapshot.map(selection.entries) ?? []
        let added = !entries.isEmpty
        let retry = store.error != nil
        let busy = operation != nil || store.busy
        let seriesOnly = film.isTV && added && entries.allSatisfy { $0.mode == .local }
        let title = retry ? "重试待播" : seriesOnly ? "整剧已待播" : added ? "已待播" : "加入待播"
        return Button {
            // Disabling the button during a request sends focus to the first action.
            guard !busy else { return }
            if retry || snapshot == nil {
                Task { await refresh(selection.target) }
            } else if !added, let snapshot, let request = selection.request(in: snapshot) {
                add(request, to: selection)
            } else {
                showing = true
            }
        } label: {
            if busy {
                Text(operation?.title ?? "刷新中…")
            } else {
                Label(title, systemImage: retry ? "arrow.clockwise" : added ? "checkmark.circle.fill" : "text.badge.plus")
            }
        }
        .buttonStyle(TVDetailAction(selected: added, inline: true))
        .focused($focused)
        // Restore at dismissal. A later response must not pull focus away from
        // an action the viewer has already moved to.
        .onChange(of: removal != nil) { _, presented in
            if !presented, active == selection { focused = true }
        }
        .accessibilityIdentifier("detail.watchLater")
        .accessibilityHint(retry ? "重新读取待播" : added ? "管理待播记录，长按选择本次待播方式" : "按确定使用默认方式，长按选择本次待播方式")
        .contextMenu {
            if !busy { options(selection, snapshot: snapshot) }
        }
        .confirmationDialog(added ? "已加入待播" : "本次待播方式", isPresented: $showing, titleVisibility: .visible) {
            options(selection, snapshot: snapshot)
            Button("取消", role: .cancel) {}
        } message: {
            if let snapshot {
                Text(summary(selection, snapshot: snapshot, entries: entries))
            }
        }
        .alert("确认移出待播？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { request in
            Button("取消", role: .cancel) {}
            Button("确认移出", role: .destructive) { remove(request, from: selection) }
        } message: { request in
            let episode = request.entry.mode == .plugin && film.isTV ? " " + request.entry.label : ""
            Text("《\(film.title)》\(episode)\n\(request.title)")
        }
    }

    @ViewBuilder private func options(_ selection: TVWatchSelection, snapshot: WatchSnapshot?) -> some View {
        if let snapshot {
            ForEach(WatchMode.allCases, id: \.self) { mode in
                if let request = selection.request(in: snapshot, once: mode) {
                    let scope = !film.isTV ? "" : mode == .local ? "（整剧）" : "（本集）"
                    Button("本次 · \(mode.label)\(scope)", systemImage: mode.symbol) {
                        add(request, to: selection)
                    }.accessibilityIdentifier("watchLater.once." + mode.rawValue)
                }
            }
        }
        Button("刷新待播", systemImage: "arrow.clockwise") {
            Task { await refresh(selection.target) }
        }.accessibilityIdentifier("watchLater.refresh")
        if let snapshot {
            ForEach(selection.removals(in: snapshot), id: \.entry.id) { request in
                Button(request.title, role: .destructive) { removal = request }
                    .accessibilityIdentifier("watchLater.remove." + request.entry.mode.rawValue)
            }
        }
    }

    private func summary(_ selection: TVWatchSelection, snapshot: WatchSnapshot, entries: [WatchEntry]) -> String {
        var lines = entries.map { entry in
            filmLine(entry.mode.label, film.isTV ? entry.label : nil)
        }
        if !snapshot.enabled || !snapshot.available {
            lines.append(snapshot.reason.filmText ?? "请核对 Jellyfin 观看账号与插件。")
        } else if film.isTV && selection.episode == nil {
            lines.append("要加入跨端待播，请先在详情页选择单集。")
        }
        if snapshot.enabled { lines.append("默认方式 · " + snapshot.mode.label) }
        return lines.joined(separator: "\n")
    }

    private func refresh(_ target: WatchTarget) async {
        guard session.canWatchLater, operation == nil else { return }
        issue = nil
        await store.reload()
        guard !Task.isCancelled, session.canWatchLater, target == active?.target else { return }
        issue = store.error
    }

    private func remove(_ request: TVWatchRemoval, from selection: TVWatchSelection) {
        guard active == selection, session.canWatchLater, operation == nil else { return }
        let token = Operation(removing: true)
        operation = token
        issue = nil
        Task {
            defer { if operation == token { operation = nil } }
            guard operation == token, session.canWatchLater else { return }
            let removed = await store.remove(request.entry, revision: request.revision)
            guard operation == token, session.canWatchLater else { return }
            guard removed, let snapshot = store.snapshot, snapshot.revision == request.revision,
                  snapshot.allows(request.entry.mode) else {
                issue = store.error ?? "无法确认移出结果，请刷新待播后重试。"
                return
            }
        }
    }

    private func add(_ request: WatchRequest, to selection: TVWatchSelection) {
        guard active == selection, session.canWatchLater, operation == nil, !store.busy else { return }
        let token = Operation(removing: false)
        operation = token
        issue = nil
        Task {
            defer { if operation == token { operation = nil } }
            do {
                guard operation == token, store.valid(request) else {
                    throw NastoolAPIError.serverMessage("待播设置已变更，请刷新后重试。")
                }
                var row: WatchEpisode?
                if request.needsEpisode {
                    row = try selection.resolve(await store.episodes(request))
                }
                guard operation == token, session.canWatchLater else { return }
                if await store.add(request, episode: row) == nil, operation == token {
                    issue = store.error ?? "待播状态已变化，请长按待播按钮刷新。"
                }
            } catch {
                guard operation == token, session.canWatchLater, !error.isRequestCancellation else { return }
                issue = error.displayMessage
            }
        }
    }
}
