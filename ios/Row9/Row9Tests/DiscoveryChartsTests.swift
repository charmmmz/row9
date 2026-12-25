import SwiftUI
import Testing
@testable import Row9

@MainActor
struct DiscoveryChartsTests {
    private let week = DiscoveryChart(id: "week", provider: "TMDB", title: "本周趋势",
                                      kinds: ["all", "MOV", "TV"], regional: false, interleave: false)
    private let streaming = DiscoveryChart(id: "streaming", provider: "TMDB", title: "流媒体热门",
                                           kinds: ["MOV", "TV"], regional: true, interleave: false)
    private let popular = DiscoveryChart(id: "douban", provider: "豆瓣", title: "热门",
                                         kinds: ["MOV", "TV", "all"], regional: false, interleave: true)
    private let calendar = DiscoveryChart(id: "bangumi", provider: "Bangumi", title: "放送表",
                                          kinds: ["TV"], regional: false, interleave: false)
    private let trakt = DiscoveryChart(id: "trakt-trending", provider: "Trakt", title: "实时热看",
                                       kinds: ["MOV", "TV"], regional: false, interleave: false)

    @Test func catalogOrderAndSelectionRespectCurrentPermissions() {
        let unknown = DiscoveryChart(id: "future", provider: "TMDB", title: "其它",
                                     kinds: ["unknown"], regional: false, interleave: false)
        let available = DiscoveryChart.available([week, streaming, week, unknown, popular, calendar])
        #expect(available == [week, streaming, popular, calendar])
        let store = DiscoveryChartStore()
        store.selection = ChartSelection(trakt)
        #expect(store.current(in: []) == nil)
        #expect(store.current(in: available)?.chart == week)
        #expect(store.current(in: available + [trakt])?.chart == trakt)
    }

    @Test func onlyCompatibleKindsAndFiltersCarryOver() {
        var trend = ChartSelection(week)
        #expect(trend.ranked && trend.chart.label(for: trend.kind) == "全部")
        #expect(trend.query(region: "ES") == ["source": "week", "kind": "all"])
        #expect(ChartSelection(streaming, previous: trend).kind == "MOV")
        trend.kind = "TV"
        let series = ChartSelection(streaming, previous: trend)
        #expect(series.query(region: "ES") == ["source": "streaming", "region": "ES", "kind": "TV"])
        #expect(series.query(region: nil)["region"] == "US")
        var mixed = ChartSelection(popular, previous: series)
        #expect(mixed.kind == "MOV")
        mixed.kind = "all"
        #expect(!mixed.ranked && mixed.chart.label(for: mixed.kind) == "混排")
        var day = ChartSelection(calendar, previous: mixed)
        day.weekday = 7
        #expect(!day.ranked)
        #expect(day.query(region: "ES") == ["source": "bangumi", "kind": "TV", "weekday": "7"])
        #expect(ChartSelection(week, previous: day) == ChartSelection(week))
    }

    private func page(_ items: String, more: Bool = false) throws -> CompanionPage {
        try JSONDecoder().decode(CompanionPage.self, from: Data("""
        {"items":[\(items)],"more":\(more)}
        """.utf8))
    }

    @Test func identitiesAndRatingsReachRowsWithoutConfusingSources() throws {
        let result = try page("""
        {"key":"MOV:DB:41","type":"MOV","tmdbid":"DB:41","title":"豆瓣","year":2025,"local":true,
         "rating":{"label":"豆瓣","display":"8.8"}},
        {"key":"TV:BG:43","type":"TV","tmdbid":"","title":"动画","weekday":"星期六","year":2026},
        {"key":"TV:BG:../42","type":"TV","title":"无效编号"}
        """)
        let movie = result.items[0], show = result.items[1]
        #expect(movie.catalogID == "DB:41" && movie.mediaID == nil)
        #expect(movie.chartPoster.isFavorite && movie.chartPoster.year == "2025")
        #expect(HomePosterRating.badge(for: movie.chartPoster, source: "豆瓣")?.displayText == "8.8")
        #expect(show.catalogID == nil && show.favoriteKey == "TV:BG:43")
        #expect(show.chartPoster.year == "星期六" && show.released == "2026")
        #expect(show.bangumiURL?.absoluteString == "https://bgm.tv/subject/43")
        #expect(movie.bangumiURL == nil && result.items[2].bangumiURL == nil)
    }

