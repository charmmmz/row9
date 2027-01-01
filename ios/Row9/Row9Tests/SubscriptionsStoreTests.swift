import SwiftUI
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
    func testSubscriptionLinksPreferExternalHTTPSAndPreservePortAndPath() throws {
        let base = try XCTUnwrap(URL(string: "https://local.example.com"))
        func preferences(_ domain: String) throws -> CalendarPreferences {
            try JSONDecoder().decode(CalendarPreferences.self, from: Data("""
            {"domain":"\(domain)","active":true,"movies":false,"shows":false,"public":false,"items":[],"included":[]}
            """.utf8))
        }
        let path = "/calendar/" + String(repeating: "a", count: 32) + "." + String(repeating: "b", count: 64) + ".ics"
        var choice = try preferences("https://row9.example.com:8443/media/")
        XCTAssertNil(choice.address(base: base, webcal: true))
        choice.path = path
        XCTAssertEqual(choice.address(base: base, webcal: true)?.absoluteString, "webcal://row9.example.com:8443/media" + path)
        XCTAssertEqual(choice.address(base: base, webcal: false)?.absoluteString, "https://row9.example.com:8443/media" + path)
        for invalid in ["http://test.example", "https://bad@host.example", "https://host.example?a=b"] {
            var setting = try preferences(invalid)
            setting.path = path
            XCTAssertNil(setting.address(base: base, webcal: true))
        }
        var fallback = try preferences("")
        fallback.path = path
        XCTAssertEqual(fallback.address(base: base, webcal: false)?.absoluteString, base.absoluteString + path)
        fallback.path = "//host.example"
        XCTAssertNil(fallback.address(base: base, webcal: false))
    }

    func testSavedScheduleCanArriveBeforeOrAfterSubscriptionsWithoutFetchingEachTitle() async throws {
        let api = SubscriptionsAPISpy()
        api.tvShows = ["1": try makeSubscription(id: "1", name: "Show", season: "S02", mediaID: "42")]
        api.movies = ["2": try makeSubscription(id: "2", name: "Film", mediaID: "42")]
        let store = SubscriptionsStore(api: api)
        store.useSnapshot = true
        store.applySchedule(["TV:42:2": [.init(n: 3, date: "2026-01-28", name: "Ep")]])
        await store.load()
        XCTAssertEqual(store.events.map(\.broadcast.label), ["S02E03"])
        store.applySchedule(["MOV:42:0": [.init(n: 0, date: "2026-01-27", name: "数字发行")]])
        await store.load(refresh: true)
        XCTAssertEqual(store.events.map(\.broadcast.label), ["数字发行"])
        let requests = await api.schedule.requests
        XCTAssertTrue(requests.isEmpty)
    }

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

final class ReleaseCalendarTests: XCTestCase {
    func testCalendarFiltersRestoreDigitalReleasesForThisServerAndAccount() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func key(_ account: String, _ host: String = "a.invalid") -> String? {
            NastoolAPIClient(baseURL: URL(string: "https://" + host)!, accountName: account).calendarFiltersKey
        }
        let owner = try XCTUnwrap(key("viewer"))
        var filters = CalendarFilters(key: owner, defaults: defaults)
        filters.selectFormat("数字发行")
        filters.onlySubscribed = true
        filters.showFuture = true
        filters.days = 14
        filters.subscriptionKind = "TV"
        filters.save(key: owner, defaults: defaults)

        var restored = CalendarFilters(key: key("viewer"), defaults: defaults)
        XCTAssertEqual(restored, filters)
        XCTAssertEqual(restored.kind, "MOV")
        XCTAssertEqual(restored.format, "数字发行")
        XCTAssertEqual(CalendarFilters(key: key("other"), defaults: defaults), CalendarFilters(key: nil))
        XCTAssertEqual(CalendarFilters(key: key("viewer", "b.invalid"), defaults: defaults), CalendarFilters(key: nil))

