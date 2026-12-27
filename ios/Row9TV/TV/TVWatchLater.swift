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

struct TVWatchLater: View {
    let film: CompanionFilm
    let holdings: FilmHoldings?
    let season: Int
    let episode: Int?
    @Binding var issue: String?
    @Environment(CompanionSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var showing = false
    @State private var operation: UUID?
    @State private var active: TVWatchSelection?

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
            operation = nil
            issue = nil
        }
        .onDisappear {
            active = nil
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
            if retry || snapshot == nil {
                Task { await refresh(selection.target) }
            } else if !added, let snapshot, let request = selection.request(in: snapshot) {
                add(request, to: selection)
            } else {
                showing = true
            }
        } label: {
            if busy {
                Text(operation == nil ? "刷新中…" : "加入中…")
            } else {
                Label(title, systemImage: retry ? "arrow.clockwise" : added ? "checkmark" : "plus")
            }
        }
        .buttonStyle(TVButton(selected: added))
        .disabled(busy)
        .accessibilityIdentifier("detail.watchLater")
        .accessibilityHint(retry ? "重新读取待播" : added ? "查看待播状态，长按选择本次待播方式" : "按确定使用默认方式，长按选择本次待播方式")
        .contextMenu { options(selection, snapshot: snapshot) }
        .confirmationDialog(added ? "已加入待播" : "本次待播方式", isPresented: $showing, titleVisibility: .visible) {
            options(selection, snapshot: snapshot)
            Button("取消", role: .cancel) {}
        } message: {
            if let snapshot {
                Text(summary(selection, snapshot: snapshot, entries: entries))
            }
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

    private func add(_ request: WatchRequest, to selection: TVWatchSelection) {
        guard active == selection, session.canWatchLater, operation == nil, !store.busy else { return }
        let token = UUID()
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
