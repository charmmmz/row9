import Foundation
import Testing
@testable import Row9TV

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
            #expect(preview.hits.count == (list ? SearchSource.library.previewCount : TVLibrary.posterColumns.count))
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
}
