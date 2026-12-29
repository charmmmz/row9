import Foundation
import Testing
@testable import Row9TV

struct TVCalendarDialTests {
    private func point(_ days: Double, start: Double = 0, radius: Double = 0.85) -> CGPoint {
        let angle = start + days * 2 * .pi / 7
        return CGPoint(x: sin(angle) * radius, y: cos(angle) * radius)
    }

    @Test(arguments: [1, -1], [0.0, 1.3, .pi - 0.01, -.pi + 0.01])
    func fullTurnsFromAnyAngle(_ direction: Int, _ start: Double) {
        var dial = TVRemoteRotation()
        for i in 0...112 {
            let p = point(Double(direction * i) / 8, start: start)
            dial.sample(x: p.x, y: p.y)
            if i.isMultiple(of: 8) { #expect(dial.steps == direction * i / 8) }
        }
        #expect(dial.steps == 14 * direction)
        #expect(abs(dial.offset ?? 1) < 0.001)
    }

    @Test func noiseAndReversalNearTheSnapPoint() {
        var dial = TVRemoteRotation()
        for (days, expected) in [(0.0, 0), (0.03, 0), (0.52, 0), (0.56, 1), (0.48, 1), (0.51, 1),
                                 (0.44, 0), (-0.56, -1), (-1.6, -2), (0, 0)] {
            let p = point(days)
            dial.sample(x: p.x, y: p.y)
            #expect(dial.steps == expected)
        }
    }

    @Test(arguments: [0.0, 0.25, 0.4, 0.55, 0.65])
    func straightSwipesAwayFromTheCenterKeepNativeFocus(_ y: Double) {
        var dial = TVRemoteRotation()
        for x in stride(from: 0.75, through: -0.75, by: -0.05) { dial.sample(x: x, y: y) }
        #expect(!dial.turning)
        #expect(dial.offset == nil)
        #expect(dial.steps == 0)
    }

    @Test func innerCircleAndJitterySwipesAreNotTurns() {
        var center = TVRemoteRotation()
        for i in 0...14 {
            let p = point(Double(i) / 2, radius: 0.35)
            center.sample(x: p.x, y: p.y)
        }
        #expect(!center.turning)
        #expect(center.steps == 0)
        var swipe = TVRemoteArc(start: .zero)
        var dial = TVRemoteRotation()
        for x in 1...60 {
            swipe.append(CGPoint(x: Double(x * 8), y: 2 * sin(Double(x))), to: &dial)
        }
        #expect(!dial.turning)
    }

    @Test(arguments: [20, 60, 160, 240], [1, -1])
    func irregularTouchPathStillTraversesOneWeek(_ samples: Int, _ direction: Int) {
        func location(_ i: Int) -> CGPoint {
            let phase = Double(i * direction) * 2 * .pi / Double(samples) + 1.4
            let radius = 360 * (1 + 0.08 * cos(2 * phase) + 0.04 * sin(3 * phase))
            return CGPoint(x: (radius * sin(phase)).rounded(), y: (-radius * cos(phase)).rounded())
        }
        var trace = TVRemoteArc(start: location(0))
        var dial = TVRemoteRotation()
        for i in 1...samples { trace.append(location(i), to: &dial) }
        #expect(dial.steps == 7 * direction)
    }

    @Test(arguments: [1, -1], [60.0, 190.0, 430.0])
    func relativeTouchArcHasTheSameWeek(_ direction: Int, _ radius: Double) {
        var dial = TVRemoteRotation()
        func location(_ i: Int) -> CGPoint {
            let p = point(Double(i * direction) / 16, start: 1.6, radius: radius)
            return CGPoint(x: 630 + p.x, y: 320 - p.y)
        }
        var trace = TVRemoteArc(start: location(0))
        for i in 1...112 { trace.append(location(i), to: &dial) }
        #expect(dial.steps == 7 * direction)
        for i in (0..<112).reversed() { trace.append(location(i), to: &dial) }
        #expect(dial.steps == 0)
    }

    @MainActor @Test func releaseAndFocusLossEndTheGestureWithoutResettingFilters() throws {
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://dial.invalid")))
        let agenda = TVAgenda(session: CompanionSession(api: api))
        agenda.selected = try #require(BroadcastDay.parse("2026-12-29"))
        agenda.selectFormat("数字发行")
        let dial = TVRemoteDial()
        func rotate(_ days: Double) {
            let p = point(days)
            dial.sample(x: p.x, y: p.y)
        }
        let target = TVDialTarget()
        target.advance = { agenda.advance(by: $0) }
        dial.focus(target)
        rotate(0)
        #expect(dial.feedback.offset == 0)
        #expect(!dial.blocksMovement)
        for i in 1...56 { rotate(Double(i) / 8) }
        dial.sample(x: 0, y: 0)
        #expect(dial.feedback.offset == nil)
        #expect(dial.blocksMovement)
        #expect(BroadcastDay.iso(agenda.selected) == "2027-01-05")
        rotate(4)
        rotate(3)
        #expect(BroadcastDay.iso(agenda.selected) == "2027-01-04")
        dial.press()
        #expect(!dial.blocksMovement)
        #expect(dial.feedback.offset == nil)
        rotate(0)
        rotate(-1)
        dial.focus(nil)
        rotate(-2)
        rotate(-3)
        #expect(BroadcastDay.iso(agenda.selected) == "2027-01-03")
        #expect(agenda.filters.format == "数字发行")
        #expect(!dial.blocksMovement)
        #expect(dial.feedback.offset == nil)
    }
}

@MainActor
struct TVSearchCalendarTests {
    @Test func groupedResultsPreviewOneRowAndKeepAllHitsInOneSource() throws {
        let films: [SearchHit] = try (1...10).map { id in
            let json = #"{"key":"MOV:\#(id)","title":"试映","type":"MOV"}"#
            return .film(try JSONDecoder().decode(CompanionFilm.self, from: Data(json.utf8)))
        }
        let group = GlobalSearchStore.Group(hits: films, pages: 1)
        for list in [false, true] {
            let preview = TVSearch.ResultGroup(source: .library, group: group, filtered: films,
                                               grouped: true, list: list)
            #expect(preview.showAll)
            #expect(preview.hits.count == (list ? 5 : 6))
            let full = TVSearch.ResultGroup(source: .library, group: group, filtered: films,
                                            grouped: false, list: list)
            #expect(!full.showAll)
            #expect(full.hits.map(\.id) == films.map(\.id))
        }
    }

