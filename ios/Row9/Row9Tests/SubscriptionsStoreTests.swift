import XCTest
@testable import Row9

@MainActor
final class SubscriptionDraftTests: XCTestCase {
    private func settings(owned: Bool? = nil, entries: [SubscriptionSettings.Entry] = [],
                          future: String = "") -> SubscriptionSettings {
        SubscriptionSettings(
            options: .init(quality: ["4k", "1080p", "720p"], source: ["WEB"], audio: ["Atmos"], rss: ["A"], search: ["B"]),
            entries: entries,
            seasons: [.init(number: 1, total: 3, owned: [1, 2, 3]), .init(number: 2, total: 4, owned: [1, 2]),
                      .init(number: 3, total: 5, owned: []), .init(number: 5, total: 4, owned: nil),
                      .init(number: 6, total: 0, owned: [])], movieOwned: owned, future: future)
    }

    func testReleaseSelectionRequiresServerSupportAndPreservesExistingWeights() throws {
        let old = SubscriptionDraft(settings(), isTV: false, season: 0)
        XCTAssertNil(old.rules.payload["selection"])
        let data = Data("""
        {"options":{"quality":["4k"],"source":[],"audio":[],"rss":[],"search":[],
                    "selection":{"order":"seeder","weight":5}},
         "entries":[{"number":1,"id":9,"revision":"old","busy":false,"upgrade":false,"start":1,
                     "rules":{"quality":"4k","source":[],"audio":[],"rss":[],"search":[],"team":"","word":""}},
                    {"number":2,"id":10,"revision":"saved","busy":false,"upgrade":false,"start":1,
                     "rules":{"quality":"4k","source":[],"audio":[],"rss":[],"search":[],"team":"","word":"",
                              "selection":{"mode":"score","weight":15}}}],
         "seasons":[{"number":1,"total":3},{"number":2,"total":3},{"number":3,"total":4}],"future":""}
        """.utf8)
        let settings = try JSONDecoder().decode(SubscriptionSettings.self, from: data)
        let options = try XCTUnwrap(settings.options.selection)
        let legacy = SubscriptionDraft(settings, isTV: true, season: 1)
        XCTAssertNil(legacy.rules.payload["selection"])
        let existing = SubscriptionDraft(settings, isTV: true, season: 2)
        XCTAssertEqual(existing.rules.selection?.weight, 15)
        var draft = SubscriptionDraft(settings, isTV: true, season: 3)
        XCTAssertEqual(draft.rules.selection, options.choice(.score))
        XCTAssertEqual(draft.rules.selection?.weight, 5)
        for mode in SubscriptionSelection.Mode.allCases {
            draft.rules.selection = options.choice(mode)
            let body = try JSONSerialization.data(withJSONObject: draft.payload())
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let rules = try XCTUnwrap(object["rules"] as? [String: Any])
            let choice = try XCTUnwrap(rules["selection"] as? [String: Any])
            XCTAssertEqual(choice["mode"] as? String, mode.rawValue)
            XCTAssertEqual(choice["weight"] as? Int, mode == .score ? 5 : nil)
        }
    }

