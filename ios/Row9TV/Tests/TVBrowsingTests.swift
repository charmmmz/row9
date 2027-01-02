import Foundation
import Testing
import UIKit
@testable import Row9TV

struct TVBrowsingTests {
    @Test func shelfMotionNeverCatchesUpSeveralRefreshesInOneJump() {
        for rate in [24.0, 50.0, 60.0] {
            let interval = 1 / rate
            #expect(TVShelfMotion.frameStep(interval, interval: interval) == interval)
            #expect(TVShelfMotion.frameStep(-interval, interval: interval) == 0)
            let late = TVShelfMotion.frameStep(3 * interval, interval: interval)
            #expect(late >= interval && late <= 1.25 * interval)
        }
    }

    @MainActor @Test func nativeReturnWinsOverLateOrRepeatedMoveCommands() async {
        let routes = TVFocusRoutes()
        var moves: [Int] = []
        func command(_ number: Int) {
            routes.completeVerticalMove(.up) { { moves.append(number) } }
        }
        routes.beginInput(touch: true, enabled: true)
        command(1)
        routes.didMove(.up)
        await Task.yield()
        #expect(moves.isEmpty)

        routes.beginInput(touch: false, enabled: true)
        command(2)
        // A new contact invalidates the queued move from the previous button.
        routes.beginInput(touch: true, enabled: true)
        command(3)
        command(4)
        await Task.yield()
        #expect(moves == [3])
        #expect(!routes.swipe.allows(.up))
    }

    @MainActor @Test func commandsOnlyCompleteAnUnclaimedVerticalInput() {
        let routes = TVFocusRoutes()
        routes.beginInput(touch: true, enabled: true)
        routes.didMove(.down)
        #expect(!routes.awaitingVerticalMove)
        #expect(!routes.swipe.allows(.down))
        routes.beginInput(touch: true, enabled: true)
        #expect(routes.awaitingVerticalMove)
        #expect(routes.swipe.allows(.down))
        routes.beginInput(touch: false, enabled: true)
        routes.didMove(.down)
        #expect(!routes.awaitingVerticalMove)
        #expect(routes.swipe.allows(.down))
        routes.beginInput(touch: false, enabled: false)
        #expect(!routes.awaitingVerticalMove)
    }

    @MainActor @Test func oneHomeArrowCannotAdvancePastTheNextShelfOnRelease() {
        let routes = TVFocusRoutes()
        routes.beginInput(touch: false, enabled: true, homeArrow: true)
        #expect(routes.allows(.down, repeating: false))
        routes.didMove(.down)
        #expect(!routes.allows(.down, repeating: false))
        #expect(routes.allows(.right, repeating: false))
        #expect(routes.allows(.down, repeating: true))
        routes.beginInput(touch: false, enabled: true, homeArrow: true)
        #expect(routes.allows(.down, repeating: false))
        routes.beginInput(touch: true, enabled: true)
        routes.didMove(.down)
        #expect(!routes.allows(.down, repeating: true))
    }

    @Test func reducedMotionSkipsFocusPressAndSelectionAnimation() {
        #expect(TVMotion.focus(true) == nil)
        #expect(TVMotion.press(true) == nil)
        #expect(TVMotion.change(true) == nil)
        #expect(TVMotion.focus(false) != nil)
    }

    @Test func repeatedShelfMovesPreserveVelocityAndSettleOnTheNewRow() {
        let first = TVShelfMotion(from: 50, to: 620, velocity: 0)
        #expect(first.duration <= 0.26)
        let midway = first.sample(at: 0.20)
        #expect(midway.velocity > 0)
        let next = TVShelfMotion(from: midway.y, to: 1190, velocity: midway.velocity)
        #expect(next.duration <= 0.26)
        let join = next.sample(at: 0)
        #expect(join.y == midway.y)
        #expect(join.velocity == midway.velocity)
        let settled = next.sample(at: next.duration)
        #expect(settled.y == 1190)
        #expect(settled.velocity == 0)
    }

