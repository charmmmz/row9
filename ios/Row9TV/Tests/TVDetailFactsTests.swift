import Foundation
import Testing
@testable import Row9TV

struct TVDetailFactsTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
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
