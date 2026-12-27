import Foundation
import Testing
@testable import Row9TV

struct TVBrowsingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func episodeFormatsFollowTheCurrentFile() throws {
        let film = try decode(CompanionFilm.self, """
        {"key":"TV:902","type":"TV","title":"末班来信","season":2,"spec_episode":3,
         "local":true,"resolution":"4K","effect":"DV"}
        """)
        let library = try decode(FilmHoldings.self, """
        {"local":true,"complete":true,"versions":[],"episodes":{"4":[{"resolution":"1080p"}]}}
        """)
        #expect(film.tvDetailFormats(season: 2, episode: 3, holdings: nil)?.hasPicture == true)
        #expect(film.tvDetailFormats(season: 3, episode: 3, holdings: nil) == nil)
        #expect(film.tvDetailFormats(season: 2, episode: 4, holdings: nil) == nil)
        #expect(film.tvDetailFormats(season: 2, episode: nil, holdings: library) == nil)
        #expect(film.tvDetailFormats(season: 2, episode: 3, holdings: library) == nil)
        let current = film.tvDetailFormats(season: 2, episode: 4, holdings: library)
        #expect(current?.hasPicture == true)
        #expect(current?.range == nil)
    }

    @Test func calendarKeepsTheSelectedMovieDateInsteadOfTheNextRelease() throws {
        let month = try decode(CalendarMonth.self, """
        {"today":"2026-12-26","pending":false,"partial":false,"searches":[],"history":[],
         "events":[{"date":"2026-12-30","key":"MOV:903","type":"MOV","tmdbid":"903",
                    "title":"长夜尽头","region":"US","name":"实体发行","local":true}],
         "releases":{"903":{"US":{"数字发行":"2026-12-27","实体发行":"2026-12-30"}}}}
        """)
        let entries = CalendarEntry.merge(month: month, scheduled: [], movies: [], shows: [],
                                          kind: "all", only: false, digitalOnly: true, region: "US")
        let film = try #require(entries.first?.tvDetailFilm)
        #expect(film.releaseSchedule?.digital == "2026-12-27")
        #expect(film.calendarNote == "实体发行 · 2026-12-30 · US · 已入库")
    }

    @MainActor @Test func taskRoutePreservesSearchAndEpisodeIdentity() throws {
        let item = try decode(InboxItem.self, """
        {"id":39,"revision":1,"state":"ready","title":"末班来信","tmdbid":"902","type":"TV",
         "episode":"S02E03","unread":false,"events":[]}
        """)
        let film = try #require(CompanionFilm(task: item))
        let store = TVActivityStore()
        #expect(store.task(for: film, season: 2, episode: 3, origin: item)?.id == item.id)
        #expect(store.task(for: film, season: 2, episode: 4, origin: item) == nil)
        #expect(store.task(for: film, season: 3, episode: 3, origin: item) == nil)
        let nav = TVNavigation()
        nav.tab = .search
        nav.push(.activity(item.id))
        nav.push(.detail(film, episode: 3, origin: item))
        nav.path.removeLast()
        guard case .activity(let id) = nav.path.last?.screen else {
            Issue.record("返回时丢失原任务")
            return
        }
        #expect(id == item.id)
        nav.path.removeLast()
        #expect(nav.tab == .search && nav.path.isEmpty)
    }
}

extension TVBrowsingTests {
    private func activityPage(_ pairs: [(Int, Int)], more: Bool = true) throws -> InboxPage {
        let items = pairs.map { id, revision in
            #"{"id":\#(id),"revision":\#(revision),"title":"同一片名","state":"ready","unread":false,"events":[]}"#
        }
        return try decode(InboxPage.self, """
        {"items":[\(items.joined(separator: ","))],"revision":49,"issues":0,"unread":0,"more":\(more)}
        """)
    }

    @Test func receiptCannotSelectAnotherTransferOrAnOlderRecord() throws {
        let first = try decode(QueueTransfer.self, #"{"id":"a","title":"同一片名","activity":3,"state":"Downloading","progress":54}"#)
        let second = try decode(QueueTransfer.self, #"{"id":"b","title":"同一片名","activity":8,"state":"Queued","noprogress":true}"#)
        let records = try activityPage([(3, 44), (3, 48), (1, 30)]).items
        #expect(TVActivityEntry.forReceipt(9, transfers: [first, second], records: records).isEmpty)
        let live = TVActivityEntry.forReceipt(8, transfers: [first, second], records: records)
        #expect(live.first?.id == "q:b")
        #expect(live.first?.progress == nil)
        let done = TVActivityEntry.forReceipt(3, transfers: [second], records: records)
        guard case .record(let saved) = done.first else {
            Issue.record("离队后应按任务编号核对入库状态")
            return
        }
        #expect(saved.revision == 48)
        let selected = TVActivityEntry.transfer(first).selection
        #expect(selected.resolve(in: [.transfer(second), .record(records[2])]) == nil)
        #expect(selected.resolve(in: [.transfer(second)] + done)?.id == "a:3")
    }

    @MainActor @Test func activityPaginationSurvivesRefreshAndIsolatesViews() throws {
        let feed = TVActivityFeed()
        let recent = TVActivityQuery()
        feed.receive(try activityPage([(4, 48), (3, 42)]), for: recent)
        #expect(feed.before == 42)
        feed.receive(try activityPage([(3, 42), (2, 36)]), for: recent, next: true)
        #expect(feed.records.map(\.id) == [4, 3, 2])
        #expect(feed.before == 36)
        feed.receive(try activityPage([(5, 49), (4, 48)]), for: recent, keepTail: true)
        #expect(feed.records.map(\.id) == [5, 4, 3, 2])
        #expect(feed.before == 36)
        feed.receive(try activityPage([(2, 36)]), for: recent, next: true)
        #expect(feed.before == nil)
        feed.receive(try activityPage([(2, 36)], more: false), for: TVActivityQuery(tab: "issues"))
        #expect(feed.records.map(\.id) == [2])
    }

    @Test func activityQueueAliasesAreExplicitAndItemRequestsStayScoped() {
        let words = TVActivityQuery(tab: "issues", term: "来信")
        #expect(words.fields(before: 45) == ["tab": "issues", "q": "来信", "before": "45"])
        let matched = TVActivityQuery(tab: "completed", term: "来信", aliases: true)
        #expect(matched.fields(before: nil)["queue"] == "1")
        let exact = TVActivityQuery(tab: "issues", term: "来信", item: 32, aliases: true)
        #expect(exact.fields(before: 50) == ["item": "32"])
    }
}