    @Test func reversingOrReachingAShortShelfDoesNotScrollPastIt() {
        let moves: [(CGFloat, CGFloat)] = [(510, 3400), (480, -3500), (0, 2700), (750, -1800)]
        for (end, speed) in moves {
            let motion = TVShelfMotion(from: 500, to: end, velocity: speed)
            var last = motion.start
            for frame in 0...60 {
                let y = motion.sample(at: Double(frame) / 60).y
                #expect(end > 500 ? last <= y && y <= end : last >= y && y >= end)
                last = y
            }
            #expect(last == end)
        }
    }

    @Test func shortRowRemembersColumnUntilTheUserMovesHorizontally() {
        let down = TVGridStep(from: 3, direction: .down, count: 8, columns: 7, preferredColumn: nil)
        #expect(down?.index == 7)
        #expect(down?.column == 3)
        let up = TVGridStep(from: 7, direction: .up, count: 8, columns: 7, preferredColumn: down?.column)
        #expect(up?.index == 3)
        let moved = TVGridStep(from: 2, direction: .down, count: 8, columns: 7, preferredColumn: up?.column)
        #expect(moved?.column == 2)
        #expect(TVGridStep(from: 7, direction: .down, count: 8, columns: 7, preferredColumn: 2) == nil)
        #expect(TVGridStep(from: 0, direction: .up, count: 8, columns: 7, preferredColumn: 2) == nil)
    }

    @Test func focusedRowsCenterBetweenInsetsWithoutExposingEmptySpace() {
        let insets = UIEdgeInsets(top: 12, left: 0, bottom: 28, right: 0)
        func position(_ y: CGFloat, height: CGFloat = 120) -> CGFloat {
            TVRowAlignment.offset(frame: CGRect(x: 0, y: y, width: 720, height: height),
                                  content: 1800, viewport: 640, inset: insets)
        }
        #expect(position(0) == -12)
        #expect(position(800) == 548)
        #expect(position(1680) == 1188)
        #expect(position(800, height: 760) == 788)
    }

    @Test func swipeLimitsOnlyCompletedVerticalMoves() {
        var swipe = TVVerticalSwipe.ready
        swipe.didMove(.right)
        swipe.didMove([])
        #expect(swipe.allows(.down))
        #expect(swipe.allows(.up))
        swipe.didMove(.up)
        #expect(!swipe.allows(.up))
        #expect(!swipe.allows(.down))
        #expect(swipe.allows(.right))
        #expect(swipe.allows(.left))
        #expect(swipe.allows([]))
        swipe = .ready
        #expect(swipe.allows(.down))
        swipe.didMove(.down)
        #expect(!swipe.allows(.down))
        swipe = .unrestricted
        for _ in 0..<5 {
            #expect(swipe.allows(.up))
            swipe.didMove(.up)
        }
    }

    @Test func shelfNavigationUsesVisibleCardCenters() {
        let start = TVShelfViewport(offset: 0, width: 1712, stride: 282)
        let end = TVShelfViewport(offset: 1078, width: 1712, stride: 282)
        let point = end.center(9)
        #expect(start.nearest(to: point, count: 10) == 5)
        #expect(end.nearest(to: point, count: 10) == 9)
        #expect(start.nearest(to: end.center(6), count: 10) == 2)
        #expect(end.nearest(to: start.center(2), count: 10) == 6)
        #expect(start.nearest(to: point, count: 1) == 0)
        let resume = TVShelfViewport(offset: 0, width: 1712, stride: 422)
        #expect(resume.nearest(to: point, count: 2) == 1)
        #expect(start.nearest(to: resume.center(1), count: 10) == 2)
    }

    @Test func layoutControlsFollowAvailableShelvesAndKeepHiddenPreferences() {
        let options = TVLayoutOptions(picks: true, shelves: [.recent, .resume], search: true, library: true)
        #expect(options.main == [.all, .custom, .search, .library])
        #expect(options.home == [.picks, .shelf(.recent), .shelf(.resume)])
        var initial = HomeShelfViews()
        initial[.saved] = false
        #expect(options.mode(for: .all, views: initial) == .strip)
        let mixed = options.toggled(.shelf(.recent), views: initial)
        #expect(options.mode(for: .all, views: mixed) == .mixed)
        #expect(!mixed[.recent] && mixed[.resume] && mixed.picks)
        let lists = options.toggled(.all, views: mixed)
        #expect(options.mode(for: .all, views: lists) == .list)
        #expect(!lists.picks && !lists[.recent] && !lists[.resume])
        #expect(!lists[.saved] && lists[.trending] && lists.explore)
        #expect(options.toggled(.all, views: lists) == initial)
    }

