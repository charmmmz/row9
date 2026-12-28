import Foundation
import Testing
@testable import Row9TV

struct TVFileInspectorTests {
    typealias Version = FilmHoldings.Version
    let key = String(repeating: "a", count: 64)
    let stream = String(repeating: "b", count: 64)

    @Test func readOnlyTracksOnlyPageAcrossLongGapsAndTheTail() {
        let video = CGRect(x: 0, y: 0, width: 900, height: 100)
        let audio = CGRect(x: 0, y: 220, width: 900, height: 100)
        let subtitle = CGRect(x: 0, y: 1120, width: 900, height: 100)
        #expect(TVPageButtons.pages(height: 800, viewport: 800, buttons: [video, audio]).isEmpty)
        #expect(TVPageButtons.pages(height: 1220, viewport: 800, buttons: [video, audio, subtitle]) == [320..<920])
        #expect(TVPageButtons.pages(height: 1260, viewport: 800, buttons: [video, audio]) == [320..<790, 790..<1260])
        #expect(TVPageButtons.pages(height: 1500, viewport: 800, buttons: []) == [0..<500, 500..<1000, 1000..<1500])
    }

    @Test func subtitleComparisonKeepsLanguageAndRateEvidence() throws {
        let pair = try JSONDecoder().decode([SubtitleCandidate].self, from: Data("""
        [{"candidate":"one","name":"film.srt","language":"英 简 繁 双语","format":"SRT","release":"WEB",
          "video_rate":"23.976 fps","rate":"","match":false,"filename_match":true},
         {"candidate":"two","name":"film.ass","language":"","format":"ASS","release":"BD",
          "video_rate":"23.976 fps","rate":"25 fps","match":true,"rate_mismatch":true}]
        """.utf8))
        #expect(pair[0].tvLanguage == "中英双语")
        #expect(pair[0].tvFormat == "简繁 · SRT")
        #expect(pair[0].tvSubtitleRate == "文件名匹配 · 帧率待核对")
        #expect(pair[1].tvLanguage == "语言未知")
        #expect(pair[1].tvSubtitleRate == "帧率不同 · 25 fps")
        #expect(pair[1].tvMatchText == "帧率不同 · 视频 23.976 / 字幕 25 fps")
    }