    @Test func doubanPostersUseTheServersPhotoProxy() throws {
        let base = try #require(URL(string: "https://media.example"))
        let source = "https://img3.doubanio.com/view/photo/s_ratio_poster/public/p1.jpg"
        let resolved = try #require(HomeImageURLResolver.resolvedURL(path: source, baseURL: base))
        #expect(resolved.host == base.host && resolved.path == "/douban/image")
        #expect(URLComponents(url: resolved, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == source)
        let unrelated = "https://notdoubanio.com/view/photo/1.jpg"
        #expect(HomeImageURLResolver.resolvedURL(path: unrelated, baseURL: base)?.absoluteString == unrelated)
    }

    @Test func pagingDeduplicatesAndRetriesJustTheFailedPage() async throws {
        let store = DiscoveryChartStore()
        let query = ChartSelection(week).query(region: nil)
        let movie = #"{"key":"MOV:12","type":"MOV","tmdbid":12,"title":"电影"}"#
        let show = #"{"key":"TV:12","type":"TV","tmdbid":"12","title":"剧集"}"#
        await store.load(query) { params in
            #expect(params["page"] == "1")
            return try page(movie + "," + movie, more: true)
        }
        await store.load(query) { _ in Issue.record("重复获取首页"); return try page("") }
        await store.load(query, .next) { _ in
            await store.load(query, .next) { _ in Issue.record("重复翻页"); return try page("") }
            throw URLError(.timedOut)
        }
        #expect(store.page == 1 && store.failedPage == 2 && store.failure != nil && store.more)
        #expect(store.films.map(\.key) == ["MOV:12"])
        await store.load(query, .next) { params in
            #expect(params["page"] == "2")
            return try page(movie + "," + show)
        }
        #expect(store.films.map(\.key) == ["MOV:12", "TV:12"])
        #expect(store.page == 2 && !store.more && store.failure == nil)
        await store.load(query, .refresh) { _ in
            #expect(store.films.count == 2)
            throw URLError(.timedOut)
        }
        #expect(store.films.count == 2 && store.failedPage == 1)
        await store.load(query, .refresh) { _ in try page("") }
        #expect(store.films.isEmpty && store.page == 1 && store.failure == nil && store.loading == nil)
    }

    @Test func lateResultsNeverReplaceAnotherChart() async throws {
        let store = DiscoveryChartStore()
        let first = ChartSelection(week).query(region: nil)
        let second = ChartSelection(popular).query(region: nil)
        await store.load(first) { _ in
            await store.load(second) { _ in
                #expect(store.films.isEmpty)
                return try page(#"{"key":"MOV:DB:1","type":"MOV","title":"新"}"#)
            }
            return try page(#"{"key":"TV:12","type":"TV","title":"旧"}"#, more: true)
        }
        #expect(store.query == second && store.films.first?.title == "新" && !store.more)
        await store.load(first, .next) { _ in Issue.record("旧榜单翻页"); return try page("") }
        #expect(store.query == second && store.loading == nil)
    }

    @Test func controlsFitCompactAndRegularWidths() {
        for chart in [streaming, calendar] {
            let view = DiscoveryChartControls(options: [week, streaming, popular, trakt, calendar],
                                              selection: .constant(ChartSelection(chart)), posters: .constant(false),
                                              region: "中国香港", chooseRegion: {}, openAll: {})
            for width: CGFloat in [320, 393, 507, 834] {
                for size: DynamicTypeSize in [.large, .accessibility3] {
                    let host = UIHostingController(rootView: view.dynamicTypeSize(size))
                    let measured = host.sizeThatFits(in: CGSize(width: width, height: 1000))
                    #expect(measured.width <= width + 1)
                    #expect(measured.height >= 44 && measured.height < 500)
                }
            }
        }
    }
}
