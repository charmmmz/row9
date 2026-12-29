import Foundation
import Testing
@testable import Row9TV

struct TVLibraryDialTests {
    private func page(_ years: [Int?]) throws -> CompanionPage {
        let rows = years.enumerated().map { index, year -> [String: Any] in
            var row: [String: Any] = ["key": "MOV:\(index)", "title": "Film", "type": "MOV"]
            row["year"] = year
            return row
        }
        let data = try JSONSerialization.data(withJSONObject: ["items": rows])
        return try JSONDecoder().decode(CompanionPage.self, from: data)
    }

    @Test func ordinarySortPreservesPendingStepsAcrossPageBoundary() throws {
        let items = try page([2025, 2019, 2020]).items.map { TVListFilm(film: $0) }
        let start = TVLibraryDialTarget.position(1)
        let pending = start.moved(by: 7, in: items, preceding: false, following: true)
        #expect(pending == .position(8))
        #expect(pending.closest(in: items) == nil)
        #expect(pending.moved(by: -7, in: items, preceding: false, following: true) == start)
        #expect(start.moved(by: 7, in: items, preceding: false, following: false) == .position(2))
        #expect(start.moved(by: -3, in: items, preceding: false, following: false) == .position(0))
    }

    @Test func yearFollowsCalendarRegardlessOfShelfOrder() throws {
        let items = try page([2025, 2024, 2024, 2020, 2014, nil]).items.map { TVListFilm(film: $0) }
        let start = TVLibraryDialTarget.year(2014)
        let end = start.moved(by: 10, in: items, preceding: false, following: false)
        #expect(end == .year(2024))
        #expect(end.closest(in: items) == 1)
        #expect(end.moved(by: -10, in: items, preceding: false, following: false) == start)
        #expect(end.moved(by: 2, in: items, preceding: false, following: false) == .year(2025))
        #expect(start.moved(by: -2, in: items, preceding: false, following: false) == start)
        #expect(start.moved(by: -2, in: items, preceding: false, following: true) == .year(2012))
        #expect(end.moved(by: 2, in: items, preceding: true, following: false) == .year(2026))
        #expect(TVLibraryDialTarget.year(2019).closest(in: items) == 3)
        #expect(start.closest(in: []) == nil)
    }

    @MainActor @Test func yearSeekDoesNotDownloadSkippedPagesAndReusesProbes() async throws {
        let search = TVLibraryYearPages()
        var calls = [Int]()
        let match = try await search.find(2014, in: 2...101) { number in
            calls.append(number)
            return try page([2026 - number, 2026 - number])
        }
        #expect(match?.number == 12)
        #expect(match?.index == 0)
        #expect(calls.count <= 7)
        let repeated = try await search.find(2014, in: 2...101) { _ in
            Issue.record("The same query and page must reuse the previous response")
            return try page([])
        }
        #expect(repeated?.number == match?.number)
    }

    @MainActor @Test func blankYearsAndMissingYearsRespectNearestResult() async throws {
        let search = TVLibraryYearPages()
        let match = try await search.find(2021, in: 1...3) { number in
            switch number {
            case 1: try page([2025, 2022])
            case 2: try page([2019, nil])
            default: try page([nil])
            }
        }
        #expect(match?.number == 1)
        #expect(match?.index == 1)
        let last = try await search.find(1990, in: 1...3) { _ in try page([nil]) }
        #expect(last?.year == 2019)
    }
}
