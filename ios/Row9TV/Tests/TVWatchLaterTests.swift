import Foundation
import Testing
@testable import Row9TV

struct TVWatchLaterTests {
    private func selection(type: String = "MOV", season: Int = 2, episode: Int? = nil) throws -> TVWatchSelection {
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data("""
        {"key":"local:library","type":"\(type)","title":"午夜来信","local":true,
         "item_id":"library","media_server":"jellyfin"}
        """.utf8))
        let target = try #require(WatchTarget(film: film, holdings: nil))
        return TVWatchSelection(target: target, season: season, episode: episode)
    }

    private func snapshot(_ mode: WatchMode, enabled: Bool = true, available: Bool = true,
                          items: String = "") throws -> WatchSnapshot {
        try JSONDecoder().decode(WatchSnapshot.self, from: Data("""
        {"mode":"\(mode.rawValue)","enabled":\(enabled),"available":\(available),
         "reason":"","revision":"account-v1","name":"影院","items":[\(items)]}
        """.utf8))
    }

    @Test func onceNeverChangesSavedModeOrMovesExistingEntries() throws {
        let movie = try selection()
        let saved = try snapshot(.local)
        #expect(movie.request(in: saved)?.mode == .local)
        let once = try #require(movie.request(in: saved, once: .plugin))
        #expect(once.mode == .plugin)
        #expect(once.revision == saved.revision)
        #expect(once.moving == nil && !once.needsEpisode)
        #expect(movie.request(in: saved)?.mode == .local)

        let queued = try snapshot(.local, items: """
        {"mode":"plugin","title":"午夜来信","item_id":"library","entry_id":"q","type":"MOV"}
        """)
        #expect(movie.entries(in: queued).count == 1)
        #expect(movie.request(in: queued, once: .plugin) == nil)
        let additional = try #require(movie.request(in: queued, once: .local))
        #expect(additional.moving == nil)
    }

    @Test func unavailableDefaultNeverFallsBackSilently() throws {
        let movie = try selection()
        let offline = try snapshot(.plugin, available: false)
        #expect(movie.request(in: offline) == nil)
        #expect(movie.request(in: offline, once: .local)?.mode == .local)
        let disabled = try snapshot(.local, enabled: false)
        #expect(movie.request(in: disabled) == nil)
        #expect(movie.request(in: disabled, once: .plugin) == nil)
    }

    @Test func seriesAndEpisodeMembershipHaveDifferentScopes() throws {
        let series = try selection(type: "TV")
        let current = try selection(type: "TV", episode: 3)
        let next = try selection(type: "TV", episode: 4)
        let otherSeason = try selection(type: "TV", season: 1, episode: 3)
        let plugin = try snapshot(.plugin, items: """
        {"mode":"plugin","type":"TV","title":"午夜来信","entry_id":"episode","item_id":"e3",
         "series_id":"library","season":2,"episode":3}
        """)
        #expect(series.entries(in: plugin).isEmpty)
        #expect(series.queuedTitle(in: plugin) == nil)
        #expect(current.queuedTitle(in: plugin) == "已待播")
        #expect(series.request(in: plugin) == nil)
        #expect(series.request(in: plugin, once: .local)?.target.id == "library")
        #expect(current.entries(in: plugin).count == 1)
        #expect(current.request(in: plugin) == nil)
        #expect(next.entries(in: plugin).isEmpty)
        #expect(next.request(in: plugin)?.needsEpisode == true)
        #expect(otherSeason.entries(in: plugin).isEmpty)

        let local = try snapshot(.local, items: """
        {"mode":"local","type":"TV","title":"午夜来信","entry_id":"series","item_id":"library"}
        """)
        #expect(series.entries(in: local).count == 1)
        #expect(current.queuedTitle(in: local) == "整剧已待播")
        #expect(current.entries(in: local).count == 1)
        #expect(next.request(in: local) == nil)
        #expect(next.request(in: local, once: .plugin)?.needsEpisode == true)
    }

    @Test func removalTargetsOnlyTheSelectedEpisodeOrWholeSeries() throws {
        let entries = """
        {"mode":"local","type":"TV","title":"午夜来信","entry_id":"series","item_id":"library"},
        {"mode":"plugin","type":"TV","title":"午夜来信","entry_id":"episode","item_id":"e3",
         "series_id":"library","season":2,"episode":3},
        {"mode":"plugin","type":"TV","title":"午夜来信","entry_id":"other","item_id":"e4",
         "series_id":"library","season":2,"episode":4}
        """
        let current = try selection(type: "TV", episode: 3)
        let state = try snapshot(.local, items: entries)
        let choices = current.removals(in: state)
        #expect(choices.map(\.entry.id) == ["series", "episode"])
        #expect(choices.map(\.title) == ["从 Row 9 移出整剧", "移出本集的跨端待播"])
        #expect(choices.allSatisfy { $0.revision == state.revision })
        let series = try selection(type: "TV")
        #expect(series.removals(in: state).map(\.entry.id) == ["series"])
        let offline = try snapshot(.plugin, available: false, items: entries)
        #expect(current.removals(in: offline).map(\.entry.id) == ["series"])
        let disabled = try snapshot(.plugin, enabled: false, items: entries)
        #expect(current.removals(in: disabled).isEmpty)
    }

    @Test func movieRemovalNeedsAValidEntryAndMatchingTitle() throws {
        let movie = try selection()
        let state = try snapshot(.local, items: """
        {"mode":"local","type":"MOV","title":"午夜来信","entry_id":"","item_id":"library"},
        {"mode":"local","type":"MOV","title":"其他电影","entry_id":"q","item_id":"other"},
        {"mode":"plugin","type":"MOV","title":"午夜来信","entry_id":"valid","item_id":"library"}
        """)
        #expect(movie.removals(in: state).map(\.entry.id) == ["valid"])
    }

    @Test func onlyOneUnplayedMatchingEpisodeCanBeQueued() throws {
        let current = try selection(type: "TV", episode: 3)
        func row(_ id: String, season: Int = 2, number: Int = 3,
                 played: Bool = false, inProgress: Bool = false) -> WatchEpisode {
            WatchEpisode(item_id: id, title: "", season: season, episode: number, played: played, in_progress: inProgress)
        }
        let valid = row("e3")
        let other = row("other", season: 1)
        let resolved = try current.resolve([other, valid, row("e4", number: 4)])
        #expect(resolved.item_id == "e3")
        for rejected in [[other], [row("library")], [row("")], [row("e3", played: true)],
                         [row("e3", inProgress: true)], [valid, row("duplicate", played: true)]] {
            #expect(throws: NastoolAPIError.self) { try current.resolve(rejected) }
        }
    }
}