    func testMovieUpgradeDefaultsAndManualOverride() throws {
        XCTAssertFalse(SubscriptionDraft(settings(), isTV: false, season: 1).movieUpgrade)
        XCTAssertFalse(SubscriptionDraft(settings(owned: false), isTV: false, season: 1).movieUpgrade)
        var draft = SubscriptionDraft(settings(owned: true), isTV: false, season: 1)
        XCTAssertTrue(draft.movieUpgrade)
        draft.movieUpgrade = false
        draft.rules.quality = "4k"
        let items = try XCTUnwrap(draft.payload()["items"] as? [[String: any Sendable]])
        XCTAssertEqual(items.first?["upgrade"] as? Bool, false)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(draft.payload()))
    }

    func testUnownedAndUnknownNeverUpgradeAndSelectionRespectsBounds() throws {
        var draft = SubscriptionDraft(settings(), isTV: true, season: 2)
        XCTAssertEqual(draft.rows.filter(\.selected).map(\.id), [2])
        XCTAssertEqual(draft.rows.map(\.mode), ["洗版", "补缺", "", "", ""])
        draft.selectMissing()
        XCTAssertEqual(draft.rows.filter(\.selected).map(\.id), [2, 3])
        draft.rows[1].manualUpgrade = true
        draft.rows[1].start = 3
        XCTAssertFalse(draft.rows[1].upgrade)
        XCTAssertEqual(draft.rows[1].mode, "第 3 集起")
        draft.rows[1].start = 1
        XCTAssertTrue(draft.rows[1].upgrade)
        draft.rows[2].start = 6
        XCTAssertFalse(draft.canSave)
    }

    func testNoncontiguousSeasonsShareFiltersAndKeepIndividualSettings() throws {
        var draft = SubscriptionDraft(settings(), isTV: true, season: 1)
        draft.rows[2].selected = true
        draft.rows[2].start = 3
        draft.rules.audio = ["Atmos"]
        draft.rules.source = ["WEB"]
        draft.future = true
        XCTAssertTrue(draft.canSave)
        let data = try JSONSerialization.data(withJSONObject: draft.payload())
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try XCTUnwrap(body["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["number"] as? Int }, [1, 3])
        XCTAssertEqual(items.compactMap { $0["start"] as? Int }, [1, 3])
        XCTAssertEqual(items.compactMap { $0["upgrade"] as? Bool }, [true, false])
        XCTAssertEqual((body["future"] as? [String: Any])?["enabled"] as? Bool, true)
        XCTAssertEqual((body["rules"] as? [String: Any])?["audio"] as? [String], ["Atmos"])
    }

    func testEditingAndAddingOtherSeasonsDoNotOverwriteEachOther() throws {
        let entry = SubscriptionSettings.Entry(id: 7, number: 1, start: 2, limit: nil, revision: "rev",
                                                busy: false, upgrade: false, rules: SubscriptionConditions(quality: "4k"))
        let data = settings(entries: [entry], future: "previous")
        let edit = SubscriptionDraft(data, isTV: true, season: 1)
        XCTAssertFalse(edit.rows[0].upgrade)
        XCTAssertEqual(edit.rows[0].start, 2)
        XCTAssertEqual(edit.rules.quality, "4k")
        XCTAssertNil(edit.payload()["future"])
        let cancel = try XCTUnwrap(edit.payload(cancel: true)["items"] as? [[String: any Sendable]])
        XCTAssertEqual(cancel.first?["revision"] as? String, "rev")
        var add = SubscriptionDraft(data, isTV: true, season: 1, adding: true)
        XCTAssertFalse(add.canSave)
        add.future = false
        XCTAssertTrue(add.canSave)
        add.selectMissing()
        XCTAssertFalse(add.rows[0].selectable)
        XCTAssertEqual(add.rows.filter(\.selected).map(\.id), [2, 3])
    }
}

@MainActor
final class SubscriptionsStoreTests: XCTestCase {
    func testStartIsNotProgressAndHidesEarlierDates() async throws {
        let api = SubscriptionsAPISpy()
        let row = try JSONDecoder().decode(SubscriptionItem.self, from: Data("""
        {"id":12,"name":"Series","tmdbid":42,"season":"S01","total":6,"current_ep":2,"lack":5}
        """.utf8))
        XCTAssertEqual(row.progress?.completed, 0)
        XCTAssertEqual(row.progress?.total, 5)
        api.tvShows = ["12": row]
        let store = SubscriptionsStore(api: api)
        await store.load()
        XCTAssertEqual(store.events.map(\.broadcast.label), ["S01E02"])
        let upgrade = try JSONDecoder().decode(SubscriptionItem.self, from: Data("""
        {"id":12,"season":"S01","total":6,"current_ep":1,"lack":6,"over_edition":true}
        """.utf8))
        XCTAssertNil(upgrade.progress)
    }

    func testCalendarUsesLocalDaysAndCompleteMondayFirstWeeks() throws {
        let day = try XCTUnwrap(BroadcastDay.parse("2024-02-29"))
        XCTAssertEqual(day, BroadcastDay.calendar.startOfDay(for: day))
        XCTAssertNil(BroadcastDay.parse("2025-02-29"))
        XCTAssertNil(BroadcastDay.parse("2026-13-01"))
        XCTAssertNil(BroadcastDay.parse("2026-12"))
        let month = BroadcastDay.days(around: day, month: true)
        XCTAssertEqual(month.count, 35)
        XCTAssertEqual(month.first, BroadcastDay.parse("2024-01-29"))
        XCTAssertEqual(month.last, BroadcastDay.parse("2024-03-03"))
        let week = BroadcastDay.days(around: try XCTUnwrap(BroadcastDay.parse("2027-01-01")), month: false)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.first, BroadcastDay.parse("2026-12-28"))
        XCTAssertEqual(week.last, BroadcastDay.parse("2027-01-03"))
    }

    func testScheduleKeepsDifferentSeasonsAndSameDayEpisodesAndRefreshesCache() async throws {
        let api = SubscriptionsAPISpy()
        api.movies = ["1": try makeSubscription(id: "1", name: "Film", mediaID: "42")]
        api.tvShows = [
            "1": try makeSubscription(id: "1", name: "Series", season: "S01", mediaID: "42"),
            "2": try makeSubscription(id: "2", name: "Series", season: "2", mediaID: "42"),
            "3": try makeSubscription(id: "3", name: "Series", season: "S02", mediaID: "42")
        ]
        let store = SubscriptionsStore(api: api)
        await store.load()
        await store.load()
        let calls = await api.schedule.requests
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(store.events.map(\.broadcast.label), ["数字发行", "S01E01", "S01E02", "S02E01", "S02E02"])
        XCTAssertEqual(Set(store.events.map(\.id)).count, 5)
        api.tvShows = [:]
        await store.load(refresh: true)
        let refreshed = await api.schedule.requests
        XCTAssertEqual(refreshed.count, 4)
        XCTAssertEqual(store.events.map(\.item.name), ["Film"])
    }

    func testScheduleDistinguishesUnknownDatesFromFailedLookups() async throws {
        let api = SubscriptionsAPISpy()
        api.movies = [
            "1": try makeSubscription(id: "1", name: "Film", mediaID: "42"),
            "2": try makeSubscription(id: "2", name: "Failed", mediaID: "43"),
            "3": try makeSubscription(id: "3", name: "Undated", mediaID: "DB:44"),
            "4": try makeSubscription(id: "4", name: "Keyword")
        ]
        let store = SubscriptionsStore(api: api)
        await store.load()
        let keys = await api.schedule.requests
        XCTAssertEqual(Set(keys.map(\.mediaID)), ["42", "43", "DB:44"])
        XCTAssertEqual(store.scheduleFailures, 1)
        XCTAssertEqual(store.events.map(\.item.name), ["Film"])
        XCTAssertEqual(store.unscheduled.map(\.name), ["Keyword", "Undated"])
        XCTAssertFalse(store.isLoadingSchedule)
        XCTAssertNil(store.errorMessage)
    }

    func testLoadSeparatesMovieAndTVSubscriptions() async throws {
        let api = SubscriptionsAPISpy()
        api.movies = ["1": try makeSubscription(id: "1", name: "Movie One")]
        api.tvShows = ["2": try makeSubscription(id: "2", name: "Show One", season: "1")]
        let store = SubscriptionsStore(api: api)

        await store.load()

        XCTAssertEqual(store.movies.map(\.name), ["Movie One"])
        XCTAssertEqual(store.tvShows.map(\.name), ["Show One"])
    }

    func testAddAndRemoveCallAPI() async throws {
        let api = SubscriptionsAPISpy()
        let store = SubscriptionsStore(api: api)
        let request = AddSubscriptionRequest(name: "Dune", mediaType: .movie, year: "2024", keyword: nil, season: nil, mediaID: nil)
        let item = try makeSubscription(id: "10", name: "Dune")

        await store.add(request)
        await store.remove(item, mediaType: .movie)

        XCTAssertEqual(api.addedRequests, [request])
        XCTAssertEqual(api.removed, ["10:MOV"])
    }
}