    @Test func aFilteredPageWithMoreResultsOrAnErrorIsNotEmpty() {
        var group = GlobalSearchStore.Group(cursor: 2, pages: 1)
        func section(grouped: Bool = true) -> TVSearch.ResultGroup {
            TVSearch.ResultGroup(source: .online, group: group, filtered: [], grouped: grouped, list: false)
        }
        #expect(section().showAll)
        #expect(!section().empty)
        #expect(!section(grouped: false).showAll)
        group.loading = .more
        #expect(!section().waiting)
        group.loading = nil
        group.failedAppend = true
        group.error = "暂时不可用"
        #expect(section().group?.cursor == 2)
        #expect(section().group?.failedAppend == true)
        group.cursor = nil
        #expect(!section().empty)
        group.error = nil
        #expect(section().empty)
    }

    @Test func calendarRestoresOnlyThisServerAndAccountWithoutPersistingTheDate() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func agenda(_ name: String?, _ host: String = "first.invalid") throws -> TVAgenda {
            let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://" + host)), accountName: name)
            return TVAgenda(session: CompanionSession(api: api), defaults: defaults)
        }
        let owner = try agenda("viewer")
        owner.selectFormat("数字发行")
        owner.filters.onlySubscribed = true
        owner.week(2)
        let restored = try agenda("viewer")
        #expect(restored.filters == owner.filters)
        #expect(restored.filters.kind == "MOV")
        #expect(restored.selected == restored.today)
        for other in [try agenda("guest"), try agenda("viewer", "second.invalid"), try agenda(nil)] {
            #expect(other.filters == CalendarFilters(key: nil))
        }
        restored.selectFormat("")
        #expect(restored.filters.kind == "MOV" && restored.filters.format.isEmpty)
        restored.filters.reset()
        let cleared = try agenda("viewer")
        #expect(cleared.filters == CalendarFilters(key: nil))
    }

    @Test func returningToCalendarKeepsTheSelectedWeekButTodayTracksTheServer() throws {
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://row9.invalid")))
        let agenda = TVAgenda(session: CompanionSession(api: api))
        func snapshot(_ day: String) throws -> CalendarMonth {
            let json = #"{"today":"\#(day)","pending":false,"partial":false,"searches":[],"history":[],"events":[]}"#
            return try JSONDecoder().decode(CalendarMonth.self, from: Data(json.utf8))
        }
        try agenda.apply(snapshot("2026-12-26"))
        #expect(BroadcastDay.iso(agenda.selected) == "2026-12-26")
        agenda.week(1)
        try agenda.apply(snapshot("2026-12-27"))
        #expect(BroadcastDay.iso(agenda.selected) == "2027-01-02")
        #expect(BroadcastDay.iso(agenda.today) == "2026-12-27")
        agenda.selected = agenda.today
        try agenda.apply(snapshot("2026-12-28"))
        #expect(BroadcastDay.iso(agenda.selected) == "2026-12-28")
    }

    @Test func calendarCountsEpisodesAndKeepsLaterDaysOutOfTheTotal() throws {
        let json = #"{"key":"TV:902","type":"TV","title":"末班来信"}"#
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(json.utf8))
        let first = try #require(BroadcastDay.parse("2026-12-31"))
        let second = try #require(BroadcastDay.parse("2027-01-01"))
        let entries = (1...7).map { number in
            CalendarEntry(id: "902:2:\(number)", date: number == 1 ? first : second, film: film,
                          label: "第 \(number) 集", status: "", subscribed: false, searched: false)
        }
        let days = TVCalendarDays(entries)
        #expect(days.adjacentPreviews(to: first).map(\.id) == [entries[1].id])
        #expect(days.adjacentPreviews(to: second).map(\.id) == [entries[0].id])
        #expect(days.count(on: first) == 1)
        #expect(days.rows(on: first).map(\.id) == entries.prefix(4).map(\.id))
        #expect(days.next(after: first) == second)
        #expect(days.count(on: second) == 6)
        #expect(days.rows(on: second).map(\.id) == entries.dropFirst().map(\.id))
        #expect(days.next(after: second) == nil)
        let third = try #require(BroadcastDay.parse("2027-01-02"))
        #expect(days.rows(on: third).isEmpty)
    }

    @Test func missingCalendarCoverageIsNotAnEmptyDay() throws {
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://row9.invalid")))
        let agenda = TVAgenda(session: CompanionSession(api: api))
        #expect(!agenda.showsCount(0, on: agenda.today))
        let json = """
        {"today":"2026-12-28","start":"2026-12-28","end":"2026-12-31",
         "pending":false,"partial":false,"searches":[],"history":[],"events":[]}
        """
        try agenda.apply(JSONDecoder().decode(CalendarMonth.self, from: Data(json.utf8)))
        #expect(agenda.showsCount(0, on: agenda.today))
        agenda.week(1)
        #expect(!agenda.showsCount(0, on: agenda.selected))
        #expect(agenda.showsCount(1, on: agenda.selected))
    }
}
