import Foundation
import Testing
import UIKit
@testable import Row9TV

struct TVTests {
    private let decoder = JSONDecoder()

    @MainActor @Test func foregroundCoverUsesTheSameRenditionAsItsPreload() {
        let nav = TVNavigation()
        nav.canvas = CGSize(width: 1920, height: 1080)
        #expect(nav.coverPixels(activity: true, scale: 1) == 1600)
        #expect(nav.coverPixels(activity: false, scale: 2) == 3840)
        let a = CoverSource(path: "one"), b = CoverSource(path: "two"), c = CoverSource(path: "three")
        #expect(CoverArtwork.neighbours([b, a, b, c], excluding: a) == [b, c])
        #expect(CoverArtwork.neighbours([a, a], excluding: a).isEmpty)
    }

    @MainActor @Test func backdropResolutionFollowsTheDisplayAndKeepsRevisionTags() throws {
        let screen = CGSize(width: 1920, height: 1080)
        #expect(TVArtwork.Size.large.pixels(in: screen, scale: 1) == 1920)
        #expect(TVArtwork.Size.large.pixels(in: screen, scale: 2) == 3840)
        #expect(TVArtwork.Size.card.pixels(in: CGSize(width: 252, height: 378), scale: 2) == 720)
        #expect(TVArtwork.Size.thumbnail.pixels(in: CGSize(width: 66, height: 90), scale: 2) == 180)
        let strip = BackdropSize.pixels(CGSize(width: 1712, height: 248), scale: 2, mode: .lineup)
        #expect(strip >= 1488)
        let base = try #require(URL(string: "https://library.invalid:8443"))
        let path = "/mediaserver/image?item_id=abc&image_type=Backdrop&tag=revision1"
        let url = try #require(TVArtwork.url(for: path, baseURL: base))
        #expect(BackdropSize.sources(url, pixels: 1600) == [url])
        for pixels in [1920, 2560, 3840] {
            let large = try #require(TVArtwork.url(for: path + "&size=w\(pixels)", baseURL: base))
            #expect(BackdropSize.sources(url, pixels: pixels) == [large, url])
        }
    }