    @Test func layoutControlsSkipRedundantMenusAndUnavailablePages() {
        let discovery = TVLayoutOptions(picks: false, shelves: [.trending], search: false, library: false)
        #expect(discovery.main == [.shelf(.trending)])
        let onlyLibrary = TVLayoutOptions(picks: false, shelves: [], search: false, library: true)
        #expect(onlyLibrary.main == [.library])
        let noLayouts = TVLayoutOptions(picks: false, shelves: [], search: false, library: false)
        #expect(noLayouts.main.isEmpty && noLayouts.home.isEmpty)
    }

    @Test func layoutPreferencesStayScopedToPageServerAndAccount() throws {
        let first = try #require(URL(string: "https://one.invalid"))
        let second = try #require(URL(string: "https://two.invalid"))
        let clients = [NastoolAPIClient(baseURL: first, accountName: "one"),
                       NastoolAPIClient(baseURL: first, accountName: "two"),
                       NastoolAPIClient(baseURL: second, accountName: "one")]
        let keys = clients.flatMap { [TVListPage.library.storageKey(for: $0), TVListPage.search.storageKey(for: $0)] }
        #expect(Set(keys).count == 6)
        #expect(Set(clients.compactMap(\.homeLayoutKey)).count == 3)
    }

    @Test func chartFiltersRespectSourceAndRanking() {
        let weekly = DiscoveryChart(id: "week", provider: "TMDB", title: "本周趋势",
                                    kinds: ["all", "MOV", "TV"], regional: false, interleave: false)
        var choice = ChartSelection(weekly)
        #expect(choice.ranked)
        choice.kind = "TV"
        let mixed = DiscoveryChart(id: "tmdb", provider: "TMDB", title: "热门",
                                   kinds: ["MOV", "TV", "all"], regional: false, interleave: true)
        choice = ChartSelection(mixed, previous: choice)
        #expect(choice.kind == "TV")
        choice.kind = "all"
        #expect(!choice.ranked)
        #expect(choice.query(region: "JP") == ["source": "tmdb", "kind": "all"])
        let airing = DiscoveryChart(id: "bangumi", provider: "Bangumi", title: "放送表",
                                    kinds: ["TV"], regional: false, interleave: false)
        var schedule = ChartSelection(airing, previous: choice)
        schedule.weekday = 3
        #expect(!schedule.ranked)
        #expect(schedule.query(region: "JP") == ["source": "bangumi", "kind": "TV", "weekday": "3"])
    }