private actor ScheduleProbe {
    private(set) var requests = [SubscriptionSource]()

    func fetch(_ key: SubscriptionSource) throws -> [Broadcast] {
        requests.append(key)
        if key.mediaID == "43" { throw URLError(.timedOut) }
        if key.mediaID == "DB:44" { return [] }
        let day = Date(timeIntervalSince1970: 0)
        if key.isMovie { return [Broadcast(date: day, episode: nil, label: "数字发行")] }
        return [2, 1, 2].map { (number: Int) in
            Broadcast(date: day, episode: number, label: "S0\(key.season)E0\(number)")
        }
    }
}

private final class SubscriptionsAPISpy: SubscriptionsAPI, @unchecked Sendable {
    var movies: [String: SubscriptionItem] = [:]
    var tvShows: [String: SubscriptionItem] = [:]
    var addedRequests: [AddSubscriptionRequest] = []
    var removed: [String] = []
    let schedule = ScheduleProbe()
    func fetchBroadcasts(for source: SubscriptionSource, name: String) async throws -> [Broadcast] {
        try await schedule.fetch(source)
    }

    func fetchMovieSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]> {
        NastoolResultResponse(code: 0, success: true, message: nil, msg: nil, total: movies.count, result: movies)
    }

    func fetchTVSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]> {
        NastoolResultResponse(code: 0, success: true, message: nil, msg: nil, total: tvShows.count, result: tvShows)
    }

    func addSubscription(_ request: AddSubscriptionRequest) async throws -> NastoolCommandResponse {
        addedRequests.append(request)
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func removeSubscription(id: String, mediaType: AddSubscriptionRequest.MediaType) async throws -> NastoolCommandResponse {
        removed.append("\(id):\(mediaType.rawValue)")
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }
}

private func makeSubscription(id: String, name: String, season: String? = nil, mediaID: String? = nil) throws -> SubscriptionItem {
    let seasonJSON = season.map { "\"season\": \"\($0)\"," } ?? ""
    let data = Data("""
    {
      "id": "\(id)",
      "name": "\(name)",
      "tmdbid": "\(mediaID ?? "")",
      "year": "2024",
      \(seasonJSON)
      "state": "R",
      "poster": "/poster.jpg",
      "overview": "Subscribed.",
      "total_ep": 10,
      "current_ep": 1,
      "lack": 8
    }
    """.utf8)
    return try JSONDecoder().decode(SubscriptionItem.self, from: data)
}