    @MainActor @Test func listChoicesBelongToOneScreenAndAccount() throws {
        let name = "tv-layout-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let server = try #require(URL(string: "https://row9.invalid"))
        let api = NastoolAPIClient(baseURL: server, accountName: "viewer")
        let other = NastoolAPIClient(baseURL: server, accountName: "guest")
        let second = NastoolAPIClient(baseURL: try #require(URL(string: "https://second.invalid")), accountName: "viewer")
        let home = HomeLayoutStore(api: api, defaults: defaults)
        var choices = home.posters
        choices[.recent] = false
        home.setPosters(choices)
        defaults.set(true, forKey: TVListPage.library.storageKey(for: api))
        let restored = HomeLayoutStore(api: api, defaults: defaults).posters
        #expect(restored.picks && restored[.resume] && !restored[.recent])
        #expect(!defaults.bool(forKey: TVListPage.search.storageKey(for: api)))
        for account in [other, second] {
            #expect(!defaults.bool(forKey: TVListPage.library.storageKey(for: account)))
            #expect(HomeLayoutStore(api: account, defaults: defaults).posters[.recent])
        }
    }

    @Test func listOnlyShowsTheProvidedEpisodeAndFacts() throws {
        let movie = TVListFilm(film: try film())
        #expect(movie.season == nil)
        #expect(movie.facts == "电影")
        let source = #"{"key":"TV:93","title":"来信","original_title":"Post","type":"TV","season":2,"spec_episode":4,"local":true}"#
        let show = TVListFilm(film: try decoder.decode(CompanionFilm.self, from: Data(source.utf8)))
        #expect(show.facts == "剧集 · S02E04")
        #expect(show.original == "Post")
        #expect(show.status == "已入库")

        let resume = ForYouItem(key: "MOV:17", local: true, itemID: "17", tmdbID: "17",
                                title: "Summer", displayTitle: "夏日", year: "2025",
                                genres: ["剧情"], runtimeMinutes: 112, progressPercent: 32.4)
        let entry = TVListFilm(film: CompanionFilm(home: resume.resumeDetailItem), program: resume)
        #expect(entry.original == "Summer")
        #expect(entry.facts.contains("112 分钟"))
        #expect(entry.facts.contains("剧情"))
        #expect(entry.status == "已看 32%")
    }

    @Test func spotlightUsesConciseDurationAndOnlyAvailableFacts() throws {
        func facts(minutes: Int, genres: [String] = []) -> String {
            let item = ForYouItem(key: "MOV:17", local: true, itemID: "17", tmdbID: "17",
                                  title: "夏日", year: "2025", genres: genres, runtimeMinutes: minutes)
            return TVListFilm(film: CompanionFilm(home: item.resumeDetailItem), program: item).spotlightFacts
        }
        #expect(facts(minutes: 178, genres: ["动作", "冒险", "剧情"]) == "2025 · 2 小时 58 分 · 动作 / 冒险")
        #expect(facts(minutes: 120) == "2025 · 2 小时 · 电影")
        #expect(facts(minutes: 49) == "2025 · 49 分钟 · 电影")
        #expect(facts(minutes: 0) == "2025 · 电影")
        #expect(TVListFilm(film: try film()).spotlightFacts == "电影")
    }

    private func film(_ type: String = "MOV", mid: String = "157") throws -> CompanionFilm {
        try decoder.decode(CompanionFilm.self, from: Data("""
        {"key":"\(type):\(mid)","type":"\(type)","title":"试映","tmdbid":"\(mid)","season":2}
        """.utf8))
    }

    private func library(count: Int = 1, complete: Bool = true) throws -> FilmHoldings {
        let files = (0..<count).map { index in
            #"{"file":"Movie.\#(index).mkv","file_key":"\#(String(repeating: String(index), count: 64))","item_id":"item\#(index)"}"#
        }.joined(separator: ",")
        let json = #"{"local":true,"complete":\#(complete),"versions":[\#(files)],"episodes":{"3":[\#(files)]}}"#
        return try decoder.decode(FilmHoldings.self, from: Data(json.utf8))
    }

    @Test func infuseUsesTMDBOnlyAndRequiresAnExplicitPlayRequest() throws {
        let movie = try #require(TVPlayerTarget(film: try film(), season: 1, episode: nil, library: try library()))
        #expect(movie.link(play: false)?.absoluteString == "infuse://movie/157")
        #expect(movie.link(play: true)?.absoluteString == "infuse://movie/157?play")
        let show = try film("TV")
        let owned = try library()
        let season = try #require(TVPlayerTarget(film: show, season: 2, episode: nil, library: owned))
        #expect(season.link(play: false)?.absoluteString == "infuse://series/157-2")
        #expect(season.link(play: true) == nil)
        let episode = try #require(TVPlayerTarget(film: show, season: 2, episode: 3, library: owned))
        #expect(episode.link(play: true)?.absoluteString == "infuse://series/157-2-3?play")
        #expect(TVPlayerTarget(film: show, season: 2, episode: 4, library: owned) == nil)
        #expect(TVPlayerTarget(film: show, season: 0, episode: 3, library: owned) == nil)
    }

    @Test func infuseActionOnlyOffersVersionChoiceForAnIdentifiableMovieOrEpisode() throws {
        let multiple = try library(count: 2)
        let movie = try film()
        let show = try film("TV")
        let single = try library()
        #expect(TVPlayerTarget(film: movie, season: 1, episode: nil, library: single)?.actionTitle == "Infuse 选项")
        #expect(TVPlayerTarget(film: movie, season: 1, episode: nil, library: multiple)?.actionTitle == "在 Infuse 选版")
        #expect(TVPlayerTarget(film: show, season: 2, episode: 3, library: single)?.actionTitle == "Infuse 选项")
        #expect(TVPlayerTarget(film: show, season: 2, episode: 3, library: multiple)?.actionTitle == "在 Infuse 选版")
        let season = try #require(TVPlayerTarget(film: show, season: 2, episode: nil, library: multiple))
        #expect(season.actionTitle == "Infuse 选项")
        #expect(season.files.isEmpty)
        let unmatched = try film(mid: "unmatched")
        #expect(TVPlayerTarget(film: unmatched, season: 1, episode: nil, library: multiple)?.actionTitle == "Infuse 选项")
    }

    @Test(arguments: ["DB:157", "0", "157?play", "0157", "unmatched"])
    func localIDsCannotBecomePlayerLinks(_ id: String) throws {
        let movie = try film(mid: id)
        let target = try #require(TVPlayerTarget(film: movie, season: 1, episode: nil, library: try library()))
        #expect(target.link(play: false) == nil)
        #expect(target.link(play: true) == nil)
    }

    @Test func ambiguousPlaybackNeverSelectsTheFirstVersion() throws {
        let movie = try film()
        for holdings in [try library(count: 2), try library(complete: false)] {
            let target = try #require(TVPlayerTarget(film: movie, season: 1, episode: nil, library: holdings))
            #expect(target.link(play: true) == nil)
            #expect(target.link(play: false)?.absoluteString == "infuse://movie/157")
        }
        let empty = try library(count: 0)
        #expect(TVPlayerTarget(film: movie, season: 1, episode: nil, library: empty) == nil)
    }

    @Test(arguments: ["E03", "S02", "S02E03-E04", "S02E03E04", "S02E0"])
    func ambiguousEpisodeCannotBeAssociatedWithASingleFile(_ label: String) throws {
        let json = #"{"id":8,"revision":1,"title":"试映","state":"complete","type":"TV","tmdbid":"157","episode":"\#(label)","unread":false,"events":[]}"#
        let item = try decoder.decode(InboxItem.self, from: Data(json.utf8))
        #expect(item.singleEpisode == nil)
        #expect(item.statusTitle == "正在入库")
    }

    @Test func versionsKeepSeparateSubtitleTargets() throws {
        let holdings = try library(count: 2)
        let show = try film("TV")
        let targets = holdings.files(episode: 3).compactMap {
            SubtitleTarget(film: show, file: $0, season: 2, episode: 3)
        }
        #expect(Set(targets).count == 2)
        #expect(targets.allSatisfy { $0.episodeLabel == "S02E03" && $0.fields["path"] == nil })
        #expect(SubtitleTarget(film: show, file: holdings.versions[0], season: 2, episode: nil) == nil)
    }

    @Test func blockedDownloadPreview() throws {
        for free in ["null", "50", "150"] {
            let json = #"{"reference":"p","size":100,"profiles":[{"id":"q","label":"qb"}],"setting":"q","disk":"a","disks":[{"id":"a","label":"A","free":\#(free)}],"rename":false,"ticket":"opaque","method":"save"}"#
            let preview = try decoder.decode(DownloadPreview.self, from: Data(json.utf8))
            #expect(preview.permitted == (free == "150"))
        }
    }

    @MainActor @Test func calendarWeekCrossesYearBoundary() throws {
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://row9.invalid")))
        let agenda = TVAgenda(session: CompanionSession(api: api))
        agenda.selected = try #require(BroadcastDay.parse("2026-12-26"))
        agenda.week(1)
        #expect(BroadcastDay.iso(agenda.selected) == "2027-01-02")
        #expect(BroadcastDay.days(around: agenda.selected, month: false).map(BroadcastDay.iso).first == "2026-12-28")
        agenda.week(-1)
        #expect(BroadcastDay.iso(agenda.selected) == "2026-12-26")
    }
}

@MainActor
private extension TVTests {
    func artworkSession() -> CompanionSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TVArtworkProtocol.self]
        return CompanionSession(api: NastoolAPIClient(baseURL: URL(string: "https://row9.invalid")!,
                                                       session: URLSession(configuration: config)))
    }

    func cover(_ path: String?, target: FilmLogoTarget? = nil, alternate: String? = nil) -> CoverRequest {
        let source = CoverSource(path: path, poster: "/poster", target: target, alternate: alternate)
        return CoverRequest(source: source, pixels: 1600, framed: false)
    }
}

