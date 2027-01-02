import SwiftUI

/// Infuse resolves a TMDB library identity. This is never a file or a playable media URL.
struct TVPlayerTarget {
    let film: CompanionFilm
    let season: Int
    let episode: Int?
    let files: [FilmHoldings.Version]
    let complete: Bool
    var onChange: (@MainActor (FilmHoldings) -> Void)?

    init?(film: CompanionFilm, season: Int, episode: Int?, library: FilmHoldings) {
        guard library.local, ["MOV", "TV"].contains(film.type) else { return nil }
        if film.isTV {
            guard (1...999).contains(season) else { return nil }
            if let episode, !(1...9999).contains(episode) { return nil }
        } else if episode != nil { return nil }
        let files = film.isTV && episode == nil ? [] : library.files(episode: episode)
        if film.isTV && episode == nil {
            guard !library.storedEpisodes.isEmpty else { return nil }
        } else if files.isEmpty { return nil }
        self.film = film
        self.season = season
        self.episode = episode
        self.files = files
        complete = library.complete
    }

    var label: String {
        if !film.isTV { return film.released ?? "电影" }
        return String(format: "S%02d", season) + (episode.map { String(format: "E%02d", $0) } ?? "")
    }

    var actionTitle: String {
        files.count > 1 && link(play: false) != nil ? "在 Infuse 选版" : "Infuse 选项"
    }

    var singleFile: LibraryVersionTarget? {
        guard complete, files.count == 1, let file = files.first, !film.isTV || episode != nil else { return nil }
        return LibraryVersionTarget(film: film, file: file, season: season, episode: episode)
    }

    func matches(_ current: TVPlayerTarget) -> Bool {
        complete == current.complete && files.count == current.files.count &&
            zip(files, current.files).allSatisfy { previous, next in
                previous.item_id == next.item_id && previous.file_key == next.file_key &&
                    (previous.file_key != nil || previous.displayPath == next.displayPath)
            }
    }

    func link(play: Bool) -> URL? {
        guard !play || singleFile != nil, let id = film.mediaID,
              id.wholeMatch(of: /[1-9][0-9]{0,15}/) != nil else { return nil }
        let path = film.isTV ? "series/\(id)-\(season)" + (episode.map { "-\($0)" } ?? "") : "movie/\(id)"
        return URL(string: "infuse://" + path + (play ? "?play" : ""))
    }
}

struct TVPlayer: View {
    let target: TVPlayerTarget
    @Environment(TVNavigation.self) private var nav
    @Environment(CompanionSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var message: String?
    @State private var opening = false
    @State private var opened = false
    @FocusState private var detailFocus: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 62) {
            TVCover(title: target.film.title, path: target.film.art ?? target.film.image, note: target.label, film: target.film)
                .frame(width: 680)
            TVPagedScrollView(label: "滚动核对片库版本", inset: 14) {
                VStack(alignment: .leading, spacing: 30) {
                    if target.link(play: false) == nil {
                        Text("缺少可靠的 TMDB 编号，请先在媒体库中核对作品匹配。")
                    } else {
                        Button(target.files.count > 1 ? target.actionTitle : "打开 Infuse 详情",
                               systemImage: "arrow.up.forward.app") { open(play: false) }
                            .tvPageButton()
                            .focused($detailFocus).accessibilityIdentifier("player.detail")
                            .accessibilityHint(explanation)
                        if target.link(play: true) != nil {
                            Button("开始播放", systemImage: "play.fill") { open(play: true) }
                                .tvPageButton()
                                .accessibilityIdentifier("player.play")
                        }
                        if opening { CinemaLoading("正在核对片库") }
                        else if let message { Text(message).foregroundStyle(Cinema.accent) }
                        if opened {
                            Button("没有找到影片？") {
                                message = "请确认 Infuse 已同步这个媒体库，核对片名、年份和季集。"
                            }
                            .tvPageButton()
                        }
                    }
                    Button("返回作品详情") { dismiss() }
                        .tvPageButton()
                    if !target.files.isEmpty {
                        Text("片库版本").font(Cinema.heading(34))
                        ForEach(Array(target.files.enumerated()), id: \.offset) { index, file in
                            HStack(alignment: .top, spacing: 14) {
                                if target.files.count > 1 {
                                    Text("\(index + 1)").font(.system(size: 26, weight: .medium)).monospacedDigit()
                                        .foregroundStyle(Cinema.quiet).frame(minWidth: 34)
                                        .accessibilityLabel("版本 \(index + 1)")
                                }
                                TVFileLabel(file: file, filenameLineLimit: nil)
                            }
                            .padding(.trailing, 24)
                        }
                    }
                }
                .buttonStyle(TVButton()).padding(.horizontal, 14)
            }
            .accessibilityIdentifier("player.versions")
        }
        .padding(.top, 64)
        .onAppear { detailFocus = true }
        .onChange(of: phase) { if phase == .active { detailFocus = true } }
    }

    private var explanation: String {
        if target.files.count > 1 { return "片库有 \(target.files.count) 个版本，请在 Infuse 中选版。不会自动播放。" }
        if target.singleFile == nil { return "按作品和季集打开详情，请在 Infuse 中选择文件。" }
        return "按 \(target.label) 匹配 Infuse 媒体库，无法指定具体文件。"
    }

    private func available(_ url: URL) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if TVFixture.enabled { return ProcessInfo.processInfo.environment["ROW9_TV_PLAYER_CHANGE"] != nil }
        #endif
        return UIApplication.shared.canOpenURL(url)
    }

    private func open(play: Bool) {
        guard !opening, let origin = nav.path.last?.id,
              session.can("我的媒体库"), let url = target.link(play: play) else { return }
        opened = false
        guard available(url) else {
            message = "无法打开 Infuse，请检查是否已安装支持媒体库跳转的版本。"
            return
        }
        opening = true
        message = nil
        Task {
            defer { opening = false }
            do {
                let library = try await session.api.holdings(target.film, season: target.season, metadata: true)
                guard !Task.isCancelled, nav.path.last?.id == origin, phase == .active,
                      session.can("我的媒体库") else { return }
                guard let current = TVPlayerTarget(film: target.film, season: target.season,
                                                    episode: target.episode, library: library),
                      target.matches(current), current.link(play: play) == url else {
                    target.onChange?(library)
                    message = "片库版本已变化，请返回作品重新选择。"
                    return
                }
                #if DEBUG && targetEnvironment(simulator)
                if TVFixture.enabled { return }
                #endif
                opened = await UIApplication.shared.open(url)
                if !opened { message = "系统未能打开 Infuse，请重试。" }
            } catch { message = error.displayMessage }
        }
    }
}