    @Test func chartPreviewDecodesCompanionFields() throws {
        let item = try decode(CompanionFilm.self, """
        {"key":"MOV:901","type":"MOV","title":"春日环线","year":2025,
         "overview":"穿过小镇的列车。","rating":{"label":"TMDB","display":"8.4"}}
        """)
        #expect(item.overview == "穿过小镇的列车。")
        #expect(item.premiere == nil)
        #expect(item.released == "2025")
        #expect(TVDetailScore.scores(film: item, catalog: nil).first?.logo == "rating-tmdb")
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func downloadAmountsUseTheConfirmedFileSize() {
        #expect(QueueTransfer.tvAmount(size: 67_000_000_000, progress: 62.7) == "39.1 GB / 62.4 GB")
        #expect(QueueTransfer.tvAmount(size: nil, progress: 0) == nil)
        #expect(QueueTransfer.tvAmount(size: 1_048_576, progress: nil) == "1 MB")
        #expect(QueueTransfer.tvAmount(size: 1_048_576, progress: 0) == "0 MB / 1 MB")
        #expect(QueueTransfer.tvAmount(size: .max, progress: 101) == "\(diskSpace(.max)) / \(diskSpace(.max))")
    }

    @Test func archiveKeepsSubmissionAndPersonalTaskIdentitiesSeparate() throws {
        let job = try decode(QueueTransfer.self, """
        {"id":"12","title":"春日环线","type":"MOV","tmdbid":"901","site":"Sunrise",
         "date":"2026-12-27 10:00:23","activity":12,"stage":"ready"}
        """)
        let submitted = try #require(TVArchiveItem(.history(job), view: .submissions))
        #expect(submitted.taskID == nil && !submitted.shared)
        #expect(submitted.status == "Sunrise" && submitted.time == "2026/12/27 10:00")
        #expect(submitted.infoPath == "films/MOV/901/info")
        let task = try #require(TVArchiveItem(.history(job), view: .tasks))
        #expect(task.taskID == 12 && task.status == "已入库")
        #expect(TVArchiveItem(.history(job), view: .seed) == nil)
        #expect(TVArchiveItem(.transfer(job), view: .seed) == nil)
        #expect(TVArchiveItem(.transfer(job), view: .queue) == nil)
    }

    @Test func archiveSearchUsesHistoricalStatusAndDates() throws {
        let task = try decode(QueueTransfer.self, """
        {"id":"task","title":"夜行","episode":"S02E04","stage":"ready","resolution":"4K",
         "client":"Qbittorrent","date":"2026/12/27 13:16"}
        """)
        let history = try #require(TVArchiveItem(.history(task), view: .tasks))
        for word in ["已入库", "4k", "qbittorrent", "s02e04", "12/27 13:16"] {
            #expect(history.matchesHistory(word))
        }
        #expect(!history.matchesHistory("下载中"))
        let release = try decode(QueueTransfer.self, """
        {"id":"post","title":"电影","name":"Spring.Line.1080p","date":"2026-12-27 09:30:11","site":"Sunrise"}
        """)
        let submission = try #require(TVArchiveItem(.history(release), view: .submissions))
        for word in ["spring.line", "Sunrise", "2026-12-27", "2026/12/27 09:30"] {
            #expect(submission.matchesHistory(word))
        }
        #expect(!submission.matchesHistory("下载中"))
    }

    @Test func unlinkedTransferRowsDoNotAdvertiseAnOpenAction() throws {
        for field in ["", #","activity":0"#, #","activity":-1"#] {
            let row = try decode(QueueTransfer.self, #"{"id":"q","state":"Error"\#(field)}"#)
            #expect(!TVActivityEntry.transfer(row).opensOnSelect)
            #expect(TVActivityEntry.transfer(row).taskID == nil)
        }
        let linked = try decode(QueueTransfer.self, #"{"id":"q","activity":42,"state":"Error"}"#)
        #expect(TVActivityEntry.transfer(linked).opensOnSelect)
    }

    @Test func seedingDistinguishesZeroAndMissingMetrics() throws {
        let idle = try decode(QueueTransfer.self, """
        {"id":"one","complete":true,"state":"Seeding","up":0,"uploaded":0,"ratio":0,
         "type":"TV","tmdbid":"902","backdrop":"/stills/902"}
        """)
        let shared = try #require(TVArchiveItem(.transfer(idle), view: .seed))
        #expect(shared.shared && shared.taskID == nil && shared.infoPath == nil)
        #expect(shared.speed == "0 B/s" && shared.uploaded == "0 B" && shared.ratio == "0.00")
        #expect(shared.trailing == "分享率 0.00")
        let paused = try decode(QueueTransfer.self, """
        {"id":"two","complete":true,"state":"Paused","activity":9,"type":"TV","tmdbid":"bad",
         "up":0,"ratio":-1}
        """)
        let personal = try #require(TVArchiveItem(.transfer(paused), view: .seed))
        #expect(!personal.shared && personal.taskID == 9 && personal.infoPath == nil)
        #expect(personal.speed == nil && personal.uploaded == nil && personal.ratio == nil)
        #expect(personal.trailing == "已暂停")
    }

    @Test func confirmationFocusSkipsFixedChoicesAndNeverDefaultsToSubmit() throws {
        func preview(_ option: String) throws -> DownloadPreview {
            try decode(DownloadPreview.self, """
            {"reference":"ref","size":2000,"setting":"qb","disk":"A",\(option)}
            """)
        }
        let profile = #""profiles":[{"id":"qb","label":"qBittorrent"}]"#
        let disk = #""disks":[{"id":"A","label":"A"}]"#
        let fixed = try preview("\(profile),\(disk),\"canOrganize\":false,\"method\":\"save\"")
        #expect(!fixed.tvCanChooseDownloader && !fixed.tvCanChooseDisk)
        #expect(fixed.tvInitialField == .back)
        #expect(try preview(#""canOrganize":true,"method":"link""#).tvInitialField == .link)
        #expect(try preview(#""canOrganize":true,"method":"save""#).tvInitialField == .save)
        #expect(try preview(#""profiles":[{"id":"qb","label":"qB"},{"id":"tr","label":"TR"}]"#).tvInitialField == .downloader)
        #expect(try preview(#""disks":[{"id":"A","label":"A"},{"id":"B","label":"B"}]"#).tvInitialField == .disk)
        #expect(try preview(#""disks":[{"id":"B","label":"B"}]"#).tvInitialField == .disk)
    }

    @Test func receiptShowsOnlyCurrentDownloadInformation() throws {
        func progress(_ state: String, at: Double) throws -> TVReceiptProgress? {
            let receipt = try decode(DownloadReceipt.self, """
            {"id":1,"revision":1,"state":"\(state)","client":"test","live":{"progress":62.7,"speed":1000,"at":\(at)},
             "options":{"setting":"test","disk":"A","method":"save","rename":false}}
            """)
            return TVReceiptProgress(receipt, size: 67_000_000_000, now: 200)
        }
        #expect(try progress("running", at: 200)?.note.hasSuffix("/s") == true)
        #expect(try progress("running", at: 100) == nil)
        #expect(try progress("paused", at: 100)?.note == "39.1 GB / 62.4 GB")
        #expect(try progress("ready", at: 200) == nil)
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
        return try activityPage(records: items, more: more)
    }

    private func activityPage(records: [String], more: Bool = false) throws -> InboxPage {
        return try decode(InboxPage.self, """
        {"items":[\(records.joined(separator: ","))],"revision":49,"issues":0,"unread":0,"more":\(more)}
        """)
    }

    private func episodeRecord(_ id: Int, _ episode: String, series: String = "902", type: String = "TV",
                               state: String = "ready", watchable: Bool = false, unread: Bool = false,
                               time: Int? = 1_735_689_600, delivery: String = "") -> String {
        let event = time.map { #"{"kind":"\#(state)","time":\#($0)}"# } ?? ""
        return """
        {"id":\(id),"revision":\(id),"title":"同一片名","type":"\(type)","tmdbid":"\(series)",
         "episode":"\(episode)","state":"\(state)","delivery":"\(delivery)","watchable":\(watchable),
         "unread":\(unread),"events":[\(event)]}
        """
    }

    @Test func seasonGroupsKeepFirstPositionAndAllEpisodeTasks() throws {
        let records = try activityPage(records: [
            episodeRecord(9, "S01E12"), episodeRecord(8, "S01E02", series: "903"),
            episodeRecord(7, "S01E02"), episodeRecord(6, "S02E01"),
            episodeRecord(5, "s1 e2", unread: true), episodeRecord(4, "S01E01", type: "MOV"),
            episodeRecord(3, "S01E08")
        ]).items
        let job = try decode(QueueTransfer.self, #"{"id":"live","activity":9,"title":"同一片名","state":"Downloading"}"#)
        var entries = records.map(TVActivityEntry.record)
        entries.insert(.transfer(job), at: 1)
        let grouped = TVActivityGroup.collect(entries, bySeason: true)
        #expect(grouped.map(\.id) == ["a:9", "q:live", "a:8", "a:6", "a:4"])
        let season = try #require(grouped.first)
        #expect(season.isSeason && season.unread)
        #expect(season.first.id == "a:9")
        #expect(season.members.map(\.id) == ["a:7", "a:5", "a:3", "a:9"])
        #expect(season.caption == "S01 · 3 集 · 4 条记录")
        #expect(season.contains("a:5"))
        #expect(!season.contains("a:8"))
        #expect(grouped.dropFirst().allSatisfy { !$0.isSeason && $0.caption == nil })
        let separate = TVActivityGroup.collect(entries, bySeason: false)
        #expect(separate.map(\.id) == entries.map(\.id))
        #expect(separate.allSatisfy { !$0.isSeason && $0.members.count == 1 && $0.caption == nil })
        #expect(separate.filter(\.unread).map(\.id) == ["a:5"])
    }

    @Test func seasonGroupsRespectLocalMidnightAndTaskOutcome() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        let midnight = 1_735_660_800 // Jan 1, 2025 at 00:00 in UTC+8
        let rows = try activityPage(records: [
            episodeRecord(9, "S02E05", time: midnight + 86_399),
            episodeRecord(8, "S02E03", state: "paused"),
            episodeRecord(7, "S02E04", watchable: true),
            episodeRecord(6, "S02E01", state: "paused"),
            episodeRecord(5, "S02E08", state: "complete", delivery: "save"),
            episodeRecord(4, "S02E07", state: "complete"),
            episodeRecord(3, "S02E06", watchable: true),
            episodeRecord(2, "S02E02", time: midnight),
            episodeRecord(1, "S02E01", time: midnight - 1)
        ]).items
        let grouped = TVActivityGroup.collect(rows.map(TVActivityEntry.record), bySeason: true, calendar: calendar)
        #expect(grouped.map { $0.members.map(\.id) } == [
            ["a:2", "a:9"], ["a:6", "a:8"], ["a:7", "a:3"], ["a:5"], ["a:4"], ["a:1"]
        ])
        #expect(grouped.first?.caption == "S02 · 2 集")
        #expect(!grouped.contains { $0.unread })
    }

    @Test func seasonGroupsNeverGuessEpisodeIdentityOrDate() throws {
        let rows = try activityPage(records: [
            episodeRecord(11, "S01E05"), episodeRecord(10, "S01"), episodeRecord(9, "S01E01-E02"),
            episodeRecord(8, "S01E00"), episodeRecord(7, "E01"),
            episodeRecord(6, "S01E01", time: nil), episodeRecord(5, "S01E03", time: 0),
            episodeRecord(4, "S01E02", series: ""), episodeRecord(3, "S01E03", series: ""),
            episodeRecord(2, "S01E02", series: "DB:"), episodeRecord(1, "S01E04", series: "DB:")
        ]).items.map(TVActivityEntry.record)
        let groups = TVActivityGroup.collect(rows, bySeason: true)
        #expect(groups.map(\.id) == rows.map(\.id))
        #expect(groups.allSatisfy { !$0.isSeason })
    }

    @Test func seasonGroupsUseVisibleStatusAndKeepCatalogsSeparate() throws {
        let entries = try activityPage(records: [
            episodeRecord(8, "S01E01", state: "ready"),
            episodeRecord(7, "S01E02", series: "DB:902"),
            episodeRecord(6, "S01E03", state: "indexed"),
            episodeRecord(5, "S01E04", series: "DB:902"),
            episodeRecord(4, "S01E05", state: "complete"),
            episodeRecord(3, "S01E06", state: "sorted"),
            episodeRecord(2, "S01E07", state: "unknown-a"),
            episodeRecord(1, "S01E08", state: "unknown-b")
        ]).items.map(TVActivityEntry.record)
        let groups = TVActivityGroup.collect(entries, bySeason: true)
        #expect(groups.map { $0.members.map(\.id) } == [
            ["a:8", "a:6"], ["a:7", "a:5"], ["a:4", "a:3"], ["a:2"], ["a:1"]
        ])
    }