extension TVTests {
    @MainActor @Test(arguments: [true, false])
    func slowLogoJoinsFirstVisitWithOrWithoutBackdrop(_ hasStill: Bool) async throws {
        let session = artworkSession()
        let stage = CoverStage<String>()
        let target = try #require(FilmLogoTarget(try film(), library: false))
        let item = cover(hasStill ? "/still" : nil, target: target)
        await stage.present("First", request: item, session: session, progressive: true)
        let frame = stage.frame("First", source: item.source)
        #expect((frame.still != nil) == hasStill)
        #expect(frame.logo != nil)
        #expect(frame.logo === session.filmLogos.cached(target.key))
    }

    @MainActor @Test func lateTitleCannotReplaceNewSelection() async throws {
        let session = artworkSession()
        let stage = CoverStage<String>()
        let first = cover("/first", target: try FilmLogoTarget(film(), library: false))
        let pending = Task { await stage.present("Old", request: first, session: session, progressive: true) }
        try await Task.sleep(for: .milliseconds(120))
        await stage.present("Current", request: cover("/next"), session: session, progressive: true)
        await pending.value
        #expect(stage.shown?.value == "Current")
        #expect(stage.shown?.logo == nil)
        #expect(stage.shown?.still != nil)
    }

    @MainActor @Test func releaseDeadlineDoesNotMeanStillFailed() async throws {
        let session = artworkSession()
        let stage = CoverStage<String>()
        let slow = cover("/slow")
        await stage.present("First", request: cover("/first"), session: session, progressive: true)
        let pending = Task { await stage.present("Slow", request: slow, session: session, progressive: true) }
        try await Task.sleep(for: .milliseconds(80))
        #expect(stage.frame("Slow", source: slow.source).value == "First")
        let limit = ContinuousClock.now + .seconds(2)
        while stage.shown?.value != "Slow", ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        let intermediate = stage.frame("Slow", source: slow.source)
        #expect(!intermediate.settled)
        #expect(TVBackdropFrame(intermediate).poster == nil)
        await pending.value
        #expect(stage.shown?.still != nil)
        #expect(stage.shown?.settled == true)
    }

