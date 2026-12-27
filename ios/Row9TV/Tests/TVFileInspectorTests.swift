import Foundation
import Testing
@testable import Row9TV

struct TVFileInspectorTests {
    typealias Version = FilmHoldings.Version
    let key = String(repeating: "a", count: 64)
    let stream = String(repeating: "b", count: 64)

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