extension CompanionFilm {
    var tvMovieShortcut: Bool {
        guard type == "MOV", local != false else { return false }
        // Older library cards can offer edition selection without a specific item ID.
        return (version_count ?? 0) > 1 || (local == true && mediaID != nil && item_id?.filmText != nil)
    }
}

extension TVPlayerTarget {
    // The full holdings lookup is made on Play, never inferred from the card's version count.
    static func shortcut(_ film: CompanionFilm, library: FilmHoldings) -> URL? {
        if film.isTV && (film.specSeason == nil || film.spec_episode == nil) { return nil }
        guard let target = TVPlayerTarget(film: film, season: film.seasonNumber, episode: film.spec_episode, library: library) else { return nil }
        let sameEdition = film.item_id?.filmText.map { id in target.singleFile?.item == id } ?? true
        let multipleEditions = !film.isTV && (film.version_count ?? 0) > 1
        return target.link(play: !multipleEditions && sameEdition && target.singleFile != nil)
    }
}

private struct TVQuickPlay: ViewModifier {
    let film: CompanionFilm?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.tvFocusPage) private var page
    @State private var ticket: UUID?
    @State private var message: String?

    private var active: Bool {
        film != nil && nav.focusPage == page && phase == .active && session.can("我的媒体库")
    }

    func body(content: Content) -> some View {
        var play: (() -> Void)? = active ? { start() } : nil
        #if DEBUG && targetEnvironment(simulator)
        if TVFixture.dialRemote != nil { play = nil }
        #endif
        return content
            .onPlayPauseCommand(perform: play)
            .onChange(of: active ? film?.id : nil) { ticket = nil }
            .task(id: ticket) { await launch() }
            .overlay(alignment: .bottom) {
                if ticket != nil {
                    CinemaLoading("正在核对片库").fixedSize().padding(16)
                        .background(.black.opacity(0.8), in: Capsule()).allowsHitTesting(false)
                }
            }
            .alert("Infuse", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(message ?? "") }
    }

    private func launch() async {
        guard let token = ticket, let film, active else { return }
        defer { if ticket == token { ticket = nil } }
        do {
            let library = try await session.api.holdings(film, season: film.seasonNumber)
            guard !Task.isCancelled, ticket == token, active else { return }
            guard let url = TVPlayerTarget.shortcut(film, library: library) else {
                nav.push(.detail(film))
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            if TVFixture.enabled {
                message = url.absoluteString
                return
            }
            #endif
            guard UIApplication.shared.canOpenURL(url) else {
                message = "无法打开 Infuse，请确认已安装支持媒体库跳转的版本。"
                return
            }
            let accepted = await UIApplication.shared.open(url)
            if !accepted && active { message = "系统未能打开 Infuse，请重试。" }
        } catch {
            if ticket == token && active && !error.isRequestCancellation { message = error.displayMessage }
        }
    }

    private func start() {
        guard let film, active, ticket == nil else { return }
        guard film.mediaID != nil, !film.isTV || (film.specSeason != nil && film.spec_episode != nil) else {
            nav.push(.detail(film))
            return
        }
        ticket = UUID()
    }
}

extension View {
    func tvQuickPlay(_ film: CompanionFilm?) -> some View { modifier(TVQuickPlay(film: film)) }
}