        restored.reset()
        restored.save(key: owner, defaults: defaults)
        let cleared = CalendarFilters(key: owner, defaults: defaults)
        XCTAssertEqual(cleared.kind, "all")
        XCTAssertTrue(cleared.format.isEmpty)
        XCTAssertFalse(cleared.onlySubscribed)
        XCTAssertEqual(cleared.subscriptionKind, "TV")
        XCTAssertTrue(cleared.showFuture)
        XCTAssertEqual(cleared.days, 14)
    }

    func testInvalidCalendarSettingsCannotHideResults() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["kind": "TV", "format": "数字发行", "days": -1, "subscriptionKind": "bad"], forKey: "test")
        var filters = CalendarFilters(key: "test", defaults: defaults)
        XCTAssertEqual(filters.kind, "TV")
        XCTAssertTrue(filters.format.isEmpty)
        XCTAssertEqual(filters.days, 45)
        XCTAssertEqual(filters.subscriptionKind, "all")
        filters.selectFormat("数字发行")
        filters.selectKind("TV")
        XCTAssertEqual(filters.kind, "TV")
        XCTAssertTrue(filters.format.isEmpty)
    }

    func testMovieOverviewAdvancesThroughReleaseDaysAndKeepsCompletedDatesVisible() {
        let dates = ["GLOBAL": ["影院上映": "2026-12-26", "数字发行": "2026-12-28", "实体发行": "2027-01-02"]]
        func schedule(_ today: String) -> MovieReleaseSchedule {
            MovieReleaseSchedule(dates: dates, region: "GLOBAL", today: today, status: "")
        }
        XCTAssertEqual(schedule("2026-12-25").overviewPhase,
                       .init(name: "影院上映", day: "2026-12-26", countdown: "明天"))
        XCTAssertEqual(schedule("2026-12-26").overviewPhase?.countdown, "今天")
        XCTAssertEqual(schedule("2026-12-27").overviewPhase?.name, "数字发行")
        XCTAssertEqual(schedule("2026-12-28").overviewPhase?.countdown, "今天")
        XCTAssertEqual(schedule("2026-12-29").overviewPhase,
                       .init(name: "实体发行", day: "2027-01-02", countdown: "4 天后"))
        XCTAssertEqual(schedule("2027-01-02").overviewPhase?.countdown, "今天")
        XCTAssertEqual(schedule("2027-01-03").overviewPhase, .init(name: "实体发行", day: "2027-01-02", countdown: nil))
        XCTAssertEqual(schedule("2027-01-03").dates, dates)
    }

    func testMovieOverviewOnlyWaitsForDigitalAndIgnoresUnrelatedDates() {
        func schedule(_ market: [String: String]) -> MovieReleaseSchedule {
            MovieReleaseSchedule(dates: ["GLOBAL": market], region: "GLOBAL", today: "2026-12-26",
                                 status: "")
        }
        XCTAssertEqual(schedule(["影院上映": "2026-12-25"]).overviewPhase,
                       .init(name: "数字发行", day: nil, countdown: nil))
        XCTAssertEqual(schedule(["数字发行": "2026-12-25"]).overviewPhase?.day, "2026-12-25")
        XCTAssertEqual(schedule(["影院上映": "2026-12-01", "实体发行": "2026-12-25"]).overviewPhase?.name, "实体发行")
        XCTAssertEqual(schedule(["数字发行": "2026-12-26", "影院上映": "2026-12-26"])
            .overviewPhase?.name, "数字发行")
        XCTAssertNil(schedule(["首映": "2027-01-03", "电视播出": "2027-05-01"]).overviewPhase)
        XCTAssertNil(schedule([:]).overviewPhase)
    }

    func testMovieDetailUsesTMDBOutsideTheCalendarAndRetainsRegionalContext() throws {
        let response = try JSONDecoder().decode(MovieReleaseSchedule.Response.self, from: Data("""
        {"today":"2026-12-26","dates":{"GLOBAL":{"首映":"2026-09-01","限定上映":"2026-10-02","影院上映":"2026-12-05",
          "数字发行":"2026-12-30","实体发行":"2027-01-17","电视播出":"2028-01-01"},"FR":{"影院上映":"2026-10-10"}}}
        """.utf8))
        let detail = response.schedule(preserving: nil, region: "GLOBAL")
        XCTAssertEqual(detail.region, "GLOBAL")
        XCTAssertEqual(detail.digitalHint(), "数字发行 12月30日 · 4 天后")
        XCTAssertEqual(detail.digitalHint(twoLines: true), "数字发行\n12月30日 · 4 天后")
        let nextYear = MovieReleaseSchedule(dates: ["GLOBAL": ["数字发行": "2027-01-01"]],
                                            region: "GLOBAL", today: response.today, status: "")
        XCTAssertEqual(nextYear.digitalHint(), "数字发行 2027-01-01 · 6 天后")
        XCTAssertNil(response.schedule(preserving: nil, region: "GB").overviewPhase)
        XCTAssertEqual(CalendarEntry.formats, ["影院上映", "数字发行", "实体发行"])
        XCTAssertEqual(CalendarEntry.formats.map { detail.columnDetail($0, in: "GLOBAL") }, ["2026", "4 天后", "2027"])
        XCTAssertNil(detail.digitalCountdown(in: "FR"))
        let seed = MovieReleaseSchedule(dates: ["FR": ["影院上映": "2026-10-10"]], region: "FR",
                                        today: response.today, status: "已订阅")
        XCTAssertEqual(seed.digitalHint(), "数字发行日期待定")
        let fromCalendar = response.schedule(preserving: seed, region: "FR")
        XCTAssertEqual(fromCalendar.overviewPhase, .init(name: "数字发行", day: nil, countdown: nil))
        XCTAssertEqual(fromCalendar.region, "FR")
        XCTAssertEqual(fromCalendar.status, "已订阅")
        XCTAssertEqual(fromCalendar.digitalHint(), "数字发行日期待定")
        XCTAssertEqual(MovieReleaseSchedule.Response(dates: [:], today: response.today)
            .schedule(preserving: seed, region: "FR").dates, seed.dates)
    }

    func testReleaseDetailOnlyShowsPausesAndSearchResultsForSubscriptions() {
        XCTAssertNil(MovieReleaseSchedule.detailStatus("已订阅"))
        XCTAssertEqual(MovieReleaseSchedule.detailStatus("已订阅", paused: true), "订阅已暂停")
        XCTAssertEqual(MovieReleaseSchedule.detailStatus("订阅已暂停"), "订阅已暂停")
        XCTAssertNil(MovieReleaseSchedule.detailStatus("订阅已暂停", paused: false))
        XCTAssertEqual(MovieReleaseSchedule.detailStatus("自动搜索失败"), "自动搜索失败")
    }

    func testManualCalendarRefreshRequiresPermissionAndDistinguishesRetainedDates() throws {
        func feed(_ options: String) throws -> CalendarMonth {
            try JSONDecoder().decode(CalendarMonth.self, from: Data("""
                {"today":"2026-12-26","pending":false,"events":[],"searches":[],"history":[],
                 "updated":"2026-12-26T02:41:43+08:00",\(options)}
                """.utf8))
        }
        XCTAssertNil(try feed(#""partial":false"#).canRefresh)
        XCTAssertEqual(try feed(#""partial":false,"canRefresh":false"#).canRefresh, false)
        let updated = try feed(#""partial":false,"canRefresh":true"#)
        XCTAssertEqual(updated.canRefresh, true)
        XCTAssertEqual(updated.refreshMessage(previous: nil), "日历已刷新")
        let partial = try feed(#""partial":true,"canRefresh":true"#)
        XCTAssertEqual(partial.refreshMessage(previous: nil), "日历已刷新，部分排期未能更新")
        XCTAssertEqual(partial.refreshMessage(previous: updated.updated), "日历未更新，请稍后重试")
    }

    func testFeatureUsesVisibleRankAndKeepsOtherMarketsAndYears() throws {
        let feed = try JSONDecoder().decode(CalendarMonth.self, from: Data("""
        {"today":"2026-12-26","pending":false,"partial":false,
         "events":[
           {"key":"MOV:1","type":"MOV","title":"A","tmdbid":"1","date":"2026-12-29","region":"US","name":"影院上映","feature_rank":0},
           {"key":"MOV:2","type":"MOV","title":"B","tmdbid":"2","date":"2026-12-29","region":"US","name":"影院上映","backdrop":"/b","feature_rank":3},
           {"key":"MOV:3","type":"MOV","title":"C","tmdbid":"3","date":"2026-12-29","region":"US","name":"数字发行","backdrop":"/c","feature_rank":1}],
         "releases":{"3":{"US":{"影院上映":"2026-11-25","数字发行":"2026-12-29"},
                          "GLOBAL":{"数字发行":"2026-12-29"},"GB":{"数字发行":"2027-01-08"}}},
         "searches":[],"history":[]}
        """.utf8))
        func rows(_ format: String) -> [CalendarEntry] {
            CalendarEntry.merge(month: feed, scheduled: [], movies: [], shows: [], kind: "all", only: false,
                                digitalOnly: false, region: "US", format: format)
        }
        let featured = try XCTUnwrap(CalendarEntry.featured(rows("")))
        XCTAssertEqual(featured.film.title, "C")
        XCTAssertEqual(featured.reminderID(), "MOV:3:US:数字发行")
        XCTAssertEqual(CalendarEntry.featured(rows("影院上映"))?.film.title, "B")
        XCTAssertNil(featured.film.calendarNote)
        let releases = try XCTUnwrap(featured.film.releaseSchedule)
        XCTAssertEqual(releases.digital, "2026-12-29")
        XCTAssertEqual(releases.digitalCountdown(in: "US"), "3 天后")
        XCTAssertNil(releases.digitalCountdown(in: "HK"))
        XCTAssertEqual(releases.columnDetail("数字发行", in: "GB"), "2027")
        XCTAssertEqual(releases.digitalCountdown(in: "GB"), "13 天后")
        XCTAssertEqual(releases.dateLabel(releases.dates["GB"]?["数字发行"], full: true), "2027 年 1 月 8 日")
        XCTAssertEqual(MovieReleaseSchedule.relative(releases.digital, today: releases.today, cinema: false), "3 天后")
        XCTAssertEqual(releases.dateLabel(nil), "待定")
    }

    func testOnlyDigitalReleaseCountsDownEvenWhenCinemaIsNext() {
        let releases = MovieReleaseSchedule(dates: [
            "GLOBAL": ["影院上映": "2026-12-27", "数字发行": "2026-12-30"],
            "US": ["数字发行": "2026-12-26"], "FR": ["数字发行": "2026-12-25"]
        ], region: "GLOBAL", today: "2026-12-26", status: "")
        XCTAssertEqual(CalendarEntry.formats.map { releases.columnDetail($0, in: "GLOBAL") }, [nil, "4 天后", nil])
        XCTAssertEqual(releases.digitalCountdown(in: "US"), "今天")
        XCTAssertNil(releases.digitalCountdown(in: "FR"))
    }

    @MainActor
    func testTimelineLayoutAtCompactAndSplitWidths() {
        let data = MovieReleaseSchedule(dates: ["GLOBAL": ["数字发行": "2026-12-29"],
                                               "US": ["影院上映": "2026-11-25", "数字发行": "2027-01-08",
                                                      "首映": "2026-10-10", "限定上映": "2026-11-20", "电视播出": "2028-11-10"]],
                                        region: "US", today: "2026-12-26", status: "已订阅")
        for width: CGFloat in [284, 361, 540] {
            let typeSize: DynamicTypeSize = width == 540 ? .accessibility1 : .large
            let view = FilmReleaseTimeline(schedule: data, subscription: nil, checked: false,
                                           phase: data.overviewPhase!, expanded: .constant(false))
                .environment(\.colorScheme, width == 361 ? .dark : .light)
                .environment(\.dynamicTypeSize, typeSize)
            let host = UIHostingController(rootView: view)
            let size = host.sizeThatFits(in: CGSize(width: width, height: 2000))
            XCTAssertGreaterThanOrEqual(size.height, 44)
            if !typeSize.isAccessibilitySize { XCTAssertLessThan(size.height, 60) }
            XCTAssertLessThanOrEqual(size.width, width + 1)
            let expandedView = FilmReleaseTimeline(schedule: data, subscription: nil, checked: false,
                                              phase: data.overviewPhase!, expanded: .constant(true))
                .environment(\.dynamicTypeSize, typeSize)
            let expanded = UIHostingController(rootView: expandedView).sizeThatFits(in: CGSize(width: width, height: 2000))
            XCTAssertLessThanOrEqual(expanded.width, width + 1)
            XCTAssertGreaterThan(expanded.height, size.height + 35)
            if !typeSize.isAccessibilitySize { XCTAssertLessThan(expanded.height - size.height, 75) }
        }
    }

    @MainActor
    func testSavedAgendaFitsPhoneAndTabletWithoutArtwork() throws {
        let feed = try JSONDecoder().decode(CalendarMonth.self, from: Data("""
        {"today":"2026-12-25","updated":"2026-12-25T03:01:00","pending":false,"partial":false,
         "events":[
           {"key":"MOV:1","type":"MOV","title":"Jumanji: Open World","tmdbid":"1","date":"2026-12-25","region":"US","name":"影院上映"},
           {"key":"TV:2","type":"TV","title":"Show","tmdbid":"2","date":"2026-12-25","spec_episode":7,"season":2},
           {"key":"MOV:3","type":"MOV","title":"The Hunger Games: Sunrise on the Reaping","tmdbid":"3","date":"2026-12-28","region":"US","name":"数字发行"}],
         "searches":[],"history":[]}
        """.utf8))
        let today = try XCTUnwrap(BroadcastDay.parse(feed.today))
        let rows = CalendarEntry.merge(month: feed, scheduled: [], movies: [], shows: [], kind: "all", only: false,
                                       digitalOnly: true, region: "US")
        let view = SubscriptionCalendar(store: SubscriptionsStore(api: SubscriptionsAPISpy()), imageBaseURL: nil,
                                        entries: rows, snapshot: true, feed: feed, canFollow: true,
                                        serverDay: today, loading: false, failed: false, only: false, refresh: {},
                                        selection: .constant(today), showFuture: .constant(false),
                                        span: .constant(45), open: { _ in })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        for width: CGFloat in [375, 820] {
            let size = CGSize(width: width, height: 690)
            let host = UIHostingController(rootView: view.foregroundStyle(Cinema.ink).background(Cinema.paper)
                .environment(\.colorScheme, width < 760 ? .dark : .light))
            window.rootViewController = host
            window.isHidden = false
            host.view.bounds = CGRect(origin: .zero, size: size)
            host.view.layoutIfNeeded()
            XCTAssertLessThanOrEqual(host.sizeThatFits(in: size).width, width + 1)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Calendar-\(Int(width))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testRegionAndFormatAreIndependentOfAutomaticSearch() throws {
        let feed = try JSONDecoder().decode(CalendarMonth.self, from: Data("""
        {"today":"2026-01-25","updated":"2026-01-25T03:00:00","pending":false,"partial":false,"stale":false,
         "events":[
           {"key":"MOV:11","type":"MOV","title":"Film","tmdbid":"11","date":"2026-01-27","region":"US","name":"影院上映"},
           {"key":"MOV:11","type":"MOV","title":"Film","tmdbid":"11","date":"2026-01-27","region":"US","name":"数字发行","digital_date":"2026-01-26"},
           {"key":"MOV:11","type":"MOV","title":"Film","tmdbid":"11","date":"2026-01-26","region":"JP","name":"数字发行","digital_date":"2026-01-26"}],
         "searches":[{"date":"2026-01-26","tmdbid":"11","status":"matched"},{"date":"2026-01-27","tmdbid":"11","status":"unmatched"}],
         "schedules":{"MOV:11:0":[{"date":"2026-01-26","name":"数字发行","n":0}]},"history":[]}
        """.utf8))
        func entries(_ region: String, format: String = "") -> [CalendarEntry] {
            CalendarEntry.merge(month: feed, scheduled: [], movies: [], shows: [], kind: "MOV", only: false,
                                digitalOnly: true, region: region, format: format)
        }
        XCTAssertEqual(feed.schedules?["MOV:11:0"]?.first?.date, "2026-01-26")
        XCTAssertEqual(Set(entries("US").map(\.id)).count, 2)
        XCTAssertFalse(entries("US").contains(where: \.searched))
        XCTAssertEqual(entries("US", format: "影院上映").map(\.label), ["影院上映"])
        XCTAssertEqual(entries("JP").first?.status, "自动搜索已匹配")
    }

    func testReleaseAndEpisodeShareDayWithoutCollidingOrDoubleCounting() throws {
        let month = try JSONDecoder().decode(CalendarMonth.self, from: Data("""
        {"today":"2026-01-27","pending":false,"partial":false,
         "events":[
           {"key":"MOV:11","type":"MOV","title":"Film","tmdbid":"11","season":0,"n":0,"date":"2026-01-27"},
           {"key":"TV:11","type":"TV","title":"Show","tmdbid":"11","season":2,"spec_episode":6,"date":"2026-01-27"},
           {"key":"TV:11","type":"TV","title":"Show","tmdbid":"11","season":2,"spec_episode":7,"date":"2026-01-25"},
           {"key":"TV:11","type":"TV","title":"Show","tmdbid":"11","season":3,"spec_episode":1,"date":"2026-01-27"}],
         "searches":[{"date":"2026-01-27","tmdbid":"11","status":"unmatched"}],
         "history":[{"key":"log:1","action":"digital_search","title":"Film","time":"2026-01-27 10:05:00"}]}
        """.utf8))
        let show = try JSONDecoder().decode(SubscriptionItem.self, from: Data("""
        {"id":1,"name":"Show","tmdbid":"11","season":"S02","current_ep":7}
        """.utf8))
        let day = try XCTUnwrap(BroadcastDay.parse("2026-01-27"))
        let entry = ScheduledSubscription(item: show, source: try XCTUnwrap(SubscriptionSource(show, kind: .tv)),
                                          broadcast: Broadcast(date: day, episode: 7, label: "S02E07"))
        let rows = CalendarEntry.merge(month: month, scheduled: [entry], movies: [], shows: [show],
                                       kind: "all", only: false, digitalOnly: true)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.date == day })
        XCTAssertEqual(rows.first?.film.spec_episode, 7)
        XCTAssertEqual(rows.first?.reminderID(), "TV:11:2:7")
        XCTAssertEqual(rows.first?.reminderID(season: true), "TV:11:2:0")
        XCTAssertEqual(rows.first?.film.specSeason, 2)
        XCTAssertEqual(rows.first?.status, "已订阅")
        let movie = try XCTUnwrap(rows.first { !$0.film.isTV })
        XCTAssertEqual(movie.status, "暂无匹配资源")
        XCTAssertEqual(movie.film.calendarNote, "数字发行 · 2026-01-27 · 暂无匹配资源")
        XCTAssertEqual(month.history.first?.label, "数字发行日自动搜索")
        XCTAssertEqual(CalendarEntry.merge(month: month, scheduled: [], movies: [], shows: [show],
                                            kind: "TV", only: true, digitalOnly: true).count, 1)
    }

    func testTheatricalDateCannotBecomeADigitalRelease() throws {
        let movie = try JSONDecoder().decode(SubscriptionItem.self, from: Data("""
        {"id":"9","tmdbid":"DB:1","name":"Film"}
        """.utf8))
        let entry = ScheduledSubscription(item: movie, source: try XCTUnwrap(SubscriptionSource(movie, kind: .movie)),
                                          broadcast: Broadcast(date: .now, episode: nil, label: "上映"))
        for digitalOnly in [true, false] {
            let rows = CalendarEntry.merge(month: nil, scheduled: [entry], movies: [movie], shows: [],
                                           kind: "MOV", only: false, digitalOnly: digitalOnly)
            XCTAssertEqual(rows.count, digitalOnly ? 0 : 1)
        }
    }
}
