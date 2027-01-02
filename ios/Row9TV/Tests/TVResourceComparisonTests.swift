import Foundation
import Testing
@testable import Row9TV

struct TVResourceComparisonTests {
    private func release(_ id: Int, kind: String = "MOV", media: String = "901", episode: String = "",
                         resolution: String = "2160p", source: String = "UHD Blu-ray",
                         gb: Int = 10, extra: String = "") throws -> ReleaseOption {
        try JSONDecoder().decode(ReleaseOption.self, from: Data("""
            {"id":\(id),"kind":"\(kind)","tmdbid":"\(media)","episode":"\(episode)",
             "respix":"\(resolution)","restype":"\(source)","size":\(gb * 1_073_741_824)\(extra)}
            """.utf8))
    }

    @Test func filtersIntersectAndKeepTheExistingOrder() throws {
        let rows = try [release(1, gb: 40), release(2, gb: 9), release(3, resolution: "1080p"),
                        release(5, source: "WEB-DL"), release(6, gb: 39), release(4)]
        var filters = TVResourceFilters()
        #expect(filters.apply(to: rows).map(\.id) == [1, 2, 3, 5, 6, 4])
        filters.size = .large
        #expect(filters.apply(to: rows).map(\.id) == [1])
        filters.size = .small
        #expect(filters.apply(to: rows).map(\.id) == [2])
        filters.size = .medium
        filters.resolution = "2160p"
        filters.source = "UHD Blu-ray"
        #expect(filters.count == 3)
        #expect(filters.apply(to: rows).map(\.id) == [6, 4])
        filters.resolution = "720p"
        #expect(filters.apply(to: rows).isEmpty)
    }

    @Test func releaseHeadingLeavesOnlyUnambiguousResolutionToThePictureMark() throws {
        #expect(try release(1).tvReleaseHeading == "蓝光")
        #expect(try release(2, resolution: "1080p", source: "WEB-DL").tvReleaseHeading == "WEB-DL")
        #expect(try release(3, resolution: "576p", source: "DVD").tvReleaseHeading == "576p DVD")
        #expect(try release(4, source: "").tvReleaseHeading == "4K")
        #expect(try release(5, resolution: "1440p", source: "WEB-DL").tvReleaseHeading == "1440p WEB-DL")
    }

    @Test func missingValuesRemainUnknown() throws {
        let row = try JSONDecoder().decode(ReleaseOption.self, from: Data(#"{"id":7,"kind":"MOV","tmdbid":"901"}"#.utf8))
        #expect(TVResourceFilters(size: .small).apply(to: [row]).isEmpty)
        #expect(TVResourceFilters(size: .unknown).apply(to: [row]).count == 1)
        #expect(TVResourceFilters.Size(bytes: 0) == .unknown)
        let known = try release(1, extra: #","reseffect":"DV","audio_tags":["TrueHD Atmos"]"#)
        let current = try release(2)
        let comparison = TVResourceComparison(pinned: known, current: current)
        #expect(comparison.differences == [.range, .audio])
        #expect(comparison.current.specs[.range] == "未知")
        #expect(TVResourceComparison(pinned: known, current: known).differences.isEmpty)
    }

    @Test func comparisonRequiresMatchingTitleAndEpisodeRange() throws {
        let pinned = try release(1, kind: "TV", episode: "S02E03")
        let matching = try release(2, kind: "TV", episode: "s02 e03", gb: 15)
        #expect(TVResourceComparison(pinned: pinned, current: matching).differences == [.size])
        let others = try [release(3, kind: "TV", episode: "S02E04", gb: 15),
                          release(4, kind: "TV", episode: "S02", gb: 15),
                          release(5, kind: "TV", media: "902", episode: "S02E03", gb: 15),
                          release(6, gb: 15)]
        for other in others {
            let comparison = TVResourceComparison(pinned: pinned, current: other)
            #expect(!comparison.sameTarget && comparison.differences.isEmpty)
        }
    }
}