    @MainActor @Test func seasonGroupsSpanPagesAndUpdateAfterRefresh() throws {
        let feed = TVActivityFeed()
        let request = TVActivityQuery()
        feed.receive(try activityPage(records: [
            episodeRecord(4, "S02E03"), episodeRecord(3, "S01E01")
        ], more: true), for: request)
        feed.receive(try activityPage(records: [
            episodeRecord(3, "S01E01"), episodeRecord(2, "S02E01", unread: true)
        ], more: true), for: request, next: true)
        let initial = TVActivityGroup.collect(feed.records.map(TVActivityEntry.record), bySeason: true)
        #expect(initial.map(\.id) == ["a:4", "a:3"])
        #expect(initial.first?.members.map(\.id) == ["a:2", "a:4"])
        #expect(initial.first?.unread == true)
        feed.receive(try activityPage(records: [episodeRecord(5, "S02E02")], more: true),
                     for: request, keepTail: true)
        let refreshed = TVActivityGroup.collect(feed.records.map(TVActivityEntry.record), bySeason: true)
        #expect(refreshed.map(\.id) == ["a:5", "a:3"])
        #expect(refreshed.first?.contains("a:4") == true)
        #expect(refreshed.first?.members.map(\.id) == ["a:2", "a:5", "a:4"])
    }

