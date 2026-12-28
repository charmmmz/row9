import Foundation
import Testing
import UIKit
@testable import Row9TV

struct TVDetailFactsTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func editionTabsDescribeTheFilesWithoutFillingInMissingMetadata() throws {
        let uhd = try decode(FilmHoldings.Version.self, #"{"resolution":"2160p"}"#)
        let hd = try decode(FilmHoldings.Version.self, #"{"resolution":"1080p"}"#)
        let unknown = try decode(FilmHoldings.Version.self, "{}")
        let director = try decode(FilmHoldings.Version.self, #"{"resolution":"4K","cut":{"label":"导演剪辑版","name":"Director"}}"#)
        let cinema = try decode(FilmHoldings.Version.self, #"{"resolution":"2160p","cut":{"label":"院线版","name":"Theatrical"}}"#)
        #expect(TVEditionSummary(files: []) == nil)
        #expect(TVEditionSummary(files: [uhd]) == nil)
        #expect(TVEditionSummary(files: [uhd, hd])?.title == "2 个版本 · 4K / FHD")
        #expect(TVEditionSummary(files: [director, cinema])?.title == "2 个版本 · 导演剪辑版 / 院线版")
        #expect(TVEditionSummary(files: [uhd, unknown])?.title == "2 个版本")
    }

    @Test func episodeStripOnlyUsesCurrentFilesWithAvailableImages() throws {
        let library = try decode(FilmHoldings.self, """
            {"local":true,"complete":true,"versions":[],"episodes":{"1":[{}],"2":[{}]},
             "episode_details":{"1":{"title":"第一集","still":" /frame/1 ","runtime_minutes":48},
                                "2":{"title":"第二集","still":"   ","runtime_minutes":0},
                                "3":{"still":"/stale"}}}
            """)
        let guide = FilmEpisodes(season: 2, total: 3, lastAired: nil, canCheckLibrary: true,
                                 holdings: library, subscription: nil, transfers: [], requested: nil)
        #expect(guide.hasStills(in: library, excluding: []))
        #expect(!guide.hasStills(in: library, excluding: ["/frame/1"]))
        #expect(!guide.hasStills(in: nil, excluding: []))
        #expect(guide.tvSummary == "已入库 2 / 3 集")
        #expect(library.episode_details?["1"]?.duration == "48 分钟")
        #expect(library.episode_details?["2"]?.duration == nil)
        let old = try decode(FilmHoldings.self, #"{"local":true,"complete":true,"versions":[],"episodes":{"1":[{}]}}"#)
        #expect(!guide.hasStills(in: old, excluding: []))
    }

    @Test func episodeStatusRequiresAnAiredEpisodeAndCompleteInventoryForGaps() throws {
        let aired = FilmCatalog.Aired(season: 2, episode: 20)
        func guide(complete: Bool, last: FilmCatalog.Aired?) throws -> FilmEpisodes {
            let inventory = try decode(FilmHoldings.self, """
                {"local":true,"complete":\(complete),"versions":[],"episodes":{"18":[{"resolution":"1080p"}]}}
                """)
            return FilmEpisodes(season: 2, total: 24, lastAired: last, canCheckLibrary: true,
                                holdings: inventory, subscription: nil, transfers: [], requested: nil)
        }
        let list = try guide(complete: true, last: aired)
        #expect(list.visible(onlyMissing: true).map(\.id) == Array(1...17) + [19, 20])
        #expect(list.rows[17].tvState(season: 2, lastAired: aired).status == "已入库")
        #expect(list.rows[20].tvState(season: 2, lastAired: aired).status == "未播出")
        let partial = try guide(complete: false, last: aired)
        #expect(partial.gaps.isEmpty)
        #expect(partial.rows[16].tvState(season: 2, lastAired: aired).status == "待核对")
        let unknown = try guide(complete: true, last: nil)
        #expect(unknown.gaps.isEmpty)
        #expect(unknown.rows[20].tvState(season: 2, lastAired: nil).status == "播出待定")
    }

    @Test func titlesWaitForLibraryThenFallBackWithoutCrossingPermissions() throws {
        let film = try decode(CompanionFilm.self, #"{"key":"TV:2","type":"TV","tmdbid":"2","title":"测试剧","item_id":"copy1"}"#)
        let base = try #require(URL(string: "https://row9.invalid"))
        let library = "/mediaserver/image?image_type=Logo&item_id=copy1&tag=a"
        let online = "/tmdb/logo?kind=TV&id=2"
        func source(_ local: String?, allowed: Bool = true, legacy: Bool = false, pending: Bool = false) -> TVTitleSource {
            TVTitleSource(film: film, canReadLibrary: allowed, legacy: legacy, local: local, online: online,
                          loadingLibrary: pending, loadingCatalog: false)
        }
        #expect(source(nil, pending: true).url(baseURL: base, failed: []) == nil)
        let primary = try #require(source(library).url(baseURL: base, failed: []))
        #expect(primary.path == "/mediaserver/image")
        let fallback = try #require(source(library).url(baseURL: base, failed: [primary]))
        #expect(fallback.path == "/tmdb/logo")
        #expect(source(library).url(baseURL: base, failed: [primary, fallback]) == nil)
        #expect(source("/mediaserver/image?image_type=Backdrop").url(baseURL: base, failed: []) == fallback)
        #expect(source(library, allowed: false, pending: true).url(baseURL: base, failed: []) == fallback)
        #expect(source(library, allowed: false).key != source(library).key)
        #expect(source(library, legacy: true).url(baseURL: base, failed: []) == nil)
    }

    @MainActor @Test func headingFontAndRatingMarksAreBundled() throws {
        let font = try #require(UIFont(name: "SourceHanSerifCN-SemiBold", size: 48))
        #expect(font.familyName == "Source Han Serif CN")
        for source in ["douban", "imdb", "tmdb", "rotten_tomatoes", "rotten_popcorn", "letterboxd", "metacritic"] {
            let asset = try #require(HomeRatingLogo.assetName(for: source))
            #expect(UIImage(named: asset) != nil)
        }
    }

    @Test func localCreditsKeepCreatorsRolesAndUnidentifiedNames() throws {
        let details = try decode(FilmCatalog.self, """
        {"directors":["导演","导演"],"cast":["同名","未识别"],
         "people":[{"id":"1","role":"actor","name":"同名","character":"小满"},
                   {"id":"3","role":"creator","name":"导演"},
                   {"id":"2","role":"actor","name":"同名","character":"站长"},
                   {"id":"1","role":"actor","name":"同名","character":"小满"}]}
        """)
        let people = details.tvCredits
        #expect(people.map(\.name) == ["导演", "同名", "同名", "未识别"])
        #expect(people.compactMap(\.personID) == [3, 1, 2])
        #expect(people.compactMap(\.character) == ["小满", "站长"])
        #expect(people.last?.personID == nil)
    }

    @Test func checkedHoldingsOverrideAnOlderCalendarStatusWithoutLosingTheDate() throws {
        var film = try decode(CompanionFilm.self, #"{"key":"MOV:8","type":"MOV","title":"试映","local":true}"#)
        film.calendarNote = "数字发行 · 2026-12-27 · US · 已入库"
        film.releaseSchedule = MovieReleaseSchedule(dates: ["US": ["数字发行": "2026-12-27"]],
                                                    region: "US", today: "2026-12-26", status: "已入库")
        #expect(film.tvCalendarNote(inLibrary: false) == "数字发行 · 2026-12-27 · US")
        #expect(film.tvCalendarNote(inLibrary: nil) == film.calendarNote)
        let updated = try #require(TVReleaseFacts(film: film, region: "US", response: nil, inLibrary: false))
        #expect(updated.status == nil)
        #expect(updated.phase.day == "2026-12-27")
    }

    @Test func supplementalRequestsCheckPagePermissionProviderAndMediaType() throws {
        let movie = try decode(CompanionFilm.self, #"{"key":"MOV:12","tmdbid":"12","type":"MOV","title":"新片"}"#)
        let tv = try decode(CompanionFilm.self, #"{"key":"TV:12","tmdbid":"12","type":"TV","title":"剧集"}"#)
        let catalog = try decode(FilmCatalog.self, #"{"imdb_id":"tt1234567"}"#)
        let denied = TVFactRequest(film: movie, catalog: catalog, permissions: ["系统设置"], movieReleases: true)
        #expect(denied.ratings == nil && denied.releases == nil)
        let allowed = TVFactRequest(film: movie, catalog: catalog, permissions: ["我的媒体库"], movieReleases: true)
        #expect(allowed.ratings == "films/MOV/ratings/tt1234567")
        #expect(allowed.releases == "films/MOV/12/releases")
        let series = TVFactRequest(film: tv, catalog: catalog, permissions: ["资源搜索"], movieReleases: true)
        #expect(series.ratings == "films/TV/ratings/tt1234567")
        #expect(series.releases == nil)
        let malformed = try decode(FilmCatalog.self, #"{"imdb_id":"tt1234567?q=x"}"#)
        let old = TVFactRequest(film: movie, catalog: malformed, permissions: ["探索"], movieReleases: false)
        #expect(old.ratings == nil && old.releases == nil)
    }

    @Test func ratingsKeepTheListAndLibraryScoresWithinTwoRows() throws {
        let movie = try decode(CompanionFilm.self, """
        {"key":"MOV:12","tmdbid":"12","type":"MOV","title":"新片","rating":{"label":"Trakt","display":"8.1"}}
        """)
        let catalog = try decode(FilmCatalog.self, #"{"vote":7.3,"library_rating":8.5}"#)
        let local = TVDetailScore.scores(film: movie, catalog: catalog)
        #expect(local.map(\.id) == ["tmdb", "library", "trakt"])
        let library = try #require(local.first { $0.id == "library" })
        #expect(library.label == "片库评分")
        #expect(library.mark(server: "Jellyfin") == "jellyfin-logo")
        #expect(library.mark(server: "emby") == "mark-emby")
        #expect(library.mark(server: nil) == nil)
        #expect(local.first?.mark(server: "jellyfin") == "rating-tmdb")
        let sources = ["mdb", "tomatoes", "rt", "imdb", "tmdb", "douban", "popcorn", "metacritic", "letterboxd", "rogerebert"]
        let rows = TVDetailScore.scores(film: movie, catalog: catalog,
            douban: HomeMediaRating(source: "douban", label: "豆瓣", displayText: "8.3"),
            external: sources.map { HomeMediaRating(source: $0, label: $0, displayText: "7") })
        #expect(rows.map(\.id) == ["douban", "imdb", "rotten_tomatoes", "tmdb", "rotten_popcorn", "metacritic", "library", "trakt"])
        #expect(rows.first?.logo == "rating-douban")
        #expect(rows.first?.value == "8.3")
        #expect(rows.last?.value == "8.1")
    }

    @Test func doubanVoteDoesNotBecomeTMDBOrAReleaseLookup() throws {
        let film = try decode(CompanionFilm.self, """
        {"key":"MOV:DB:1","type":"MOV","tmdbid":"DB:1","title":"试映","rating":{"label":"豆瓣","display":"8.2"}}
        """)
        let catalog = try decode(FilmCatalog.self, #"{"vote":8.6,"library_rating":0}"#)
        let path = TVFactRequest(film: film, catalog: catalog, permissions: ["探索"], movieReleases: true)
        #expect(path.releases == nil)
        let scores = TVDetailScore.scores(film: film, catalog: catalog,
            external: [HomeMediaRating(source: "imdb", label: "IMDb", displayText: "0.0")])
        #expect(scores.map(\.id) == ["douban"])
        #expect(scores.first?.value == "8.6")
    }

    @Test func localReleasesUseTheAccountRegionAndKeepTheCalendarSeed() throws {
        var film = try decode(CompanionFilm.self, #"{"key":"MOV:8","type":"MOV","title":"试映","item_id":"local"}"#)
        film.releaseSchedule = MovieReleaseSchedule(dates: ["US": ["影院上映": "2026-11-01", "数字发行": "2026-12-27"]],
                                                    region: "US", today: "2026-12-26", status: "")
        let initial = try #require(TVReleaseFacts(film: film, region: "US", response: nil))
        #expect(initial.status == "已入库")
        #expect(initial.phase.countdown == "明天")
        let other = MovieReleaseSchedule.Response(dates: ["GB": ["数字发行": "2027-01-20"]], today: "2026-12-27")
        let kept = try #require(TVReleaseFacts(film: film, region: "US", response: other))
        #expect(kept.phase.day == "2026-12-27")
        #expect(kept.phase.countdown == "今天")
        #expect(TVReleaseFacts(film: film, region: "JP", response: other) == nil)
        let past = MovieReleaseSchedule.Response(dates: ["US": ["数字发行": "2026-12-27", "实体发行": "2027-01-20"]],
                                                 today: "2027-02-01")
        #expect(TVReleaseFacts(film: film, region: "US", response: past)?.phase.name == "实体发行")
    }
}