    @MainActor @Test func alternateStillBeforePosterAndUniqueThumbnailCandidates() async throws {
        let session = artworkSession()
        let stage = CoverStage<String>()
        let primary = cover("/missing", alternate: "/still")
        await stage.present("A", request: primary, session: session, progressive: true)
        #expect(stage.shown?.still != nil)
        let missing = cover("/missing-again")
        await stage.present("B", request: missing, session: session, progressive: true)
        let frame = stage.frame("B", source: missing.source)
        #expect(frame.still == nil)
        #expect(TVBackdropFrame(frame).poster == "/poster")
        let base = session.api.baseURL
        let paths = TVArtwork.candidates(["/missing", "/missing", nil, "/still"], baseURL: base, pixels: 180, wide: false)
        #expect(paths.map(\.url.path) == ["/missing", "/still"])
        let thumbnail = await TVArtworkCache().cards.firstAvailable(paths, api: session.api)
        #expect(thumbnail != nil)
    }

    @MainActor @Test func posterPreloadIsBoundedToSameOriginAndSkipsRepeatedEpisodes() throws {
        let base = try #require(URL(string: "https://row9.invalid"))
        let poster = "https://image.tmdb.org/t/p/w500/scene.jpg"
        let assets = TVArtwork.candidates([poster, "/mediaserver/image", "https://other.invalid/tmdb/image",
                                          "https://row9.invalid:1234/tmdb/image", "file:///private/image"],
                                         baseURL: base, pixels: 180, wide: false)
        #expect(assets.map { $0.canPreload(from: base) } == [true, false, false, false])
        let first = CoverSource(path: nil, poster: poster)
        let second = CoverSource(path: "/second")
        let third = CoverSource(path: "/third")
        #expect(CoverArtwork.neighbours([first, first, second, third], excluding: nil,
                                        includePosters: true) == [first, second])
    }
}

private final class TVArtworkProtocol: URLProtocol {
    private var reply: DispatchWorkItem?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { reply?.cancel() }

    override func startLoading() {
        guard let url = request.url else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let metadata = url.path.hasSuffix("/info")
            let data = metadata ? Data(#"{"logo":"/tmdb/logo?kind=MOV&id=157"}"#.utf8)
                : UIGraphicsImageRenderer(size: CGSize(width: 64, height: 32)).pngData { _ in }
            let response = HTTPURLResponse(url: url, statusCode: url.path.hasPrefix("/missing") ? 404 : 200,
                                           httpVersion: nil, headerFields: ["Content-Type": metadata ? "application/json" : "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        reply = work
        let delay = url.path == "/slow" ? 950 : url.path == "/tmdb/logo" ? 360 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }
}