    @Test func queueSummaryKeepsUnknownProgressDistinctFromZero() throws {
        let zero = try decode(QueueTransfer.self, #"{"id":"a","title":"A","size":100,"state":"Downloading","progress":0}"#)
        let unknown = try decode(QueueTransfer.self, #"{"id":"b","title":"B","size":200,"state":"Downloading"}"#)
        let done = try decode(QueueTransfer.self, #"{"id":"c","title":"C","size":300,"state":"Downloading","progress":100}"#)
        #expect(TVQueueSummary([]).label == "暂无下载任务")
        #expect(TVQueueSummary([zero]).fraction == 0)
        #expect(TVQueueSummary([unknown]).fraction == nil)
        #expect(TVQueueSummary([unknown]).label.contains("等待进度"))
        #expect(TVQueueSummary([zero, done]).fraction == 0.75)
        let some = TVQueueSummary([unknown, zero, done])
        #expect(some.fraction == 0.75)
        #expect(some.label.contains("已知 2 项"))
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

    @MainActor @Test func activityReloadPreservesLaterPagesAcrossBackfilledEvents() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BackfilledActivity.self]
        let url = try #require(URL(string: "https://activity.invalid"))
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let session = CompanionSession(api: NastoolAPIClient(baseURL: url, session: transport, token: "fixture"))
        await session.connect()
        let store = TVActivityStore()
        let feed = store.recent
        let query = TVActivityQuery()
        feed.receive(try activityPage([(1, 59)]), for: query)
        feed.receive(try activityPage([(2, 50)]), for: query, next: true)
        feed.receive(try activityPage([(3, 40)]), for: query, next: true)
        let selected = TVActivityEntry.record(try #require(feed.records.last)).selection

        await store.refresh(session)
        #expect(feed.records.map(\.revision) == [60, 50, 40])
        await store.refresh(session, reloadRecentPages: true)
        #expect(feed.records.map(\.revision) == [60, 89, 41])
        #expect(selected.resolve(in: feed.records.map(TVActivityEntry.record))?.id == "a:3")
        #expect(feed.before == 41)
        feed.receive(try activityPage([(1, 60)]), for: query, next: true)
        #expect(feed.before == nil)
    }

    private final class BackfilledActivity: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url else { return }
            let json: String
            if url.lastPathComponent == "capabilities" {
                json = #"{"permissions":["订阅管理"],"activityTools":true}"#
            } else {
                let before = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "before" }?.value
                guard url.lastPathComponent == "activity",
                      let (id, revision) = ["": (1, 60), "60": (2, 89), "89": (3, 41)][before ?? ""] else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                json = """
                {"items":[{"id":\(id),"revision":\(revision),"title":"同一片名","state":"ready","unread":false,"events":[]}],
                 "revision":89,"issues":0,"unread":0,"more":true}
                """
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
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

extension TVBrowsingTests {
    @Test func libraryTypeUsesShelfQueryValuesAndOmitsAll() {
        var query = TVLibraryQuery()
        #expect(query.parameters(sorting: true) == ["sort": "added"])
        #expect(query.parameters(sorting: false).isEmpty)
        let choices: [(TVLibraryQuery.Kind, String, String)] = [(.movie, "movie", "电影"), (.series, "series", "剧集")]
        for (kind, type, label) in choices {
            query.kind = kind
            #expect(query.conditions == label)
            #expect(query.secondary.isEmpty)
            #expect(query.parameters(sorting: false) == ["type": type])
            #expect(query.parameters(sorting: true) == ["type": type, "sort": "added"])
        }
        query.kind = .all
        query.filter.chinese = .missing
        #expect(query.parameters(sorting: true) == ["subtitles": "no", "sort": "added"])
        #expect(query.secondary == "缺中文字幕")
        #expect(query.conditions == "缺中文字幕")
    }

    @Test func librarySortingKeepsConditionsAndSeparateSearchOrder() {
        var query = TVLibraryQuery()
        query.kind = .movie
        query.filter.resolution = .fhd
        query.filter.chinese = .missing
        query.filter.copies = true
        query.sort = .year
        query.term = "Spring"
        #expect(query.sort == .relevance)
        query.sort = .title
        #expect(query.parameters(sorting: true) == [
            "sort": "title", "type": "movie", "resolution": "1080p", "subtitles": "no", "copies": "true"
        ])
        #expect(query.conditions == "「Spring」 · 电影 · 缺中文字幕 · 1080p · 多版本")
        #expect(query.secondary == "1080p · 多版本 · 缺中文字幕")
        query.term = ""
        #expect(query.sort == .year)
        #expect(query.parameters(sorting: false)["sort"] == nil)
        query.term = "Line"
        #expect(query.sort == .title)
        query.kind = .series
        query.filter.lossless = true
        #expect(query.parameters(sorting: true) == [
            "sort": "title", "type": "series", "resolution": "1080p", "subtitles": "no",
            "copies": "true", "lossless_surround": "true"
        ])
        #expect(query.secondary == "1080p · 多版本 · 无损环绕声 · 缺中文字幕")
        #expect(query.conditions == "「Line」 · 剧集 · 缺中文字幕 · 1080p · 多版本 · 无损环绕声")
    }

