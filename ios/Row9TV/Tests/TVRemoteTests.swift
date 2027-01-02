import Foundation
import Testing
@testable import Row9TV

@MainActor
struct TVRemoteTests {
    @Test(arguments: [5, 7, 10, 12])
    func turnDoesNotLeakBetweenPages(_ divisions: Int) {
        let current = TVDialTarget()
        let covered = TVDialTarget()
        let dial = TVRemoteDial()
        let card = TVCardMotion()
        var steps = 0
        current.steps = divisions
        current.advance = { steps += $0 }
        covered.advance = { _ in Issue.record("inactive dial") }
        dial.focus(covered)
        dial.focus(current)
        dial.highlight(card, active: true)
        dial.resign(covered)
        for i in 0...72 {
            let angle = Double(i) * .pi / 36
            dial.sample(x: sin(angle), y: cos(angle))
        }
        #expect(steps == divisions)
        #expect(dial.blocksMovement)
        #expect(card.position == nil)
        dial.sample(x: 0, y: 0)
        #expect(dial.blocksMovement)
        dial.press()
        #expect(!dial.blocksMovement)
        dial.sample(x: 0.35, y: 0.1)
        #expect(card.position != nil)
        dial.sample(x: 0, y: 0)
        #expect(card.position == nil)
        dial.focus(nil)
        dial.highlight(card, active: false)
        #expect(!dial.isEnabled)
    }

    @Test func tiltReturnsToRestAndDoesNotRespondToHiddenCards() {
        #expect(TVCardMotion.normalized(x: 0, y: 0.01) == nil)
        #expect(TVCardMotion.normalized(x: .nan, y: 1) == nil)
        #expect(TVCardMotion.normalized(x: 3, y: 4) == CGPoint(x: 0.6, y: 0.8))
        let dial = TVRemoteDial()
        let left = TVCardMotion(), right = TVCardMotion()
        dial.highlight(left, active: true)
        dial.sample(x: 0.8, y: 0.2)
        #expect(left.position != nil)
        dial.highlight(right, active: true)
        dial.highlight(left, active: false)
        dial.sample(x: 0.5, y: 0.4)
        #expect(left.position == nil && right.position != nil)
        dial.acceptsInput = { false }
        dial.sample(x: 0.4, y: 0.2)
        #expect(right.position == nil)
        dial.highlight(right, active: false)
    }

    @Test func playOnlyVerifiedIdentity() throws {
        func read<T: Decodable>(_ json: String) throws -> T {
            try JSONDecoder().decode(T.self, from: Data(json.utf8))
        }
        let movie: CompanionFilm = try read(#"{"type":"MOV","key":"MOV:11","tmdbid":11,"item_id":"m","title":"Movie","local":true}"#)
        let incomplete: CompanionFilm = try read(#"{"type":"MOV","key":"MOV:11","tmdbid":11,"title":"Movie","local":true}"#)
        let online: CompanionFilm = try read(#"{"type":"MOV","key":"MOV:11","tmdbid":11,"item_id":"m","title":"Movie","local":false}"#)
        let episode: CompanionFilm = try read(#"{"type":"TV","key":"TV:21","tmdbid":21,"season":2,"spec_episode":5,"item_id":"m","title":"Series"}"#)
        let series: CompanionFilm = try read(#"{"type":"TV","key":"TV:21","tmdbid":21,"title":"Series"}"#)
        func link(_ f: CompanionFilm, complete: Bool = true, count: Int = 1, owner: String = "m") throws -> String? {
            let file = #"{"item_id":"\#(owner)","file_key":"\#(String(repeating:"a",count:64))","file":"movie.mkv"}"#
            let files = Array(repeating: file, count: count).joined(separator: ",")
            let lib: FilmHoldings = try read(#"{"local":true,"complete":\#(complete),"versions":[\#(files)],"episodes":{"5":[\#(files)]}}"#)
            return TVPlayerTarget.shortcut(f, library: lib)?.absoluteString
        }
        #expect(movie.tvMovieShortcut)
        #expect(!incomplete.tvMovieShortcut)
        #expect(!online.tvMovieShortcut)
        #expect(!episode.tvMovieShortcut)
        #expect(try link(movie) == "infuse://movie/11?play")
        var previouslyMultiple = movie
        previouslyMultiple.version_count = 2
        #expect(try link(previouslyMultiple) == "infuse://movie/11")
        #expect(try link(movie, count: 2) == "infuse://movie/11")
        #expect(try link(movie, complete: false) == "infuse://movie/11")
        #expect(try link(movie, owner: "other") == "infuse://movie/11")
        #expect(try link(episode) == "infuse://series/21-2-5?play")
        #expect(try link(series) == nil)
        #expect(try link(episode, count: 0) == nil)
    }
}