    @Test func subtitleMatchesKeepFrameRateWarningsAndUnknownsDistinct() throws {
        func status(video: String?, subtitle: String, matched: Bool, mismatch: Bool? = nil) -> String {
            SubtitleCandidate(candidate: "1", name: "spring", language: "中文", format: "srt", release: "HD",
                              rate: subtitle, match: matched, source: nil, video_rate: video,
                              hash_match: nil, filename_match: nil, rate_mismatch: mismatch).tvMatchText
        }
        #expect(status(video: "23.976 fps", subtitle: "25 fps", matched: true, mismatch: true)
                == "帧率不同 · 视频 23.976 / 字幕 25 fps")
        #expect(status(video: "25 fps", subtitle: "25 fps", matched: true) == "片源规格相符 · 25 fps")
        #expect(status(video: nil, subtitle: "25 fps", matched: true) == "片源规格相符 · 帧率待核对 · 字幕 25 fps")
        #expect(status(video: "", subtitle: "", matched: false) == "帧率待核对")
        #expect(status(video: nil, subtitle: "25 fps", matched: false, mismatch: true)
                == "帧率不同 · 字幕 25 fps")
    }

    @Test func addedSubtitleKeepsAllOtherTracksInOrder() throws {
        let listing = try JSONDecoder().decode(SubtitleListing.self, from: Data("""
            {"known":true,"reason":"","tracks":[
                {"label":"内嵌","external":false,"file":"Spring.1.srt"},
                {"label":"中文","external":true,"file":"Spring.srt"},
                {"label":"中文","external":true,"file":"Spring.1.srt","indexed":false},
                {"label":"英文","external":true,"file":"Spring.en.srt"}
            ]}
            """.utf8))
        let rows = listing.tvRows(addedFile: "Spring.1.srt")
        #expect(rows.addedID == 2)
        #expect(rows.tracks.map(\.id) == [2, 0, 1, 3])
        #expect(listing.tracks.map(\.id) == [0, 1, 2, 3])
        #expect(listing.tvRows(addedFile: "missing.srt").addedID == nil)
        #expect(listing.tvRows(addedFile: nil).tracks.map(\.id) == [0, 1, 2, 3])
    }

    private func inspection(_ fields: String, season: Int = 2, episode: Int? = 3) throws -> TVFileInspection {
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"TV:19","type":"TV","title":"试映","tmdbid":"19","item_id":"other"}"#.utf8))
        let file = try JSONDecoder().decode(Version.self, from: Data(fields.utf8))
        return TVFileInspection(film: film, file: file, season: season, episode: episode)
    }

    @Test func priorityDoesNotChangePlaybackOrMoveFieldsAcrossTracks() throws {
        let model = try inspection("""
        {"audio_tracks":[
            {"id":0,"label":"Mono","language":"eng","codec":"FLAC","channels":1,"is_default":true,"lossless":true},
            {"id":1,"label":"Mix","language":"eng","codec":"TrueHD","spatial":"Dolby Atmos","channels":8,"is_best":true},
            {"id":2,"label":"Mix","language":"eng","codec":"TrueHD","channels":8,"title":"Original Mix"},
            {"id":3,"label":"Commentary","language":"eng","commentary":true,"is_best":true},
            {"id":4,"label":"Isolated Score","language":"eng","is_best":true},
            {"id":5,"label":"Music","language":"und","codec":"AAC","channels":2}
        ],"stream_details":{"video":[],"audio":{
            "0":[{"label":"码率","value":"530","unit":"kbps"}],
            "1":[{"label":"码率","value":"4.85","unit":"Mbps"}]}}}
        """)
        #expect(model.formats.audio == .thdatmos)
        #expect(model.formats.channels == "7.1")
        #expect(model.audio.primary?.id == 1)
        #expect(model.file.audio_tracks?.first?.is_default == true)
        let sections = model.audio.sections
        #expect(sections.map(\.title) == ["英语", nil, "配乐与评论"])
        let rows = sections.flatMap(\.rows)
        try #require(rows.map(\.id) == [1, 0, 2, 5, 4, 3])
        #expect(rows[0].fields(model.details(nil)).first?.value == "4.85")
        #expect(rows[1].fields(model.details(nil)).first?.value == "530")
        #expect(rows[1].track.channelText == "1.0")
        #expect(rows[2].track.mark == .thd)
        #expect(rows[2].originalTitle == "Original Mix")
        #expect(rows[3].name == "音轨 6")
        #expect(Set(rows.map(\.disclosureKey)).count == rows.count)
    }

    @Test func onlyTheSelectedVersionReceivesItsOwnProbeAndSubtitleTarget() throws {
        let source = """
        {"file_key":"\(key)","item_id":"series","stream_probe":{"kind":"TV","item":"series","season":2,"key":"\(stream)"},
         "stream_details":{"video":[{"label":"帧率","value":"24"}],"audio":{}}}
        """
        let model = try inspection(source)
        #expect(model.target?.item == "series")
        #expect(model.target?.key == key)
        #expect(model.target?.episodeLabel == "S02E03")
        #expect(model.probe?.key == stream)
        let extra = Version.StreamDetails(video: [.init("帧率", "23.976", "fps")], audio: [:])
        #expect(model.details(.init(key: key, details: extra))?.video.first?.value == "24")
        #expect(model.details(.init(key: stream, details: nil))?.video.first?.value == "24")
        #expect(model.details(.init(key: stream, details: extra))?.video.first?.value == "23.976")
        let otherSeason = try inspection(source, season: 3)
        let wholeSeason = try inspection(source, episode: nil)
        #expect(otherSeason.probe == nil)
        #expect(wholeSeason.probe == nil)
        #expect(wholeSeason.target == nil)
        let differentOwner = try inspection(source.replacingOccurrences(of: "\"item\":\"series\"", with: "\"item\":\"other\""))
        #expect(differentOwner.probe == nil)
    }

    @Test func legacyTracksStaySeparateAndUnverifiedAudioIsOmitted() throws {
        let old = try inspection("""
        {"audio":["Director Commentary","Isolated Score","Original Mono"],"sound":"atmos","carrier":"thd",
         "resolution":"4K","video_detail":"3840 × 2160 · 23.976 fps"}
        """)
        #expect(old.legacyTracks == ["Original Mono", "Isolated Score", "Director Commentary"])
        #expect(!old.formats.hasSound)
        #expect(old.formats.range == nil)
        #expect(old.target == nil)
        #expect(old.file.videoFields().map(\.label) == ["分辨率", "帧率"])
        let guessed = try inspection(#"{"sound":"atmos","carrier":"thd","inferred":["audio"]}"#)
        #expect(!guessed.formats.hasSound)
        let commentary = try inspection(#"{"sound":"thd","audio":["Director Commentary"]}"#)
        #expect(!commentary.formats.hasSound)
    }

    @Test func identicalMixesStaySeparateAndFallBackToTheDefaultMainTrack() throws {
        let model = try inspection("""
        {"audio_tracks":[
            {"id":0,"label":"Stereo","language":"eng","codec":"AAC","channels":2,"bitrate":192000},
            {"id":1,"label":"Stereo","language":"eng","codec":"AAC","channels":2,"bitrate":256000,"is_default":true}
        ]}
        """)
        let group = try #require(model.audio.sections.first)
        #expect(group.title == "英语")
        #expect(group.rows.map(\.id) == [1, 0])
        #expect(group.rows.compactMap { $0.fields(nil).first?.value } == ["256", "192"])
        #expect(model.formats.codec == "AAC")
        #expect(model.formats.channels == "2.0")
    }
}
