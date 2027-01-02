import Foundation
import Testing
@testable import Row9TV

struct TVActivityDialTests {
    private func task(_ id: Int, _ episode: String, series: String = "902",
                      state: String = "ready", unread: Bool = false) throws -> TVActivityEntry {
        let json = """
        {"id":\(id),"revision":\(id),"type":"TV","title":"测试剧集","tmdbid":"\(series)",
         "episode":"\(episode)","state":"\(state)","unread":\(unread),
         "events":[{"kind":"\(state)","time":1735689600}]}
        """
        return .record(try JSONDecoder().decode(InboxItem.self, from: Data(json.utf8)))
    }

    @Test func attentionDoesNotDependOnUnreadOrErrorDescription() throws {
        for state in ["ready", "complete", "running", "queued", "paused"] {
            let item = try task(1, "S01E01", state: state, unread: true)
            #expect(!item.needsAttention)
        }
        for state in ["download_error", "transfer_error", "identify", "conflict", "missing", "unlinked"] {
            let item = try task(1, "S01E01", state: state)
            #expect(item.needsAttention)
        }
    }

    @Test func turnsUseExistingEpisodesAndStopWithoutMarking() throws {
        let entries = try [task(3, "S01E03", unread: true), task(2, "S01E02"), task(9, "S01E09"),
                           task(4, "S01E04"), task(1, "S01E01"), task(5, "S01E05", state: "paused")]
        let groups = TVActivityGroup.collect(entries, bySeason: true)
        let group = try #require(groups.first)
        #expect(group.dialEntry(from: group.first.id, by: 1)?.id == "a:4")
        #expect(group.dialEntry(from: "a:4", by: 1)?.id == "a:9")
        #expect(group.dialEntry(from: "a:9", by: -2)?.id == "a:3")
        #expect(group.dialEntry(from: "a:4", by: -20)?.id == "a:1")
        #expect(group.dialEntry(from: "a:2", by: 20)?.id == "a:9")
        #expect(group.dialEntry(from: "a:1", by: -1) == nil)
        #expect(group.dialEntry(from: "a:9", by: 1) == nil)
        #expect(group.dialEntry(from: "a:4", by: 0) == nil)
        #expect(group.dialEntry(from: "a:5", by: -1) == nil)
        #expect(group.members.filter(\.unread).map(\.id) == ["a:3"])
        #expect(group.acceptsDial(rowFocused: true, episodeFocus: nil))
        #expect(group.acceptsDial(rowFocused: false, episodeFocus: "a:9"))
        #expect(!group.acceptsDial(rowFocused: false, episodeFocus: nil))
        #expect(!group.acceptsDial(rowFocused: false, episodeFocus: "a:5"))
        #expect(groups.last?.acceptsDial(rowFocused: true, episodeFocus: nil) == false)
    }

    @Test func repeatedEpisodesKeepDistinctTaskHistories() throws {
        let entries = try [task(41, "S01E04"), task(40, "S01E04", unread: true), task(90, "S01E09")]
        let group = try #require(TVActivityGroup.collect(entries, bySeason: true).first)
        #expect(group.dialEntry(from: "a:41", by: 1)?.id == "a:40")
        #expect(group.dialEntry(from: "a:90", by: -1)?.unread == true)
        #expect(group.dialEntry(from: "a:40", by: -1)?.unread == false)
    }

    @Test func stillsRequireMatchingSeriesSeasonAndLocalFile() throws {
        let entries = try [task(3, "S01E03"), task(9, "S01E09")]
        let series = try #require(TVActivityGroup.collect(entries, bySeason: true).first?.previewSeries)
        let json = """
        {"local":true,"complete":true,"versions":[],"episodes":{"3":[{"item_id":"episode3"}]},
         "episode_details":{"3":{"title":"第三集","still":"/stills/3"},"9":{"title":"已删除"}}}
        """
        let library = try JSONDecoder().decode(FilmHoldings.self, from: Data(json.utf8))
        let preview = TVActivitySeasonPreview(film: series, library: library)
        #expect(preview.episode(for: entries[0])?.imagePath == "/stills/3")
        #expect(preview.episode(for: entries[1]) == nil)
        let otherSeason = try task(13, "S02E03")
        let otherSeries = try task(23, "S01E03", series: "903")
        #expect(preview.episode(for: otherSeason) == nil)
        #expect(preview.episode(for: otherSeries) == nil)
    }
}
