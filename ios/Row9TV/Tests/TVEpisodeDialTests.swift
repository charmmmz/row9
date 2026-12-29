import Foundation
import Testing
@testable import Row9TV

struct TVEpisodeDialTests {
    private let aired = FilmCatalog.Aired(season: 2, episode: 20)

    private func episodes(total: Int = 24, library: FilmHoldings? = nil) -> FilmEpisodes {
        FilmEpisodes(season: 2, total: total, lastAired: aired, canCheckLibrary: true, holdings: library,
                     subscription: nil, transfers: [], requested: nil)
    }

    @Test func clockwiseAndCounterclockwiseTurnsKeepTheSelectionAndStopAtSeasonEdges() throws {
        let rows = episodes().rows
        let turn = TVEpisodeDial.steps
        #expect(turn == 12)
        let next = try #require(TVEpisodeDial(rows: rows, from: 5, selected: 3, delta: turn))
        #expect(next.id == 17)
        #expect(next.index == 16)
        #expect(next.selectedIndex == 2)
        #expect(TVEpisodeDial(rows: rows, from: next.id, selected: 3, delta: -turn)?.id == 5)
        #expect(TVEpisodeDial(rows: rows, from: 17, selected: nil, delta: turn)?.id == 24)
        #expect(TVEpisodeDial(rows: rows, from: 5, selected: nil, delta: -turn)?.id == 1)
        #expect(TVEpisodeDial(rows: [], from: 1, selected: nil) == nil)
    }

    @Test func missingFilterStepsOverStoredEpisodesAndHidesAnOutOfScopeSelection() throws {
        let library = try JSONDecoder().decode(FilmHoldings.self, from: Data("""
            {"local":true,"complete":true,"versions":[],"episodes":{"18":[{}],"19":[{}]},
             "episode_details":{"20":{"title":"旧标题","still":"/old","overview":"旧简介"}}}
            """.utf8))
        let gaps = episodes(library: library).visible(onlyMissing: true)
        let next = try #require(TVEpisodeDial(rows: gaps, from: 17, selected: 18, delta: 1))
        #expect(next.id == 20)
        #expect(next.count == 18)
        #expect(next.selectedIndex == nil)
        #expect(TVEpisodeDial(rows: gaps, from: 20, selected: 18, delta: -1)?.id == 17)
        #expect(TVEpisodeDial(rows: gaps, from: 18, selected: 18, delta: 1) == nil)
        let preview = TVEpisodePreview(position: next, row: gaps[next.index], season: 2, lastAired: aired,
                                       library: library, firstVersion: true)
        #expect(preview.title == "第 20 集")
        #expect(preview.details == "缺集 · 预览")
        #expect(preview.still == nil && preview.overview == nil)
    }

    @Test func previewUsesTheFocusedEpisodeAndOnlyTheMatchingRuntime() throws {
        let library = try JSONDecoder().decode(FilmHoldings.self, from: Data("""
            {"local":true,"complete":true,"versions":[],"episodes":{"1":[{},{}],"2":[{}]},
             "episode_details":{"1":{"title":"来信","still":"/one","overview":"第一封信","runtime_minutes":42},
                                "2":{"title":"站台"}}}
            """.utf8))
        let rows = episodes(library: library).rows
        let first = try #require(TVEpisodeDial(rows: rows, from: 2, selected: 2, delta: -1))
        let preview = TVEpisodePreview(position: first, row: rows[first.index], season: 2, lastAired: aired,
                                       library: library, firstVersion: true)
        #expect(preview.title == "来信")
        #expect(preview.still == "/one")
        #expect(preview.overview == "第一封信")
        #expect(preview.details == "第 1 集 · 42 分钟 · 预览")
        let selected = try #require(TVEpisodeDial(rows: rows, from: 1, selected: 1))
        let otherVersion = TVEpisodePreview(position: selected, row: rows[0], season: 2, lastAired: aired,
                                            library: library, firstVersion: false)
        #expect(otherVersion.details == "第 1 集 · 已选")
        let titleOnly = try #require(TVEpisodeDial(rows: rows, from: 2, selected: nil))
        let legacy = TVEpisodePreview(position: titleOnly, row: rows[1], season: 2, lastAired: aired,
                                      library: library, firstVersion: true)
        #expect(legacy.title == "站台")
        #expect(legacy.still == nil && legacy.overview == nil)
    }
}
