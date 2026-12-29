import SwiftUI

struct TVFilmTopic {
    let id: String
    let title: String
    let items: [TVListFilm]

    struct Index {
        private var shelves: [String: TVFilmTopic] = [:]
        private var titles: [String: TVFilmTopic] = [:]

        init(_ topics: [TVFilmTopic] = []) {
            // Keep the first visible shelf as the fallback for search and library.
            for topic in topics.reversed() {
                shelves[topic.id] = topic
                for item in topic.items {
                    if let key = item.film.favoriteKey { titles[key] = topic }
                }
            }
        }

        func match(_ film: CompanionFilm, shelf: String?) -> TVFilmTopic? {
            shelf.flatMap { shelves[$0] } ?? film.favoriteKey.flatMap { titles[$0] }
        }
    }
}

private struct TVFilmMenu: ViewModifier {
    let film: CompanionFilm
    let shelf: String?
    @Environment(TVNavigation.self) private var nav
    @Environment(CompanionSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @Environment(\.tvFocusPage) private var page
    @State private var pending = false
    @State private var issue: String?
    @State private var verified: (id: String, choice: TVWatchSelection)?

    private var queue: WatchLaterStore { session.watchLater }
    private var favorites: FilmFavorites { session.favorites }
    private var selection: TVWatchSelection? {
        if let verified, verified.id == film.id { return verified.choice }
        guard let target = WatchTarget(film: film, holdings: nil) else { return nil }
        return TVWatchSelection(target: target, season: film.seasonNumber, episode: film.spec_episode)
    }
    private var canQueue: Bool {
        guard session.canWatchLater, film.local == true || film.item_id?.filmText != nil else { return false }
        guard let source = film.media_server?.filmText else { return true }
        return source.lowercased() == "jellyfin"
    }
    private var active: Bool { phase == .active && nav.focusPage == page }

    func body(content: Content) -> some View {
        let favorite = session.canFavorite && film.favoriteKey != nil
        let saved = favorite && favorites.entry(film) != nil
        let queued = canQueue && isQueued(selection)
        let topic = nav.filmTopics.match(film, shelf: shelf)
        content
            .contextMenu {
                if favorite {
                    Button(saved ? "取消收藏" : "收藏", systemImage: saved ? "heart.fill" : "heart") {
                        run { await changeFavorite(removing: saved) }
                    }
                    .disabled(pending || favorites.saving)
                    .accessibilityIdentifier("film.quick.favorite")
                }
                if canQueue {
                    Button(queued ? "已加入待播" : "加入待播", systemImage: queued ? "checkmark" : "bookmark") {
                        run { await enqueue() }
                    }
                    .disabled(queued || pending || queue.busy)
                    .accessibilityIdentifier("film.quick.queue")
                }
                if let topic {
                    Button("查看专题", systemImage: "square.stack") {
                        guard active else { return }
                        nav.push(.topic(topic.title, topic.items))
                    }
                    .accessibilityIdentifier("film.quick.topic")
                }
            }
            .overlay(alignment: .topTrailing) {
                if pending || saved || queued {
                    HStack(spacing: 8) {
                        if pending { ProgressView().controlSize(.small) }
                        else {
                            if saved { Image(systemName: "heart.fill").accessibilityLabel("已收藏") }
                            if queued { Image(systemName: "bookmark.fill").accessibilityLabel("已待播") }
                        }
                    }
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Cinema.accent).padding(11)
                    .background(.black.opacity(0.76), in: Capsule()).padding(12)
                    .allowsHitTesting(false)
                }
            }
            .alert("未完成操作", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(issue ?? "") }
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        guard active, !pending else { return }
        pending = true
        Task {
            defer { pending = false }
            await action()
        }
    }

    private func changeFavorite(removing: Bool) async {
        guard session.canFavorite, active else { return }
        if !favorites.ready { await favorites.reload(session.api) }
        guard active, session.canFavorite else { return }
        guard favorites.ready else { issue = favorites.error ?? "正在更新收藏，请稍后再试。"; return }
        // An initial refresh may reveal a favorite that was not loaded when the menu opened.
        guard (favorites.entry(film) != nil) == removing else { return }
        await favorites.toggle(film, api: session.api)
        if active { issue = favorites.error }
    }

    private func isQueued(_ choice: TVWatchSelection?) -> Bool {
        guard let choice, let snapshot = queue.snapshot else { return false }
        return !choice.entries(in: snapshot).isEmpty
    }

    private func enqueue() async {
        guard active, session.canWatchLater, !queue.busy else { return }
        do {
            var choice = selection
            if choice == nil {
                let library = try await session.api.holdings(film, season: film.seasonNumber)
                guard active, session.canWatchLater else { return }
                if let target = WatchTarget(film: film, holdings: library) {
                    choice = TVWatchSelection(target: target, season: film.seasonNumber, episode: film.spec_episode)
                }
            }
            guard let choice else { issue = "无法核对 Jellyfin 条目，请到作品详情确认版本。"; return }
            verified = (film.id, choice)
            if queue.snapshot == nil || queue.error != nil { await queue.reload() }
            guard active, session.canWatchLater else { return }
            guard let snapshot = queue.snapshot, queue.error == nil else {
                issue = queue.error ?? "无法读取待播。"
                return
            }
            if isQueued(choice) { return }
            guard let request = choice.request(in: snapshot) else {
                if film.isTV, snapshot.mode == .plugin, film.spec_episode == nil {
                    nav.push(.detail(film))
                } else { issue = snapshot.reason.filmText ?? "当前待播方式暂不可用。" }
                return
            }
            var row: WatchEpisode?
            if request.needsEpisode { row = try choice.resolve(await queue.episodes(request)) }
            guard active, session.canWatchLater else { return }
            if await queue.add(request, episode: row) == nil, active {
                issue = queue.error ?? "待播状态已变化，请重试。"
            }
        } catch {
            if active && !error.isRequestCancellation { issue = error.displayMessage }
        }
    }
}

extension View {
    @ViewBuilder
    func tvFilmMenu(_ film: CompanionFilm?, shelf: String? = nil) -> some View {
        if let film { modifier(TVFilmMenu(film: film, shelf: shelf)) }
        else { self }
    }
}
