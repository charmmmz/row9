import SwiftUI

/// Infuse resolves a TMDB library identity. This is never a file or a playable media URL.
struct TVPlayerTarget {
    let film: CompanionFilm
    let season: Int
    let episode: Int?
    let files: [FilmHoldings.Version]
    let complete: Bool

    init?(film: CompanionFilm, season: Int, episode: Int?, library: FilmHoldings) {
        guard library.local, ["MOV", "TV"].contains(film.type) else { return nil }
        if film.isTV {
            guard (1...999).contains(season) else { return nil }
            if let episode, !(1...9999).contains(episode) { return nil }
        } else if episode != nil { return nil }
        let files = library.files(episode: episode)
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

    var singleFile: LibraryVersionTarget? {
        guard complete, files.count == 1, let file = files.first, !film.isTV || episode != nil else { return nil }
        return LibraryVersionTarget(film: film, file: file, season: season, episode: episode)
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
    @FocusState private var detailFocus: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 62) {
            TVCover(title: target.film.title, path: target.film.art ?? target.film.image, note: target.label)
                .frame(width: 680)
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    TVHeading(title: "在播放器中打开", note: "Infuse")
                    if target.link(play: false) == nil {
                        Text("缺少可靠的 TMDB 编号，请先在媒体库中核对作品匹配。")
                    } else {
                        Text(explanation).foregroundStyle(Cinema.quiet)
                        Button("打开 Infuse 详情", systemImage: "arrow.up.forward.app") { open(play: false) }
                            .focused($detailFocus).accessibilityIdentifier("player.detail")
                        if target.link(play: true) != nil {
                            Button("开始播放", systemImage: "play.fill") { open(play: true) }
                                .accessibilityIdentifier("player.play")
                        }
                        if opening { CinemaLoading("正在核对片库") }
                        else if let message { Text(message).foregroundStyle(Cinema.accent) }
                        Button("没有找到影片？") {
                            message = "请确认 Infuse 已同步这个媒体库，核对片名、年份和季集。只看到资料页可能表示它尚未匹配本片。"
                        }
                    }
                    Button("返回作品详情") { dismiss() }
                    if !target.files.isEmpty {
                        Text("片库版本 · 仅供核对").font(Cinema.heading(34))
                        ForEach(Array(target.files.enumerated()), id: \.offset) { _, file in
                            TVFileLabel(file: file)
                        }
                    }
                }
                .buttonStyle(TVButton()).padding(14)
            }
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
        if TVFixture.enabled { return false }
        #endif
        return UIApplication.shared.canOpenURL(url)
    }

    private func open(play: Bool) {
        guard !opening, let origin = nav.path.last?.id,
              session.can("我的媒体库"), let url = target.link(play: play) else { return }
        guard available(url) else {
            message = "无法打开 Infuse，请检查是否已安装支持媒体库跳转的版本。"
            return
        }
        opening = true
        message = nil
        Task {
            defer { opening = false }
            do {
                let library = try await session.api.holdings(target.film, season: target.season)
                guard !Task.isCancelled, nav.path.last?.id == origin, phase == .active,
                      session.can("我的媒体库"),
                      let current = TVPlayerTarget(film: target.film, season: target.season,
                                                   episode: target.episode, library: library),
                      current.link(play: play) == url,
                      !play || current.singleFile == target.singleFile else {
                    message = "片库版本已变化，请返回作品重新选择。"
                    return
                }
                let accepted = await UIApplication.shared.open(url)
                message = accepted ? "已发送打开请求，请在 Infuse 中确认匹配结果。" : "系统未能打开 Infuse，请重试。"
            } catch { message = error.displayMessage }
        }
    }
}