    @Test func missingTitlesMatchThePosterAndAccessibilityLabel() throws {
        for (original, expected) in [(" Rain Letters ", "Rain Letters"), ("", "未命名作品")] {
            let film = try decode(CompanionFilm.self, """
            {"key":"TV:9","type":"TV","title":" ","original_title":"\(original)","season":125,"spec_episode":998,"version_count":12}
            """)
            let item = TVListFilm(film: film, showsLibraryStatus: false)
            #expect(item.displayTitle == expected)
            #expect(item.coverTitle == expected)
            #expect(item.original == nil)
            #expect(item.accessibilityTitle == "\(expected) · 剧集 · S125E998 · 12 个版本")
        }
    }

    @Test func versionCountsHaveToComeFromTheLibrary() throws {
        var film = try decode(CompanionFilm.self, """
        {"key":"TV:9","type":"TV","title":"长长的片名第 907 集","local":true,"season":2,"spec_episode":3}
        """)
        let legacy = TVListFilm(film: film, showsLibraryStatus: false)
        #expect(legacy.status.isEmpty)
        #expect(legacy.season == "S02E03")
        #expect(legacy.coverTitle.count <= 8)
        film.version_count = 2
        #expect(TVListFilm(film: film, showsLibraryStatus: false).status == "2 个版本")
        #expect(TVListFilm(film: film).status == "已入库")
    }

    @Test func homeBackdropFollowsTheVisibleHeroWithoutCuttingAtHalfHeight() {
        func opacity(_ visible: CGFloat, reduced: Bool = false) -> Double {
            let frame = CGRect(x: 0, y: visible - 480, width: 1712, height: 480)
            return TVHomeBackdropFade.opacity(for: frame, reduced: reduced)
        }

        #expect(opacity(-30) == 0)
        #expect(opacity(96) == 0)
        #expect(opacity(240) == 0.5)
        #expect(opacity(241) > opacity(239))
        #expect(opacity(241) - opacity(239) < 0.02)
        #expect(opacity(384) == 1)
        #expect(opacity(510) == 1)
        #expect(opacity(239, reduced: true) == 0)
        #expect(opacity(241, reduced: true) == 1)
    }
}
