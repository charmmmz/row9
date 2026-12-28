import SwiftUI
import UIKit
import XCTest
@testable import Row9

@MainActor
final class HomeStoreTests: XCTestCase {
    func testHomeViewsFollowShelfIdentityAndStayLocalToTheAccount() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func store(_ user: String = "me", host: String = "library.example") -> HomeLayoutStore {
            HomeLayoutStore(api: NastoolAPIClient(baseURL: URL(string: "https://" + host)!,
                                                  accountName: user), defaults: defaults)
        }
        XCTAssertEqual(store().posters, HomeShelfViews())
        defaults.set(false, forKey: "discovery.home.posters")
        let home = store()
        XCTAssertTrue(home.posters.uniform)
        XCTAssertEqual(home.posters, HomeShelfViews(all: false))
        var draft = home.posters
        draft.picks = true
        draft.explore = true
        draft[.resume] = true
        draft[.recent] = true
        XCTAssertFalse(draft.uniform)
        XCTAssertFalse(home.posters[.recent])
        home.setPosters(draft)
        var order = home.layout
        order.move(.recent, by: 1)
        order.hidden.insert(.resume)
        try await home.save(order, sync: false)
        XCTAssertEqual(store().posters, draft)
        XCTAssertFalse(store().posters[.trending])
        XCTAssertFalse(store().posters[.festival])
        XCTAssertFalse(store("other").posters[.recent])
        XCTAssertFalse(store(host: "second.example").posters.picks)
        home.setPosters(HomeShelfViews())
        XCTAssertTrue(store().posters.uniform)
        XCTAssertTrue(store().posters[.saved])
    }

    func testHomeLayoutRowWrapsInsteadOfCompressingItsControls() {
        func size(_ width: CGFloat, _ type: DynamicTypeSize) -> CGSize {
            let row = HomeLayoutRow(title: "最近入库", posters: .constant(false)) {
                ForEach(0..<3, id: \.self) { _ in Color.clear.frame(width: 44, height: 44) }
            }.dynamicTypeSize(type).fixedSize(horizontal: false, vertical: true)
            return UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: width, height: 1000))
        }
        let wide = size(420, .large)
        let narrow = size(240, .large)
        XCTAssertLessThanOrEqual(narrow.width, 240)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertGreaterThan(size(320, .accessibility3).height, wide.height)
    }

    func testHomeLayoutCachesByAccountAndServerAndNeverReusesRevision() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func store(_ user: String, host: String = "library.example") -> HomeLayoutStore {
            HomeLayoutStore(api: NastoolAPIClient(baseURL: URL(string: "https://" + host)!,
                                                  accountName: user), defaults: defaults)
        }
        var layout = HomeLayout()
        XCTAssertEqual(layout.order.map(\.rawValue),
                       ["continue", "festival", "recent", "trending", "because_watched", "high_rated", "saved"])
        layout.move(.resume, by: -1)
        layout.move(.saved, by: 1)
        XCTAssertEqual(layout, HomeLayout())
        layout.move(.recent, by: -1)
        layout.hidden.insert(.resume)
        layout.revision = "expired"
        try await store("me").save(layout, sync: false)
        let next = store("me").layout
        XCTAssertEqual(next.visible.first, .recent)
        XCTAssertFalse(next.visible.contains(.resume))
        XCTAssertNil(next.revision)
        XCTAssertEqual(store("someone").layout, HomeLayout())
        XCTAssertEqual(store("me", host: "other.example").layout, HomeLayout())
    }

    func testConfigurableShelvesDoNotBecomeFixedPicksOrDropOnlineFilms() async {
        let api = ForYouAPISpy()
        let online = ForYouItem(key: "MOV:123", local: false, itemID: "", tmdbID: "123", title: "Online")
        let local = makeForYouItem(id: "1", title: "Local")
        let sections = [ForYouSection(id: "recent", title: "", subtitle: nil, items: [local]),
                        ForYouSection(id: "trending", title: "", subtitle: nil, items: [online, online, local])]
        api.response = ForYouResponse(code: 0, success: true, message: nil,
                                      data: ForYouPayload(personalized: false, sections: sections))
        let store = ForYouStore(api: api)
        await store.loadIfNeeded()
        XCTAssertTrue(store.lineup.isEmpty)
        XCTAssertEqual(store.homeItems(.recent), [local])
        XCTAssertEqual(store.homeItems(.trending), [online, local])
        store.select(local)
        await store.hideCurrent()
        XCTAssertTrue(store.homeItems(.recent).isEmpty)
        XCTAssertEqual(store.homeItems(.trending), [online])
        await store.undoLastFeedback()
        XCTAssertEqual(store.homeItems(.recent), [local])
    }

    func testLineupPreviewUsesTheSameSingleHeaderRowAsRecent() async throws {
        let films = (1...10).map { makeForYouItem(id: "movie-\($0)", title: "电影 \($0)") }
        let feed = ForYouAPISpy()
        feed.response = ForYouResponse(code: 0, success: true, message: nil, data: ForYouPayload(
            personalized: false, sections: [
                ForYouSection(id: "top_picks", title: "片库精选", subtitle: nil, items: films),
                ForYouSection(id: "recent", title: "最近入库", subtitle: nil, items: films)
            ]))
        let store = ForYouStore(api: feed)
        await store.loadIfNeeded()
        XCTAssertEqual(store.lineup.count, 10)
        XCTAssertEqual(store.homeItems(.recent), store.lineup)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://example.invalid")))
        let lineup = CinemaLineup(store: store, api: api, baseURL: nil, display: .preview { _ in },
                                  artwork: LineupArtwork(), posterDensity: .standard, show: { _ in })
        let recent = HomeRecommendationShelf(shelf: .recent, store: store, api: api, baseURL: nil,
                                             density: .standard, artwork: LineupArtwork(), show: { _ in })
        for width: CGFloat in [320, 402, 834] {
            for size in [DynamicTypeSize.xSmall, .large, .xxxLarge] {
                func height(_ shelf: some View) -> CGFloat {
                    let view = shelf.dynamicTypeSize(size).fixedSize(horizontal: false, vertical: true)
                    return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 1200)).height
                }
                XCTAssertEqual(height(lineup), height(recent), accuracy: 0.5, "\(width) / \(size)")
            }
        }
    }

    func testHomeStripKeepsSelectedWidthAtSmallTextSizesAndGrowsForLargeText() {
        let film = makeForYouItem(id: "1", title: "鸟人")
        for density in HomeDensity.allCases {
            // A square card exposes the width inside the horizontal scroll view as its height.
            func width(_ size: DynamicTypeSize) -> CGFloat {
                let strip = HomeFilmStrip(items: [film], density: density) { _ in
                    Color.clear.aspectRatio(1, contentMode: .fit)
                }.dynamicTypeSize(size).fixedSize(horizontal: false, vertical: true)
                return UIHostingController(rootView: strip)
                    .sizeThatFits(in: CGSize(width: 402, height: 1000)).height
            }
            XCTAssertEqual(width(.xSmall), density.width, accuracy: 0.5)
            XCTAssertEqual(width(.large), density.width, accuracy: 0.5)
            XCTAssertGreaterThan(width(.xLarge), density.width)
            XCTAssertLessThanOrEqual(width(.accessibility5), 220)
        }
    }

    func testHomeStripHeightDoesNotDependOnWhichFilmComesFirst() throws {
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://example.invalid")))
        let short = ForYouItem(key: "1", local: true, itemID: "1", tmdbID: "", title: "鸟人")
        let long = makeForYouItem(id: "2", title: "Rise of the Planet of the Apes",
                                  rating: .init(source: "imdb", label: "IMDb", displayText: "7.6"))
        for density in HomeDensity.allCases {
            func height(_ films: [ForYouItem], _ size: DynamicTypeSize) -> CGFloat {
                let strip = HomeFilmStrip(items: films, density: density) { film in
                    FilmPosterButton(title: film.headline, year: film.posterFacts, image: nil,
                                     api: api, baseURL: nil, layout: .strip) {}
                }.dynamicTypeSize(size).fixedSize(horizontal: false, vertical: true)
                return UIHostingController(rootView: strip)
                    .sizeThatFits(in: CGSize(width: 402, height: 1000)).height
            }
            for size in [DynamicTypeSize.xSmall, .large, .accessibility2] {
                XCTAssertEqual(height([short, long], size), height([long, short], size), accuracy: 0.5)
            }
            XCTAssertGreaterThan(height([short, long], .accessibility2), height([short], .accessibility2))
        }
    }

    func testLocalOnlyMetadataKeepsLibraryRatingWithoutInventingTMDBLink() throws {
        let local = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"library:m","title":"Local","type":"MOV","item_id":"m","media_server":"jellyfin"}"#.utf8))
        let scores = FilmDetailScores(film: local, home: nil, vote: nil, douban: nil, external: [], libraryRating: 8.2)
        XCTAssertEqual(scores.primary.map(\.displayText), ["8.2"])
        XCTAssertEqual(scores.primary.first?.source, "library")
        XCTAssertNil(scores.primary.first?.url)
    }

    func testCreditsAndProfileFrameTheSameSquareAndHandleMissingBounds() {
        let box = StillResponse(Data(), header: "[0.125,0.5,0.875,0.875]").region
        for edge: CGFloat in [58, 80] {
            let size = CGSize(width: edge, height: edge)
            let crop = StillLayout(size: size, ratio: 0.5, mode: .portrait, region: box).frame
            XCTAssertEqual(crop.width / crop.height, 0.5, accuracy: 0.0001)
            XCTAssertEqual(crop.minX + crop.width * 0.125, 0, accuracy: 0.001)
            XCTAssertEqual(crop.minY + crop.height * 0.5, 0, accuracy: 0.001)
            XCTAssertEqual(crop.minY + crop.height * 0.875, edge, accuracy: 0.001)
        }
        let size = CGSize(width: 60, height: 60)
        for header in ["", "[0,0,1,1]", "[0.3,0.2,0.4,0.25]"] {
            let region = StillResponse(Data(), header: header).region
            let frame = StillLayout(size: size, ratio: 0.5, mode: .portrait, region: region).frame
            XCTAssertEqual(frame, CGRect(x: 0, y: -24, width: 60, height: 120))
        }
    }

    func testSmartFramingFitsGroupsAndRespondsToDifferentViewports() throws {
        let raw = StillResponse(Data(), header: "[0.12,0.05,0.73,0.83]")
        let box = try XCTUnwrap(raw.region)
        let aspect: CGFloat = 780.0 / 439
        for (mode, size) in [(StillMode.ticket, CGSize(width: 260, height: 100)),
                             (.lineup, CGSize(width: 698, height: 112)),
                             (.cover, CGSize(width: 320, height: 220))] {
            let crop = StillLayout(size: size, ratio: aspect, mode: mode, region: box).frame
            XCTAssertEqual(crop.width / crop.height, aspect, accuracy: 0.0001)
            XCTAssertGreaterThanOrEqual(crop.minX + crop.width * box.minX, -0.001)
            XCTAssertGreaterThanOrEqual(crop.minY + crop.height * box.minY, -0.001)
            XCTAssertLessThanOrEqual(crop.minX + crop.width * box.maxX, size.width + 0.001)
            XCTAssertLessThanOrEqual(crop.minY + crop.height * box.maxY, size.height + 0.001)
        }
        let ticket = CGSize(width: 260, height: 100)
        let close = StillLayout(size: ticket, ratio: aspect, mode: .ticket,
                                region: CGRect(x: 0.5, y: 0.1, width: 0.2, height: 0.35))
        let group = StillLayout(size: ticket, ratio: aspect, mode: .ticket, region: box)
        XCTAssertLessThan(group.frame.width, close.frame.width)
        XCTAssertLessThan(close.frame.minY.magnitude, group.frame.minY.magnitude)
        for bad in ["", "null", "[0,1]", "[1,0,0,1]", "[0,-1,1,2]", "[0,0,0,0]"] {
            XCTAssertNil(StillResponse(Data(), header: bad).region)
        }
    }

    func testTicketSeatsMatchTheThreeDrawPositionsAndKeepTheSameFaceProportion() {
        XCTAssertEqual(CinemaSeat.allCases.map(\.number), ["08", "09", "10"])
        XCTAssertEqual(CinemaSeat.allCases.map(\.index), [0, 1, 2])
        XCTAssertEqual(CinemaTicket.imageRatio, 2.6)
        for width: CGFloat in [280, 362, 500] {
            let photoHeight = width * CinemaTicket.faceFraction / 2.6
            XCTAssertEqual(CinemaTicket.minimumHeight(width: width) - photoHeight, width * 0.35, accuracy: 0.01)
        }
    }

    func testTicketUsesLibraryIdentityForWatchLaterAndOmitsMissingMetadata() {
        func film(local: Bool = true, server: String = "Jellyfin", id: String = "library") -> ForYouItem {
            ForYouItem(key: "MOV:77", local: local, itemID: id, tmdbID: "77", title: "Memento",
                       year: "2000", genres: ["悬疑", "剧情"], runtimeMinutes: 113, mediaServer: server)
        }
        XCTAssertEqual(WatchTarget(movie: film())?.id, "library")
        XCTAssertEqual(WatchTarget(movie: film())?.type, "MOV")
        XCTAssertNil(WatchTarget(movie: film(local: false)))
        XCTAssertNil(WatchTarget(movie: film(server: "plex")))
        XCTAssertNil(WatchTarget(movie: film(id: "")))
        XCTAssertEqual(film().ticketFacts, "2000 · 113 分钟 · 悬疑")
        let sparse = ForYouItem(key: "local", local: true, itemID: "abc", tmdbID: "", title: "本地影片")
        XCTAssertTrue(sparse.ticketFacts.isEmpty)
    }

    func testLineupGradientFollowsTheFramedEdgeAcrossSizes() {
        let scenes: [(String?, Bool, Bool)] = [
            ("[0.32692,0.14517,0.64692,0.67956]", false, false),
            ("[0.02319,0.05839,0.97244,0.95409]", true, false),
            ("[0,0,1,0.7292]", true, true),
            (nil, false, false)
        ]
        let sizes: [(CGFloat, CGFloat)] = [(320, 94), (402, 94), (402, 186), (834, 94), (960, 194), (1472, 228)]
        for (header, tight, full) in scenes {
            let region = StillResponse(Data(), header: header).region
            let bounds = region ?? CGRect(x: 0.15, y: 0.06, width: 0.7, height: 0.86)
            for (width, height) in sizes {
                let layout = LineupLayout(size: CGSize(width: width, height: height), ratio: 16/9, region: region)
                let frame = layout.frame
                XCTAssertEqual(layout.tight, tight)
                XCTAssertEqual(layout.full, full)
                XCTAssertEqual(frame.width / frame.height, 16/9, accuracy: 0.001)
                XCTAssertGreaterThanOrEqual(frame.maxX, width - 0.001)
                XCTAssertGreaterThanOrEqual(frame.minX + bounds.minX * frame.width, width * 0.47 - 0.001)
                XCTAssertLessThanOrEqual(frame.minX + bounds.maxX * frame.width, width + 0.001)
                XCTAssertGreaterThanOrEqual(frame.minY + bounds.minY * frame.height, -0.001)
                XCTAssertLessThanOrEqual(frame.minY + bounds.maxY * frame.height, height + 0.001)
                if frame.height < height - 0.5 { XCTAssertGreaterThan(layout.fade.top + layout.fade.bottom, 0) }
            }
        }
    }

    func testLineupPreviewStaysOnFirstFiveAndFullListUsesStableSelection() {
        let films = (1...10).map { makeForYouItem(id: String($0), title: "电影 \($0)") }
        let preview = LineupSelection(items: films, selection: films[3].key, full: false)
        XCTAssertEqual(preview.visible, films.prefix(5))
        XCTAssertEqual(preview.current, films[3])
        let full = LineupSelection(items: films, selection: preview.current?.key, full: true)
        XCTAssertEqual(Array(full.visible), films)
        XCTAssertEqual(full.current, films[3])
        XCTAssertEqual(LineupSelection(items: films, selection: films[9].key, full: false).current, films.first)
        let shorter = LineupSelection(items: Array(films.dropFirst()), selection: films[9].key, full: true)
        XCTAssertEqual(shorter.current, films[9])
        XCTAssertEqual(LineupSelection(items: Array(films.prefix(3)), selection: films[9].key, full: true).current, films.first)
        XCTAssertNil(LineupSelection(items: [], selection: nil, full: true).current)
    }

    func testSectionListsPreserveOrderAndOpenTheSelectedFestivalFilm() throws {
        let films = (1...12).map { index in
            ForYouItem(key: "local:\(index)", local: true, itemID: "\(index)", tmdbID: "\(index)",
                       title: "Film \(index)", genres: ["Drama"])
        }
        let resume = HomeSectionFilms.Source.continueWatching(films)
        XCTAssertEqual(Array(resume.lineup(selection: nil).visible), films)
        XCTAssertEqual(resume.lineup(selection: films[11].key).current, films[11])

        let section = ForYouSection(id: "recent", title: "", subtitle: nil, items: films)
        let festival = try XCTUnwrap(WeeklyFestival(sections: [section], available: Set(films.map(\.key))))
        let last = try XCTUnwrap(festival.films.last)
        let program = HomeSectionFilms.Source.festival(festival, start: last.key)
        XCTAssertEqual(Array(program.lineup(selection: nil).visible), festival.films)
        XCTAssertEqual(program.lineup(selection: nil).current, last)
        XCTAssertEqual(program.lineup(selection: festival.films[1].key).current, festival.films[1])
    }

    func testExploreAndLibraryRowsMatchAtPhoneAndTabletWidths() throws {
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://example.invalid")))
        let artwork = LineupArtwork()
        let film = makeForYouItem(id: "1", title: "North by Northwest", genres: ["Adventure"], runtimeMinutes: 136)
        let show = HomePosterItem(id: "2", title: "A long title that wraps onto a second line",
                                  type: "TV", year: "2026", voteText: "8.2", rssID: "42")

        func measure(_ item: LineupPreviewRow.Item, active: Bool, width: CGFloat, type: DynamicTypeSize) -> CGSize {
            let row = LineupPreviewRow(item: item, number: 101, active: active, api: api, baseURL: nil,
                                       artwork: artwork, expand: {}, open: {})
                .dynamicTypeSize(type)
            return UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: width, height: 1000))
        }

        for width: CGFloat in [320, 402, 834] {
            for active in [false, true] {
                for type in [DynamicTypeSize.large, .accessibility2] {
                    let library = measure(.library(film), active: active, width: width, type: type)
                    let explore = measure(.explore(show, source: "tmdb"), active: active, width: width, type: type)
                    XCTAssertEqual(explore, library)
                    XCTAssertEqual(explore.width, width, accuracy: 0.5)
                    let height: CGFloat = active ? 94 : 66
                    if type.isAccessibilitySize {
                        XCTAssertGreaterThan(explore.height, height)
                    } else {
                        XCTAssertEqual(explore.height, height, accuracy: 0.5)
                    }
                }
            }
        }
    }

    func testOldActivityBackdropUsesDisplayPixelsAndKeepsTheSameFile() throws {
        let base = try XCTUnwrap(URL(string: "https://server.invalid:8443"))
        func art(_ width: String) throws -> URL {
            try XCTUnwrap(HomeImageURLResolver.resolvedURL(
                path: "https://image.tmdb.org/t/p/\(width)/sXfN4ir91SfTeoWidIukQWane43.jpg", baseURL: base))
        }
        let old = try art("w500")
        XCTAssertEqual(BackdropSize.sources(old, pixels: 500), [old])
        XCTAssertEqual(BackdropSize.sources(old, pixels: 780), [try art("w780"), old])
        let phone = BackdropSize.pixels(CGSize(width: 390, height: 220), scale: 3)
        XCTAssertEqual(BackdropSize.sources(old, pixels: phone), [try art("w1280"), old])
        let tablet = BackdropSize.pixels(CGSize(width: 791, height: 352), scale: 2)
        XCTAssertEqual(BackdropSize.sources(old, pixels: tablet), [try art("original"), old])
        let preview = LineupArtwork.previewURL(try art("original"))
        XCTAssertEqual(BackdropSize.sources(preview, pixels: 780), [preview])
        XCTAssertEqual(BackdropSize.sources(preview, pixels: 1280), [try art("w1280"), preview])
        XCTAssertEqual(BackdropSize.pixels(CGSize(width: 791, height: 352), scale: 2, mode: .detail), 1280)
        XCTAssertEqual(BackdropSize.pixels(CGSize(width: 180, height: 180), scale: 3, mode: .portrait), 0)
        for path in ["/mediaserver/image?item_id=x&image_type=Primary&tag=A",
                     "/mediaserver/image?item_id=x&image_type=Logo&tag=A",
                     "/mediaserver/image?item_id=x&image_type=Backdrop&signature=123",
                     "https://image.tmdb.org/t/p/w500/file.jpg?signed=1",
                     "https://image.tmdb.org/t/p/w500_and_h200_face/file.jpg",
                     "https://other.invalid/t/p/w500/file.jpg", "https://image.tmdb.org/t/p/original/file.jpg"] {
            let url = try XCTUnwrap(HomeImageURLResolver.resolvedURL(path: path, baseURL: base))
            XCTAssertEqual(BackdropSize.sources(url, pixels: 3840), [url])
        }
    }

    func testLargeStillRetriesTheSavedURLAfterAnInvalidHDResponse() async throws {
        actor Source: AuthenticatedImageAPI {
            let bytes: Data
            private(set) var requests: [URL] = []
            init(_ bytes: Data) { self.bytes = bytes }
            func fetchAuthenticatedImage(from url: URL) async throws -> Data {
                requests.append(url)
                return requests.count == 1 ? Data() : bytes
            }
        }
        let url = try XCTUnwrap(HomeImageURLResolver.resolvedURL(
            path: "https://image.tmdb.org/t/p/w500/film.jpg", baseURL: URL(string: "https://server.invalid")))
        let api = Source(UIGraphicsImageRenderer(size: CGSize(width: 32, height: 18)).pngData { _ in })
        let loaded = await LineupArtwork().backdrop(url, poster: nil, scale: 2, api: api, pixels: 1920)
        let requests = await api.requests
        XCTAssertNotNil(loaded)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last, url)
        XCTAssertTrue(requests.first?.absoluteString.contains("original/film.jpg") == true)
    }

    func testLineupArtworkNeverUsesPortraitAsSceneAndReusesDecodedBackdrop() async throws {
        actor Images: AuthenticatedImageAPI {
            private(set) var requests: [URL] = []
            let bytes: [URL: Data]
            init(_ bytes: [URL: Data]) { self.bytes = bytes }
            func fetchAuthenticatedImage(from url: URL) async throws -> Data {
                requests.append(url)
                return bytes[url] ?? Data()
            }
        }
        let poster = try XCTUnwrap(URL(string: "https://example.com/poster"))
        let scene = try XCTUnwrap(URL(string: "https://example.com/scene"))
        let api = Images([
            poster: UIGraphicsImageRenderer(size: CGSize(width: 10, height: 15)).pngData { _ in },
            scene: UIGraphicsImageRenderer(size: CGSize(width: 24, height: 10)).pngData { _ in }
        ])
        let artwork = LineupArtwork()
        let missing = await artwork.backdrop(poster, poster: poster, scale: 2, api: api)
        let wrongAspect = await artwork.backdrop(poster, poster: nil, scale: 2, api: api)
        XCTAssertNil(missing)
        XCTAssertNil(wrongAspect)
        let first = await artwork.backdrop(scene, poster: poster, scale: 2, api: api)
        let cached = await artwork.backdrop(scene, poster: poster, scale: 2, api: api)
        XCTAssertNotNil(first)
        XCTAssertTrue(first === cached)
        let requests = await api.requests
        XCTAssertEqual(requests, [poster, scene])
    }

    func testCinemaLineupKeepsSourceOrderAndTitlesThroughHideAndUndo() async throws {
        let api = ForYouAPISpy()
        api.response = makeForYouResponse()
        let store = ForYouStore(api: api)
        await store.loadIfNeeded()
        XCTAssertEqual(store.lineupTitle, "馆内精选")
        XCTAssertEqual(store.lineup.map(\.title), ["大红灯笼高高挂", "霸王别姬"])
        let last = try XCTUnwrap(store.lineup.last)
        store.select(last)
        await store.hideCurrent()
        XCTAssertEqual(store.lineup.map(\.title), ["大红灯笼高高挂"])
        XCTAssertFalse(store.localPicks.contains(last))
        await store.undoLastFeedback()
        XCTAssertEqual(store.lineup.last, last)
        XCTAssertEqual(store.localPicks.count, 2)
    }

    func testWeeklyFestivalMatchesWebWeekAndRollsOverOnLocalMonday() throws {
        let films = [2015, 1959, 2022, 2022, 1973, 2025].enumerated().map { index, year in
            ForYouItem(key: "local:\(index + 1)", local: true, itemID: "\(index + 1)", tmdbID: "\(index + 1)",
                       title: "Film \(index)", year: String(year), genres: [" Comedy ", "Drama"],
                       imagePath: index == 2 ? nil : "/poster/\(index)")
        }
        let section = ForYouSection(id: "recent", title: "", subtitle: nil, items: films)
        func festival(_ date: String) throws -> WeeklyFestival {
            let time = try XCTUnwrap(ISO8601DateFormatter().date(from: date))
            let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
            return try XCTUnwrap(WeeklyFestival(sections: [section], available: Set(films.map(\.key)),
                                                date: time, timeZone: zone))
        }
        let first = try festival("2026-12-20T15:59:59Z")
        XCTAssertEqual(first.genre, "Comedy")
        XCTAssertEqual(first.label, "喜剧")
        XCTAssertEqual(first.films.map(\.itemID), ["3", "4", "5", "6", "1", "2"])
        XCTAssertEqual(first.index(for: nil), 2)
        XCTAssertEqual(first.initialPosters.map(\.itemID), ["4", "5", "6"])
        XCTAssertEqual(first.index(for: "local:3"), 0)
        XCTAssertEqual(first.index(for: "unavailable"), 2)
        let next = try festival("2026-12-20T16:00:00Z")
        XCTAssertEqual(next.genre, "Drama")
        XCTAssertEqual(next.index(for: "local:3"), 5)
        XCTAssertEqual(next.films.map(\.itemID), ["4", "5", "6", "1", "2", "3"])
    }

    func testWeeklyFestivalRequiresDistinctUnwatchedLibraryFilmsAndFollowsFeedback() async throws {
        func film(_ id: String, tmdb: String = "", progress: Double = 0, local: Bool = true) -> ForYouItem {
            ForYouItem(key: id, local: local, itemID: id, tmdbID: tmdb, title: id, genres: ["Comedy"],
                       progressPercent: progress)
        }
        func section(_ id: String, _ items: [ForYouItem]) -> ForYouSection {
            ForYouSection(id: id, title: id, subtitle: nil, items: items)
        }
        let series = try JSONDecoder().decode(ForYouItem.self, from: Data(
            #"{"key":"tv","type":"TV","local":true,"item_id":"tv","genres":["Comedy"]}"#.utf8))
        let candidates = [film("a", tmdb: "7"), film("copy", tmdb: "7"), film("b"), series,
                          film("watching", progress: 32), film("remote", local: false)]
        let others = [section("continue", [film("playing")]), section("trending", [film("ranked")]),
                      section("saved", [film("saved")])]
        let sections = [section("recent", candidates)] + others
        XCTAssertNil(WeeklyFestival(sections: sections, available: Set(sections.flatMap(\.items).map(\.key))))
        let api = ForYouAPISpy()
        api.response = ForYouResponse(code: 0, success: true, message: nil,
            data: ForYouPayload(personalized: true, sections: sections + [section("high_rated", [film("c")])]))
        let store = ForYouStore(api: api)
        await store.loadIfNeeded()
        let original = try XCTUnwrap(store.festival)
        XCTAssertEqual(Set(original.films.map(\.key)), ["copy", "b", "c"])
        XCTAssertEqual(original.initialPosters.count, 3)
        XCTAssertEqual(original.index(for: nil), 1)
        store.select(film("c"))
        await store.hideCurrent()
        XCTAssertNil(store.festival)
        await store.undoLastFeedback()
        XCTAssertEqual(store.festival?.films, original.films)
        XCTAssertEqual(api.fetchLimits, [20])
    }

    func testFestivalKeepsThreeConsecutivePostersAtEveryPosition() {
        for count in [3, 4, 5, 6, 20] {
            for focus in 0..<count {
                let slots = (0..<count).map { FestivalPosterPosition(index: $0, position: CGFloat(focus), count: count) }
                let center = max(1, min(focus, count - 2))
                XCTAssertEqual(slots.indices.filter { slots[$0].opacity > 0 }, [center - 1, center, center + 1])
                XCTAssertLessThanOrEqual(slots[center - 1].x, -0.96)
                XCTAssertGreaterThanOrEqual(slots[center + 1].x, 0.96)
                XCTAssertEqual(slots[focus].depth, 0)
                XCTAssertEqual(slots[focus].tilt, 0)
                if focus == center { XCTAssertEqual(slots[focus].x, 0) }
            }
        }
        XCTAssertEqual(FestivalPosterPosition(index: 0, position: 1.5, count: 6).opacity, 0.5)
        XCTAssertEqual(FestivalPosterPosition(index: 3, position: 1.5, count: 6).opacity, 0.5)
        XCTAssertEqual(FestivalPosterPosition(index: 1, position: 1.5, count: 6).x, -0.5)
    }

    func testFestivalPosterGroupUsesTheRightSideWithoutClipping() {
        let wide = FestivalPosterLayout(cardWidth: 1292)
        XCTAssertEqual(wide.width, 112)
        XCTAssertEqual(wide.center, 1292 * 0.83, accuracy: 0.01)
        XCTAssertGreaterThan(wide.spacing, wide.width)
        for width: CGFloat in [284, 310, 311, 357, 440, 441, 512, 530, 610, 611, 798, 988, 1292] {
            let layout = FestivalPosterLayout(cardWidth: width)
            let extent = layout.spacing + layout.width * 0.53
            let textEnd = width * (width >= 530 ? 0.535 : 0.495)
            XCTAssertGreaterThan(layout.center - extent, textEnd)
            XCTAssertLessThanOrEqual(layout.center + extent, width - 8 + 0.01)
        }
    }

    func testFestivalAndRelatedPostersFitNarrowAndSplitLayoutsWithoutArtwork() throws {
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://example.invalid")))
        let films = (1...6).map { index in
            ForYouItem(key: "\(index)", local: true, itemID: "\(index)", tmdbID: "\(index)",
                       title: "A long title for film \(index)", genres: ["Science Fiction"])
        }
        let section = ForYouSection(id: "recent", title: "", subtitle: nil, items: films)
        let program = try XCTUnwrap(WeeklyFestival(sections: [section], available: Set(films.map(\.key))))
        XCTAssertEqual(program.label, "科幻")
        for width: CGFloat in [320, 393, 548, 834] {
            let shelf = FestivalShelf(festival: program, api: api, baseURL: nil, artwork: LineupArtwork(),
                                      openAll: { _ in }, show: { _ in })
            for size in [DynamicTypeSize.large, .accessibility2] {
                let measured = UIHostingController(rootView: shelf.dynamicTypeSize(size))
                    .sizeThatFits(in: CGSize(width: width, height: 1600))
                XCTAssertEqual(measured.width, width, accuracy: 0.5)
                if size == .large {
                    XCTAssertGreaterThanOrEqual(measured.height, 180)
                    XCTAssertLessThanOrEqual(measured.height, 200)
                }
            }
            let tileWidth = (width - 60) / 3
            let tile = FilmPosterButton(title: "Full Metal Jacket", year: "1987", image: nil, api: api, baseURL: nil) {}
            let size = UIHostingController(rootView: tile).sizeThatFits(in: CGSize(width: tileWidth, height: 1000))
            XCTAssertEqual(size.width, tileWidth, accuracy: 0.5)
            XCTAssertGreaterThan(size.height, tileWidth * 1.5)
        }
    }

    func testDiscoveryReasonDoesNotChangeMovieDetails() throws {
        func film(reason: String) throws -> ForYouItem {
            let data = try JSONEncoder().encode([
                "key": "local:15", "tmdbid": "15", "title": "Citizen Kane",
                "overview": "A newspaper magnate’s story.", "reason": reason
            ])
            return try JSONDecoder().decode(ForYouItem.self, from: data)
        }
        let recent = try film(reason: "最近入库")
        let topRated = try film(reason: "高分电影")
        XCTAssertEqual(recent.reason, "最近入库")
        XCTAssertEqual(topRated.reason, "高分电影")
        let detail = try XCTUnwrap(recent.mediaDetailItem)
        XCTAssertEqual(detail.overview, recent.overview)
        XCTAssertEqual(detail, topRated.mediaDetailItem)
    }

    func testContinueWatchingKeepsPlaybackOnTheDetailCard() throws {
        let link = try XCTUnwrap(URL(string: "https://media.example.com/web/#/details?id=42"))
        let item = ForYouItem(key: "local:42", local: true, itemID: "42", tmdbID: "329",
                              title: "Jurassic Park", displayTitle: "侏罗纪公园", backdropPath: "/scene",
                              mediaServer: "jellyfin", mediaServerURL: link, progressPercent: 32)
        let card = item.resumeDetailItem
        XCTAssertTrue(card.merged(with: HomeMediaDetail(tmdbID: "329")).inProgress)
        XCTAssertEqual(card.title, "侏罗纪公园")
        XCTAssertEqual(card.backdropPath, "/scene")
        let film = CompanionFilm(home: card.merged(with: HomeMediaDetail(tmdbID: "329")))
        XCTAssertEqual(film.catalogID, "329")
        XCTAssertEqual(film.item_id, "42")
        XCTAssertEqual(film.media_server_url, link.absoluteString)
    }

    func testContinueWatchingOpensSeriesWithTheirLibraryIdentity() {
        let series = ForYouItem(key: "local:tv", local: true, itemID: "tv", tmdbID: "12",
                                title: "Series", isTV: true, progressPercent: 25)
        let detail = series.resumeDetailItem
        XCTAssertEqual(detail.id, "TV-12")
        XCTAssertTrue(CompanionFilm(home: detail).isTV)
        XCTAssertEqual(detail.libraryItemID, "tv")
        XCTAssertTrue(detail.inProgress)
    }

    func testContinueWatchingAlwaysProvidesDetailsWithoutACatalogMatch() {
        let item = ForYouItem(key: "local:5", local: true, itemID: "5", tmdbID: "", title: "本地影片",
                              mediaServer: "jellyfin", mediaServerURL: URL(string: "https://media.example.com/play/5"))
        let card = item.resumeDetailItem
        XCTAssertFalse(card.inProgress)
        XCTAssertEqual(card.id, "local:5")
        let film = CompanionFilm(home: card)
        XCTAssertNil(film.catalogID)
        XCTAssertEqual(film.title, "本地影片")
        XCTAssertEqual(film.item_id, "5")
        XCTAssertEqual(film.media_server_url, item.playbackLink?.absoluteString)
    }

    func testCinemaTitleArtworkAndLinksSupportOldAndNewServers() throws {
        let data = Data(#"{"key":"k","title":"Arrival","display_title":"降临","media_server":"jellyfin","local":true,"item_id":"42","media_server_url":"javascript:void(0)"}"#.utf8)
        let film = try JSONDecoder().decode(ForYouItem.self, from: data)
        XCTAssertEqual(film.headline, "降临")
        XCTAssertEqual(film.secondTitle, "Arrival")
        XCTAssertEqual(film.heroPath, "/mediaserver/image?item_id=42&image_type=Backdrop")
        XCTAssertNil(film.playbackLink)
        XCTAssertNil(CompanionFilm(home: film.resumeDetailItem).media_server_url)
        let old = makeForYouItem(id: "7", title: "Arrival")
        XCTAssertEqual(old.headline, "Arrival")
        XCTAssertNil(old.secondTitle)
    }

    func testSubscriptionsFallbackToServerArtworkAndEpisodeTotal() throws {
        let data = Data(#"{"id":"7","name":"Show","total":10,"lack":3,"image":"/poster.jpg"}"#.utf8)
        let subscription = try JSONDecoder().decode(SubscriptionItem.self, from: data)
        XCTAssertEqual(subscription.posterPath, "/poster.jpg")
        XCTAssertEqual(subscription.totalEpisodes, 10)
        XCTAssertEqual(subscription.missingEpisodes, 3)
    }

    func testPendingFileDecodesDisplayModeAndKeepsOriginalPath() throws {
        let data = Data(#"{"code":0,"data":{"items":[{"id":5,"path":"/in/a.mkv","to":"/movies","sync_mode":"硬链接"}]}}"#.utf8)
        let response = try JSONDecoder().decode(ReviewResponse.self, from: data)
        let file = try XCTUnwrap(response.data?.items.first)
        XCTAssertEqual(file.filename, "a.mkv")
        XCTAssertEqual(file.syncMode, "硬链接")
        XCTAssertEqual(file.path, "/in/a.mkv")
    }

    func testForYouDeckBuilderKeepsUniqueLocalNonContinueCards() {
        let duplicate = makeForYouItem(id: "movie-1", title: "馆内电影")
        let sections = [
            ForYouSection(
                id: "continue",
                title: "继续观看",
                subtitle: nil,
                items: [makeForYouItem(id: "continue-1", title: "未看完")]
            ),
            ForYouSection(
                id: "top_picks",
                title: "馆内精选",
                subtitle: nil,
                items: [
                    duplicate,
                    ForYouItem(
                        key: "tmdb:2",
                        local: false,
                        itemID: "",
                        tmdbID: "2",
                        title: "未入库热门"
                    )
                ]
            ),
            ForYouSection(
                id: "high_rated",
                title: "高分未看",
                subtitle: nil,
                items: [
                    duplicate,
                    makeForYouItem(id: "movie-3", title: "另一部电影")
                ]
            )
        ]
        let date = Date(timeIntervalSince1970: 1_775_000_000)

        let first = ForYouDeckBuilder.cards(from: sections, date: date)
        let second = ForYouDeckBuilder.cards(from: sections, date: date)

        XCTAssertEqual(first, second)
        XCTAssertEqual(Set(first.map(\.item.key)), ["local:movie-1", "local:movie-3"])
        XCTAssertFalse(first.contains { $0.sectionID == "continue" })
        XCTAssertTrue(first.allSatisfy(\.item.local))
    }

    func testForYouStoreSelectsHidesAndRestoresACard() async throws {
        let api = ForYouAPISpy()
        api.response = makeForYouResponse()
        let store = ForYouStore(api: api)

        await store.loadIfNeeded()

        XCTAssertEqual(api.fetchLimits, [20])
        XCTAssertEqual(store.cards.count, 2)
        let firstCard = try XCTUnwrap(store.currentCard)

        store.select(store.cards[1].item)

        XCTAssertNotEqual(store.currentCard?.id, firstCard.id)

        let hiddenCard = try XCTUnwrap(store.currentCard)
        await store.hideCurrent()

        XCTAssertEqual(api.hiddenItemKeys, [hiddenCard.item.key])
        XCTAssertEqual(api.hiddenSections, [hiddenCard.sectionID])
        XCTAssertEqual(store.cards.count, 1)
        XCTAssertTrue(store.canUndoFeedback)

        await store.undoLastFeedback()

        XCTAssertEqual(api.undoTokens, ["undo-token"])
        XCTAssertEqual(store.cards.count, 2)
        XCTAssertEqual(store.currentCard, hiddenCard)
        XCTAssertFalse(store.canUndoFeedback)
    }

    func testForYouDrawBuilderPrioritizesTonightPreferences() {
        let cards = [
            ForYouDeckCard(
                item: makeForYouItem(
                    id: "comedy-short",
                    title: "轻松喜剧",
                    genres: ["Comedy"],
                    runtimeMinutes: 96
                ),
                sectionID: "top_picks",
                sectionTitle: "馆内精选"
            ),
            ForYouDeckCard(
                item: makeForYouItem(
                    id: "comedy-standard",
                    title: "标准喜剧",
                    genres: ["Comedy"],
                    runtimeMinutes: 118
                ),
                sectionID: "top_picks",
                sectionTitle: "馆内精选"
            ),
            ForYouDeckCard(
                item: makeForYouItem(
                    id: "comedy-long",
                    title: "喜剧长片",
                    genres: ["Comedy"],
                    runtimeMinutes: 150
                ),
                sectionID: "top_picks",
                sectionTitle: "馆内精选"
            ),
            ForYouDeckCard(
                item: makeForYouItem(
                    id: "drama",
                    title: "疤面煞星",
                    genres: ["Drama", "Crime"],
                    runtimeMinutes: 170
                ),
                sectionID: "top_picks",
                sectionTitle: "馆内精选"
            )
        ]
        let preferences = ForYouDrawPreferences(
            duration: .short,
            genre: .comedy,
            mood: .relax
        )

        let hand = ForYouDrawBuilder.draw(
            from: cards,
            preferences: preferences,
            seed: 42
        )

        XCTAssertEqual(hand.count, 3)
        XCTAssertEqual(hand.first?.item.itemID, "comedy-short")
        XCTAssertTrue(
            hand.allSatisfy {
                $0.item.genres.contains("Comedy")
            }
        )
        XCTAssertFalse(hand.map(\.item.itemID).contains("drama"))
        XCTAssertEqual(Set(hand.map(\.id)).count, 3)
    }

    func testScreeningShufflePrefersFreshFilmsAndDoesNotRelaxGenre() {
        let cards = (1...7).map { id in
            ForYouDeckCard(
                item: makeForYouItem(id: "movie-\(id)", title: "Film \(id)",
                                     genres: [id == 7 ? "Comedy" : "Drama"], runtimeMinutes: id <= 3 ? 90 : 120),
                sectionID: "top_picks", sectionTitle: "馆内精选")
        }
        let preferences = ForYouDrawPreferences(duration: .short, genre: .drama)
        let first = ForYouDrawBuilder.draw(from: cards, preferences: preferences, seed: 42)
        let seen = Set(first.map { $0.item.key })
        let next = ForYouDrawBuilder.draw(from: cards, preferences: preferences, seed: 42, avoiding: seen)
        XCTAssertEqual(Set(next.map { $0.item.key }), ["local:movie-4", "local:movie-5", "local:movie-6"])
        let small = ForYouDrawBuilder.draw(from: Array(cards.prefix(4)), preferences: preferences,
                                           seed: 42, count: 4, avoiding: seen)
        XCTAssertEqual(small.first?.item.key, "local:movie-4")
        XCTAssertEqual(Set(small.map(\.id)).count, 4)
    }

    func testForYouDrawBuilderDoesNotFillAcrossSelectedGenre() {
        let cards = [
            ForYouDeckCard(
                item: makeForYouItem(
                    id: "comedy",
                    title: "唯一喜剧",
                    genres: ["Comedy"],
                    runtimeMinutes: 96
                ),
                sectionID: "top_picks",
                sectionTitle: "馆内精选"
            ),
            ForYouDeckCard(
                item: makeForYouItem(
                    id: "crime",
                    title: "犯罪剧情",
                    genres: ["Drama", "Crime"],
                    runtimeMinutes: 170
                ),
                sectionID: "top_picks",
                sectionTitle: "馆内精选"
            )
        ]

        let hand = ForYouDrawBuilder.draw(
            from: cards,
            preferences: ForYouDrawPreferences(genre: .comedy),
            seed: 42
        )

        XCTAssertEqual(hand.map(\.item.itemID), ["comedy"])
    }

    func testForYouStoreAddsCurrentCardToContinueWatching() async throws {
        let api = ForYouAPISpy()
        api.response = makeForYouResponse()
        let store = ForYouStore(api: api)

        await store.loadIfNeeded()
        let item = try XCTUnwrap(store.currentCard?.item)
        XCTAssertFalse(store.isInContinueWatching(item))

        await store.addCurrentToContinueWatching()

        XCTAssertEqual(api.continueItemIDs, [item.itemID])
        XCTAssertTrue(store.isInContinueWatching(item))
    }

    func testFeaturedHeroKeepsFixedLoadingHeight() {
        XCTAssertEqual(HomeFeaturedHeroLayout.height, 330)
    }

    func testFeaturedStoreRestoresOffsetAndPersistsNextMovie() async {
        let api = HomeFeaturedAPISpy()
        api.responses = [
            makeFeaturedResponse(index: 2, total: 4, title: "大红灯笼高高挂"),
            makeFeaturedResponse(index: 3, total: 4, title: "霸王别姬")
        ]
        let storage = InMemoryHomeFeaturedPositionStorage(offset: 2)
        let store = HomeFeaturedStore(api: api, positionStorage: storage)

        XCTAssertTrue(store.isLoading)

        await store.loadIfNeeded()

        XCTAssertEqual(api.offsets, [2])
        XCTAssertEqual(store.movie?.title, "大红灯笼高高挂")
        XCTAssertEqual(store.index, 2)
        XCTAssertEqual(storage.offset, 2)
        XCTAssertTrue(store.canLoadNext)

        await store.loadNext()

        XCTAssertEqual(api.offsets, [2, 3])
        XCTAssertEqual(store.movie?.title, "霸王别姬")
        XCTAssertEqual(store.index, 3)
        XCTAssertEqual(storage.offset, 3)
        XCTAssertFalse(store.isLoading)
        XCTAssertFalse(store.isSwitching)
    }

    func testFeaturedStoreLoadsInitialMovieOnlyOnce() async {
        let api = HomeFeaturedAPISpy()
        api.responses = [
            makeFeaturedResponse(index: 0, total: 2, title: "The Straight Story")
        ]
        let store = HomeFeaturedStore(
            api: api,
            positionStorage: InMemoryHomeFeaturedPositionStorage(offset: 0)
        )

        await store.loadIfNeeded()
        await store.loadIfNeeded()

        XCTAssertEqual(api.offsets, [0])
    }

    func testFeaturedStoreAddsCurrentMovieToContinueWatching() async {
        let api = HomeFeaturedAPISpy()
        api.responses = [
            makeFeaturedResponse(
                index: 0,
                total: 2,
                title: "The Straight Story"
            )
        ]
        let store = HomeFeaturedStore(
            api: api,
            positionStorage: InMemoryHomeFeaturedPositionStorage(offset: 0)
        )

        await store.loadIfNeeded()
        XCTAssertFalse(store.isCurrentInContinueWatching)

        await store.addCurrentToContinueWatching()

        XCTAssertEqual(api.continueItemIDs, ["featured-0"])
        XCTAssertTrue(store.isCurrentInContinueWatching)
        XCTAssertFalse(store.isAddingToContinue)
    }

    func testFeaturedMovieMapsToExistingMediaDetailSurface() {
        let movie = LibraryFeaturedMovie(
            id: "movie-1",
            tmdbID: "10404",
            title: "大红灯笼高高挂",
            year: "1991",
            overview: "中文简介",
            genres: ["剧情"],
            runtimeMinutes: 125,
            posterPath: "/poster",
            backdropPath: "/backdrop",
            ratings: [
                HomeMediaRating(
                    source: "tmdb",
                    label: "TMDB",
                    value: 7.9,
                    maxValue: 10,
                    displayText: "7.9"
                )
            ],
            mediaServerURL: URL(
                string: "https://emby.example.com/web/index.html#!/item?id=movie-1"
            )
        )

        let item = movie.mediaDetailItem

        XCTAssertEqual(item.tmdbID, "10404")
        XCTAssertEqual(item.mediaType, "MOV")
        XCTAssertEqual(item.title, "大红灯笼高高挂")
        XCTAssertEqual(item.voteText, "7.9")
        XCTAssertEqual(item.backdropPath, "/backdrop")
        XCTAssertTrue(item.isFavorite)
        XCTAssertEqual(
            movie.mediaServerURL?.host,
            "emby.example.com"
        )
    }

    func testCompactDetailActionsUseVerticalLayout() {
        XCTAssertEqual(HomeDetailActionLayout.preferred(for: .compact), .vertical)
    }

    func testRegularDetailActionsUseHorizontalLayout() {
        XCTAssertEqual(HomeDetailActionLayout.preferred(for: .regular), .horizontal)
    }

    func testUnspecifiedDetailActionsUseVerticalLayout() {
        XCTAssertEqual(HomeDetailActionLayout.preferred(for: nil), .vertical)
    }

    func testHomeDetailSearchActionShowsSubmittedSuccessStateInline() {
        XCTAssertEqual(HomeDetailSearchActionPresentation.title(for: .idle), "查找资源")
        XCTAssertEqual(HomeDetailSearchActionPresentation.title(for: .submitting), "提交中…")
        XCTAssertEqual(HomeDetailSearchActionPresentation.systemImageName(for: .idle), "magnifyingglass")
        XCTAssertTrue(HomeDetailSearchActionPresentation.isDisabled(state: .submitting))
        XCTAssertFalse(HomeDetailSearchActionPresentation.isDisabled(state: .idle))

        XCTAssertEqual(HomeDetailSearchActionPresentation.title(for: .submitted), "已提交")
        XCTAssertEqual(HomeDetailSearchActionPresentation.systemImageName(for: .submitted), "checkmark.circle.fill")
        XCTAssertFalse(HomeDetailSearchActionPresentation.isDisabled(state: .submitted))
    }

    func testDetailSheetPullStartsOnTheVisibleCoverOrGrabber() {
        let sheet = CGRect(x: 0, y: 0, width: 402, height: 800)
        let cover = CGRect(x: 0, y: 0, width: sheet.width, height: 220)
        let scrolled = cover.offsetBy(dx: 0, dy: -300)
        let point = CGPoint(x: 75, y: 110)
        XCTAssertTrue(DetailSheetGesture.startsInHeader(point, sheet: sheet, cover: cover))
        XCTAssertFalse(DetailSheetGesture.startsInHeader(point, sheet: sheet, cover: scrolled))
        XCTAssertTrue(DetailSheetGesture.startsInHeader(CGPoint(x: sheet.midX, y: 10), sheet: sheet, cover: scrolled))
        XCTAssertFalse(DetailSheetGesture.startsInHeader(CGPoint(x: 75, y: 300), sheet: sheet, cover: cover))
    }

    func testDetailSheetShortPullOnlyCollapsesFromLargeAndMostlyDownward() {
        let pull = CGPoint(x: -12, y: 70)
        XCTAssertTrue(DetailSheetGesture.shouldCollapse(.large, translation: pull))
        XCTAssertFalse(DetailSheetGesture.shouldCollapse(.medium, translation: pull))
        XCTAssertFalse(DetailSheetGesture.shouldCollapse(.large, translation: CGPoint(x: 0, y: 25)))
        XCTAssertFalse(DetailSheetGesture.shouldCollapse(.large, translation: CGPoint(x: 0, y: -100)))
        XCTAssertFalse(DetailSheetGesture.shouldCollapse(.large, translation: CGPoint(x: -125, y: 80)))
    }

    func testDetailOnlyOffersPullToRefreshOutsideResizableSheets() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://example.invalid")))
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"local:test","type":"MOV","title":"Test"}"#.utf8))

        func firstScrollView(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for child in view.subviews {
                if let scroll = firstScrollView(in: child) { return scroll }
            }
            return nil
        }

        for size: PresentationDetent? in [.medium, .large, nil] {
            let summary = FilmSummary(session: CompanionSession(api: api), film: film,
                                      detent: size.map { .constant($0) }, close: {})
            let host = UIHostingController(rootView: summary)
            window.rootViewController = host
            window.isHidden = false
            host.view.layoutIfNeeded()
            let scroll = try XCTUnwrap(firstScrollView(in: host.view))
            XCTAssertTrue(scroll.isScrollEnabled)
            XCTAssertEqual(scroll.refreshControl != nil, size == nil)
        }
    }

    func testDetailActionsKeepLargerTouchTargetsThanTheirVisibleShapes() {
        XCTAssertEqual(FilmActionMetrics.height, 36)
        XCTAssertGreaterThanOrEqual(FilmActionMetrics.target, 44)
        XCTAssertGreaterThan(FilmActionMetrics.target, FilmActionMetrics.height)
    }

    func testHomeDetailRatingUsesExplicitRatingBadges() {
        let item = makeItem(
            id: "1",
            title: "Rated",
            ratings: [
                HomeMediaRating(
                    source: "tmdb",
                    label: "TMDB",
                    value: 7.4,
                    maxValue: 10,
                    displayText: "7.4",
                    url: URL(string: "https://www.themoviedb.org/movie/1")
                ),
                HomeMediaRating(
                    source: "rotten_tomatoes",
                    label: "RT",
                    value: 86,
                    maxValue: 100,
                    displayText: "86%",
                    url: URL(string: "https://www.rottentomatoes.com/m/rated")
                ),
                HomeMediaRating(source: "trakt", label: "Trakt", value: 8.2, maxValue: 10, displayText: "8.2")
            ]
        )

        let badges = HomeDetailRating.badges(for: item)

        XCTAssertEqual(badges.map(\.source), ["tmdb", "rotten_tomatoes", "trakt"])
        XCTAssertEqual(badges.map(\.title), ["TMDB 7.4", "RT 86%", "Trakt 8.2"])
        XCTAssertEqual(badges.map(\.displayText), ["7.4", "86%", "8.2"])
        XCTAssertEqual(badges.map { $0.url?.absoluteString }, [
            "https://www.themoviedb.org/movie/1",
            "https://www.rottentomatoes.com/m/rated",
            "https://trakt.tv/search/tmdb/1?id_type=movie"
        ])
        XCTAssertEqual(badges.map(\.logoAssetName), [
            "rating-tmdb",
            "rating-rotten_tomatoes",
            "rating-trakt"
        ])
    }

    func testRatingSourcesUseEnglishEvenWithLocalizedLabels() {
        let film = makeItem(id: "1", title: "Rated", ratings: [
            .init(source: "rt", label: "烂番茄", displayText: "73%"),
            .init(source: "rotten_popcorn", label: "爆米花", displayText: "87%"),
            .init(source: "douban", label: "豆瓣", displayText: "9.4"),
            .init(source: "vote", label: "媒体库", displayText: "8.1"),
        ])
        let badges = HomeDetailRating.badges(for: film)
        XCTAssertEqual(badges.map(\.label), ["RT", "Popcorn", "Douban", "Library"])
        XCTAssertEqual(badges.map(\.title), ["RT 73%", "Popcorn 87%", "Douban 9.4", "Library 8.1"])
    }

    func testHomeDetailRatingShowsOnlyIndependentScores() {
        let ratings = [
            HomeMediaRating(source: "mdblist", label: "MDBList", value: 78, maxValue: 100, displayText: "78%"),
            HomeMediaRating(source: "tmdb", label: "TMDB", value: 7.5, maxValue: 10, displayText: "7.5"),
            HomeMediaRating(source: "trakt", label: "Trakt", value: 75, maxValue: 100, displayText: "75%"),
            HomeMediaRating(source: "rotten_tomatoes", label: "RT", value: 86, maxValue: 100, displayText: "86%"),
            HomeMediaRating(source: "rotten_popcorn", label: "Popcorn", value: 84, maxValue: 100, displayText: "84%"),
            HomeMediaRating(source: "imdb", label: "IMDb", value: 7.5, maxValue: 10, displayText: "7.5"),
            HomeMediaRating(source: "metacritic", label: "MC", value: 71, maxValue: 100, displayText: "71%"),
            HomeMediaRating(source: "letterboxd", label: "Letterboxd", value: 3.7, maxValue: 5, displayText: "3.7")
        ]
        let item = makeItem(id: "1", title: "Rated", ratings: ratings)

        let badges = HomeDetailRating.badges(for: item)
        let limitedBadges = HomeDetailRating.badges(for: item, limit: 1)

        XCTAssertEqual(badges.map(\.source), ["tmdb", "trakt", "rotten_tomatoes", "rotten_popcorn",
                                             "imdb", "metacritic", "letterboxd"])
        XCTAssertEqual(limitedBadges.map(\.source), ["tmdb"])
        XCTAssertEqual(HomePosterRating.badge(for: item, source: nil)?.source, "tmdb")
        XCTAssertNil(HomePosterRating.badge(for: item, source: "MDB"))
    }

    func testMDBListAggregateDoesNotReappearAsLegacyVote() {
        for source in ["mdblist", " MDB ", ""] {
            let item = makeItem(id: "1", title: "Rated", voteText: "78%", ratings: [
                .init(source: source, label: "MDBList", displayText: "78%")
            ])
            XCTAssertTrue(HomeDetailRating.badges(for: item.mediaDetailItem).isEmpty)
            XCTAssertNil(HomePosterRating.badge(for: item, source: nil))
            XCTAssertNil(HomePosterRating.badge(for: item, source: "tmdb"))
        }
        let independent = makeItem(id: "2", title: "Rated", voteText: "8.1", ratings: [
            .init(source: "mdblist", label: "MDB", displayText: "78%")
        ])
        XCTAssertEqual(HomePosterRating.badge(for: independent, source: "tmdb")?.displayText, "8.1")
    }

    func testLineupOmitsMDBListAggregateAndKeepsIndependentRating() throws {
        let hidden = makeForYouItem(id: "278", title: "Rated", runtimeMinutes: 120,
                                    rating: .init(source: "mdblist", label: "MDB", displayText: "78%"))
        XCTAssertEqual(hidden.lineupNote, "120 分钟")
        XCTAssertEqual(hidden.posterFacts, "1993")
        XCTAssertEqual(hidden.programFacts, "1993  ·  120 分钟")
        let detail = try XCTUnwrap(hidden.mediaDetailItem)
        XCTAssertNil(detail.voteText)
        XCTAssertTrue(HomeDetailRating.badges(for: detail).isEmpty)

        let visible = makeForYouItem(id: "279", title: "Rated", runtimeMinutes: 120,
                                     rating: .init(source: "imdb", label: "IMDb", displayText: "7.8"))
        XCTAssertEqual(visible.lineupNote, "120 分钟 · 7.8")
        XCTAssertEqual(visible.posterFacts, "1993 · 7.8")
        XCTAssertTrue(visible.programFacts.hasSuffix("7.8"))
        XCTAssertEqual(visible.mediaDetailItem?.ratings.first?.source, "imdb")
    }

    func testLineupPosterOmitsRuntimeAndGenresEvenWithoutYearOrRating() {
        let film = ForYouItem(key: "local:1", local: true, itemID: "1", tmdbID: "", title: "本地电影",
                              genres: ["Crime", "Drama"], runtimeMinutes: 237)
        XCTAssertTrue(film.posterFacts.isEmpty)
        XCTAssertEqual(film.programFacts, "237 分钟  ·  Crime / Drama")
    }

    func testHomeDetailRatingDoesNotBuildSearchFallbackURLsForExternalRatings() {
        let item = makeItem(
            id: "1",
            title: "Collateral",
            voteText: nil,
            ratings: [
                HomeMediaRating(source: "rotten_tomatoes", label: "RT", value: 86, maxValue: 100, displayText: "86%"),
                HomeMediaRating(source: "rotten_popcorn", label: "Popcorn", value: 84, maxValue: 100, displayText: "84%"),
                HomeMediaRating(source: "metacritic", label: "MC", value: 71, maxValue: 100, displayText: "71%"),
                HomeMediaRating(source: "imdb", label: "IMDb", value: 7.5, maxValue: 10, displayText: "7.5")
            ]
        )

        let urls = HomeDetailRating.badges(for: item).map { $0.url?.absoluteString }

        XCTAssertEqual(urls, [nil, nil, nil, nil])
    }

    func testUnidentifiedHomeItemRetainsDisplayDataWithoutBuildingCatalogLinks() {
        let home = makeItem(id: "local:unmatched", title: "Untitled", backdropPath: "/scene.jpg").mediaDetailItem
        let film = CompanionFilm(home: home)
        XCTAssertEqual(film.art, "/scene.jpg")
        XCTAssertEqual(film.title, "Untitled")
        XCTAssertNil(film.catalogID)
        XCTAssertNil(film.mediaID)
        XCTAssertNil(film.favoriteKey)
    }

    func testDetailPrioritizesDoubanWithoutAddingAThirdRow() {
        let home = makeItem(id: "278", title: "Rated", ratings: [
            .init(source: "trakt", label: "Trakt", displayText: "8"),
        ]).mediaDetailItem
        let film = CompanionFilm(home: home)
        let sources = ["mdblist", "popcorn", "tomatoes", "imdb", "metacritic", "letterboxd", "rogerebert", "douban"]
        let scores = FilmDetailScores(film: film, home: home, vote: 8.1,
            douban: .init(source: "douban", label: "豆瓣", displayText: "9.7",
                          url: URL(string: "https://movie.douban.com/subject/1292052/")),
            external: sources.map { .init(source: $0, label: $0, displayText: "7") })
        XCTAssertEqual(scores.primary.map(\.label), ["Douban", "IMDb", "RT", "TMDB", "Popcorn", "MC", "Letterboxd", "Ebert"])
        XCTAssertEqual(scores.primary.first?.displayText, "9.7")
        XCTAssertEqual(scores.primary.first?.logoAssetName, "rating-douban")
        XCTAssertEqual(scores.primary.first.flatMap(RatingDestination.init)?.appURL?.absoluteString,
                       "https://www.douban.com/doubanapp/dispatch/movie/1292052")
        XCTAssertNotNil(UIImage(named: "rating-douban"))
        XCTAssertEqual(scores.facts.map(\.source), ["trakt"])
    }

    func testDoubanOnlyDetailKeepsItsScoreAndSubjectLink() throws {
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"MOV:DB:1292052","tmdbid":"DB:1292052","title":"Test","type":"MOV","rating":{"label":"豆瓣","display":"9.6"}}"#.utf8))
        let seed = FilmDetailScores(film: film, home: nil, vote: nil, douban: nil, external: [])
        XCTAssertEqual(seed.primary.first?.title, "Douban 9.6")
        let loaded = FilmDetailScores(film: film, home: nil, vote: 9.7, douban: nil, external: [])
        XCTAssertEqual(loaded.primary.map(\.title), ["Douban 9.7"])
        XCTAssertEqual(loaded.primary.first?.url?.absoluteString, "https://movie.douban.com/subject/1292052/")
        XCTAssertEqual(seed.primary.first.flatMap(RatingDestination.init)?.appURL?.absoluteString,
                       "https://www.douban.com/doubanapp/dispatch/movie/1292052")
    }

    func testHomeDetailRatingMapsKnownLogoAssets() {
        XCTAssertEqual(HomeRatingLogo.assetName(for: "imdb"), "rating-imdb")
        XCTAssertEqual(HomeRatingLogo.assetName(for: "tomatoes"), "rating-rotten_tomatoes")
        XCTAssertEqual(HomeRatingLogo.assetName(for: "popcorn"), "rating-rotten_popcorn")
        XCTAssertEqual(HomeRatingLogo.assetName(for: "mdblist"), "rating-mdblist")
        XCTAssertNil(HomeRatingLogo.assetName(for: "unknown"))
    }

    func testHomeDetailRatingFallsBackToLegacyVote() {
        let item = makeItem(id: "1", title: "Legacy", voteText: "8.1")

        let badges = HomeDetailRating.badges(for: item)

        XCTAssertEqual(badges.map(\.source), ["vote"])
        XCTAssertEqual(badges.map(\.label), ["Rating"])
        XCTAssertEqual(badges.map(\.title), ["8.1"])
    }

    func testHomeDetailRatingHidesEmptyOrZeroScores() {
        XCTAssertTrue(HomeDetailRating.badges(for: makeItem(id: "1", title: "Zero", voteText: "0")).isEmpty)
        XCTAssertTrue(HomeDetailRating.badges(for: makeItem(id: "2", title: "Empty", voteText: "")).isEmpty)
        XCTAssertTrue(HomeDetailRating.badges(for: makeItem(id: "3", title: "Missing", voteText: nil)).isEmpty)
    }

    func testHomePosterRatingUsesOnlyRequestedSource() {
        let item = makeItem(
            id: "1",
            title: "Mixed",
            voteText: nil,
            ratings: [
                HomeMediaRating(source: "tmdb", label: "TMDB", value: 7.4, maxValue: 10, displayText: "7.4"),
                HomeMediaRating(source: "trakt", label: "Trakt", value: 82, maxValue: 100, displayText: "82%")
            ]
        )

        let tmdbBadge = HomePosterRating.badge(for: item, source: "tmdb")
        let traktBadge = HomePosterRating.badge(for: item, source: "trakt")

        XCTAssertEqual(tmdbBadge?.source, "tmdb")
        XCTAssertEqual(tmdbBadge?.displayText, "7.4")
        XCTAssertEqual(tmdbBadge?.logoAssetName, "rating-tmdb")
        XCTAssertEqual(traktBadge?.source, "trakt")
        XCTAssertEqual(traktBadge?.displayText, "82%")
        XCTAssertEqual(traktBadge?.logoAssetName, "rating-trakt")
    }

    func testHomePosterRatingFallsBackToRequestedSourceVote() {
        let item = makeItem(id: "1", title: "Legacy", voteText: "8.1", ratings: [])

        let badge = HomePosterRating.badge(for: item, source: "tmdb")

        XCTAssertEqual(badge?.source, "tmdb")
        XCTAssertEqual(badge?.title, "TMDB 8.1")
        XCTAssertEqual(badge?.displayText, "8.1")
        XCTAssertEqual(badge?.logoAssetName, "rating-tmdb")
    }

    func testHomePosterRatingDoesNotShowMismatchedSourceWithoutVoteFallback() {
        let item = makeItem(
            id: "1",
            title: "External",
            voteText: nil,
            ratings: [
                HomeMediaRating(source: "rotten_tomatoes", label: "RT", value: 86, maxValue: 100, displayText: "86%")
            ]
        )

        XCTAssertNil(HomePosterRating.badge(for: item, source: "tmdb"))
    }

    func testHomeFeedGroupPosterRatingSourcesMatchFeedProvider() {
        XCTAssertEqual(HomeFeedGroup.recommend.posterRatingSource, "trakt")
        XCTAssertEqual(HomeFeedGroup.trending.posterRatingSource, "tmdb")
        XCTAssertEqual(HomeFeedGroup.popular.posterRatingSource, "tmdb")
    }

    func testHomeFeedGroupDisplayOrderPutsRecommendThird() {
        XCTAssertEqual(HomeFeedGroup.allCases, [.trending, .popular, .recommend])
    }

    func testFilmCardUsesBalancedColumnsAndNeverShrinksToFiveAcross() {
        XCTAssertEqual(HomeDetailLayout.ratingColumns(count: 8, width: 362, minimum: 86), 4)
        XCTAssertEqual(HomeDetailLayout.ratingColumns(count: 8, width: 280, minimum: 86), 2)
        XCTAssertEqual(HomeDetailLayout.ratingColumns(count: 8, width: 680, minimum: 86), 4)
        XCTAssertEqual(HomeDetailLayout.ratingColumns(count: 8, width: 260, minimum: 158), 1)
        XCTAssertEqual(HomeDetailLayout.ratingColumns(count: 1, width: 680, minimum: 86), 1)
    }

    func testFilmCreditsMergeJobsAndKeepUnknownCredits() {
        let rows = HomeDetailCredit.credits(for: [
            .init(title: "Toby", name: "Producer"),
            .init(title: "Peter", name: "Producer"),
            .init(title: "Peter", name: "Director"),
            .init(title: "导演", name: "Peter "),
            .init(title: "Kai", name: "Lighting"),
        ])
        XCTAssertEqual(rows.map(\.person), ["Peter", "Toby", "Kai"])
        XCTAssertEqual(rows[0].jobs, ["导演", "制片人"])
        XCTAssertEqual(rows.last?.jobs, ["Lighting"])
    }

    func testDetailSubtitleUsesYearRuntimeAndLocalizedGenres() {
        let item = makeItem(id: "1", title: "One").mediaDetailItem
        let detail = HomeMediaDetail(tmdbID: "1", genres: ["Drama", "History", "Other"], runtime: "128 分钟")
        XCTAssertEqual(HomeDetailSubtitle.text(for: item, detail: detail), "2026 · 128 分钟 · 剧情 / 历史 / Other")
    }

    func testDetailSkipsZeroAndRepeatedSources() {
        let film = makeItem(id: "1", title: "One", ratings: [
            .init(source: "rt", label: "RT", displayText: "0%"),
            .init(source: "rotten_tomatoes", label: "RT", displayText: "80%"),
            .init(source: "rt", label: "RT", displayText: "79%"),
            .init(source: "imdb", label: "IMDb", displayText: "0.0"),
        ])
        XCTAssertEqual(HomeDetailRating.badges(for: film).map(\.displayText), ["80%"])
    }

    func testCatalogKeepsOverviewWhenRatingAndRuntimeArriveAsText() throws {
        let data = Data(#"[{"vote":"8.5","runtime_minutes":"169"},{"vote":"—","overview":"简介"}]"#.utf8)
        let films = try JSONDecoder().decode([FilmCatalog].self, from: data)
        XCTAssertEqual(films[0].vote, 8.5)
        XCTAssertEqual(films[0].runtime_minutes, 169)
        XCTAssertNil(films[1].vote)
        XCTAssertEqual(films[1].overview, "简介")
    }

    func testFilmFormatMarksUseServerFieldsAndKeepOriginalAudioPair() throws {
        let data = Data(#"[{"resolution":"4K","effect":"vision","sound":"atmos","carrier":"thd"},{"effect":"hdr","sound":"atmos","carrier":"ddp"},{"file":"4k.DV.atmos.mkv","codec":"HEVC"},{"sound":"dtsx","carrier":"ma"}]"#.utf8)
        let versions = try JSONDecoder().decode([FilmHoldings.Version].self, from: data)
        XCTAssertEqual(versions.map(\.marks), [[.uhd, .vision, .thdatmos], [.hdr, .ddpatmos], [], [.dtsx]])
        for name in ["uhd", "fhd", "hd", "sd", "plus", "vision", "ddp", "thdatmos", "ma", "dtsx", "imax"] {
            XCTAssertNotNil(UIImage(named: "format-" + name))
        }
    }

    func testLosslessIndicatorFitsTheAudioColumn() throws {
        let icon = try XCTUnwrap(UIImage(named: "audio-lossless"))
        let frame = try XCTUnwrap(FilmMarkMetrics.shared?.lossless)
        XCTAssertEqual(icon.renderingMode, .alwaysTemplate)
        XCTAssertEqual(icon.size.width / icon.size.height, frame.width, accuracy: 0.05)
    }

    func testHomeDetailSubtitleOmitsLegacyRating() {
        let item = makeItem(id: "1", title: "Legacy", voteText: "8.1")

        XCTAssertEqual(HomeDetailSubtitle.text(for: item.mediaDetailItem), "2026")
    }

    func testHomeMediaDetailCacheStoresSuccessfulDetailsByTypeAndTMDBID() {
        var cache = HomeMediaDetailCache()
        let movieKey = HomeMediaDetailCacheKey(tmdbID: "278", mediaType: "MOV")
        let tvKey = HomeMediaDetailCacheKey(tmdbID: "278", mediaType: "TV")
        let movieDetail = HomeMediaDetail(
            tmdbID: "278",
            title: "The Shawshank Redemption",
            ratings: [
                HomeMediaRating(source: "tmdb", label: "TMDB", value: 8.7, maxValue: 10, displayText: "8.7")
            ]
        )
        let tvDetail = HomeMediaDetail(
            tmdbID: "278",
            title: "Different TV",
            ratings: [
                HomeMediaRating(source: "tmdb", label: "TMDB", value: 7.1, maxValue: 10, displayText: "7.1")
            ]
        )

        XCTAssertTrue(cache.store(movieDetail, for: movieKey))
        XCTAssertTrue(cache.store(tvDetail, for: tvKey))

        XCTAssertEqual(cache.detail(for: movieKey)?.title, "The Shawshank Redemption")
        XCTAssertEqual(cache.detail(for: tvKey)?.title, "Different TV")
        let translated = HomeMediaDetailCacheKey(tmdbID: "278", mediaType: "MOV", language: "ja-JP")
        XCTAssertNil(cache.detail(for: translated))
    }

    func testHomeMediaDetailCacheIgnoresEmptyPayloads() {
        var cache = HomeMediaDetailCache()
        let key = HomeMediaDetailCacheKey(tmdbID: "278", mediaType: "MOV")

        XCTAssertFalse(cache.store(HomeMediaDetail(tmdbID: ""), for: key))

        XCTAssertNil(cache.detail(for: key))
    }

    func testPosterLayoutUsesFullPosterAspectRatio() {
        XCTAssertEqual(HomePosterLayout.posterAspectRatio, 2.0 / 3.0)
    }

    func testPosterLoadingPresentationOverlaysOnlyRefreshingExistingItems() {
        XCTAssertTrue(HomePosterLoadingPresentation.showsRefreshOverlay(isRefreshingItems: true, itemCount: 2))
        XCTAssertFalse(HomePosterLoadingPresentation.showsRefreshOverlay(isRefreshingItems: true, itemCount: 0))
        XCTAssertFalse(HomePosterLoadingPresentation.showsRefreshOverlay(isRefreshingItems: false, itemCount: 2))
    }

    func testPosterLoadingPresentationKeepsPaginationSpinnerForLoadMore() {
        XCTAssertTrue(HomePosterLoadingPresentation.showsPaginationSpinner(isLoading: true, isRefreshingItems: false, itemCount: 2))
        XCTAssertFalse(HomePosterLoadingPresentation.showsPaginationSpinner(isLoading: true, isRefreshingItems: true, itemCount: 2))
        XCTAssertFalse(HomePosterLoadingPresentation.showsPaginationSpinner(isLoading: true, isRefreshingItems: false, itemCount: 0))
    }

    func testPlaybackDisplayNormalizesProgress() {
        XCTAssertEqual(PlaybackDisplay.progressValue(for: makePlaybackSession(progress: -4)), 0)
        XCTAssertEqual(PlaybackDisplay.progressValue(for: makePlaybackSession(progress: 52.5)), 0.525)
        XCTAssertEqual(PlaybackDisplay.progressValue(for: makePlaybackSession(progress: 145)), 1)
    }

    func testPlaybackDisplaySeparatesEpisodeSubtitleFromTime() {
        let session = makePlaybackSession(subtitle: "S01E02", positionSeconds: 120, durationSeconds: 600)

        XCTAssertEqual(PlaybackDisplay.detailText(for: session), "S01E02")
        XCTAssertEqual(PlaybackDisplay.timeText(for: session), "2:00 / 10:00")
    }

    func testPlaybackDisplayFormatsDurationFallback() {
        let session = makePlaybackSession(subtitle: nil, positionSeconds: 65, durationSeconds: 3661)

        XCTAssertEqual(PlaybackDisplay.timeText(for: session), "1:05 / 1:01:01")
    }

    func testInitialLoadUsesTrendingTodayWithoutRegion() async {
        let api = HomeAPISpy()
        api.pages = [[makeItem(id: "1", title: "Trending Movie")]]
        let store = HomeStore(api: api)

        store.select(group: .trending)
        await store.loadInitial()

        XCTAssertEqual(api.requests, [
            HomeAPISpy.Request(group: .trending, filter: .today, region: nil, page: 1)
        ])
        XCTAssertEqual(store.items.map(\.id), ["1"])
        XCTAssertNil(store.errorMessage)
    }

    func testInitialLoadDefaultsToTrendingWithoutRegion() async {
        let api = HomeAPISpy()
        api.pages = [[makeItem(id: "1", title: "Trending Movie")]]
        let store = HomeStore(api: api)

        await store.loadInitial()

        XCTAssertEqual(store.selectedGroup, .trending)
        XCTAssertEqual(store.selectedFilter, .today)
        XCTAssertEqual(store.filters, [.today, .week])
        XCTAssertEqual(api.requests, [
            HomeAPISpy.Request(group: .trending, filter: .today, region: nil, page: 1)
        ])
        XCTAssertEqual(store.items.map(\.title), ["Trending Movie"])
    }

    func testLoadIfNeededSkipsAlreadyLoadedCurrentFeed() async {
        let api = HomeAPISpy()
        api.pages = [[makeItem(id: "1", title: "Recommended Movie")]]
        let store = HomeStore(api: api)

        await store.loadIfNeeded()
        await store.loadIfNeeded()
        store.select(group: .recommend)
        await store.loadIfNeeded()

        XCTAssertEqual(api.requests.map(\.group), [.trending, .recommend])
        XCTAssertEqual(api.requests.map(\.page), [1, 1])
    }

    func testPopularStreamingDefaultsToUS() async {
        let api = HomeAPISpy()
        let store = HomeStore(api: api)

        store.select(group: .popular)
        store.select(filter: .streaming)
        await store.loadInitial()

        XCTAssertEqual(api.requests.last, HomeAPISpy.Request(group: .popular, filter: .streaming, region: "US", page: 1))
    }

    func testHomeFeedSendsSelectedRegionWithoutOverridingServerLanguage() async {
        let api = HomeAPISpy()
        let store = HomeStore(api: api)

        store.region = "JP"
        store.select(group: .popular)
        store.select(filter: .theaters)
        await store.loadInitial()

        XCTAssertEqual(api.requests.last, HomeAPISpy.Request(group: .popular, filter: .theaters, region: "JP", page: 1))
    }

    func testRegionChangeReloadsRegionalFeedOnly() async {
        let api = HomeAPISpy()
        let store = HomeStore(api: api)
        store.select(group: .popular)
        await store.loadIfNeeded()
        store.region = "TW"
        await store.loadIfNeeded()
        await store.loadIfNeeded()
        XCTAssertEqual(api.requests.map(\.region), ["US", "TW"])
    }

    func testExploreTabsChooseTheRightSourceWithoutAnIntermediateRequest() async {
        XCTAssertEqual(HomeFeedFilter.exploreTabs.map(\.exploreTitle), ["今日", "本周", "流媒体", "院线", "推荐"])
        let api = HomeAPISpy()
        let store = HomeStore(api: api)
        store.region = "JP"
        for tab in HomeFeedFilter.exploreTabs {
            store.select(explore: tab)
            await store.loadInitial()
        }
        XCTAssertEqual(api.requests.map(\.filter), [.today, .week, .streaming, .theaters, .trakt])
        XCTAssertEqual(api.requests.map(\.group), [.trending, .trending, .popular, .popular, .recommend])
        XCTAssertEqual(api.requests.map(\.region), [nil, nil, "JP", "JP", nil])
    }

    func testExploreDistinguishesMoviesAndShowsAcrossChangingPages() async {
        let api = HomeAPISpy()
        let movie = makeItem(id: "1", title: "Movie")
        let show = HomePosterItem(id: "1", title: "Series", type: "TV")
        api.pages = [[movie, show], [movie, makeItem(id: "2", title: "Next")]]
        let store = HomeStore(api: api)
        await store.loadInitial()
        await store.loadMore()
        XCTAssertEqual(store.items.map(\.exploreKey), ["MOV:1", "TV:1", "MOV:2"])
    }

    func testExplorePreviewUsesSharedRenditionAndCoalescesDecoding() async throws {
        actor Source: AuthenticatedImageAPI {
            let bytes: Data
            private(set) var requests: [URL] = []
            init(_ bytes: Data) { self.bytes = bytes }
            func fetchAuthenticatedImage(from url: URL) async throws -> Data {
                requests.append(url)
                try await Task.sleep(for: .milliseconds(20))
                return bytes
            }
        }
        let api = Source(UIGraphicsImageRenderer(size: CGSize(width: 32, height: 18)).pngData { _ in })
        let base = try XCTUnwrap(URL(string: "https://server.invalid"))
        let original = "https://image.tmdb.org/t/p/original/example.jpg"
        let url = try XCTUnwrap(HomeImageURLResolver.resolvedURL(path: original, baseURL: base))
        let privateURL = base.appendingPathComponent("mediaserver/image")
        XCTAssertEqual(LineupArtwork.previewURL(privateURL), privateURL)
        XCTAssertFalse(url.absoluteString.contains("size="))
        let artwork = LineupArtwork()
        async let first = artwork.backdrop(url, poster: nil, scale: 2, api: api)
        async let second = artwork.backdrop(url, poster: nil, scale: 2, api: api)
        let (a, b) = await (first, second)
        XCTAssertNotNil(a)
        XCTAssertTrue(a === b)
        let requests = await api.requests
        XCTAssertEqual(requests.count, 1)
        let parts = try XCTUnwrap(URLComponents(url: try XCTUnwrap(requests.first), resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.path, "/tmdb/image")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "url" })?.value, original)
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "size" })?.value, "w780")
    }

    func testLoadMoreAppendsNextPage() async {
        let api = HomeAPISpy()
        api.pages = [
            [makeItem(id: "1", title: "First")],
            [makeItem(id: "2", title: "Second")]
        ]
        let store = HomeStore(api: api)

        await store.loadInitial()
        await store.loadMore()

        XCTAssertEqual(api.requests.map(\.page), [1, 2])
        XCTAssertEqual(store.items.map(\.id), ["1", "2"])
    }

    func testRefreshingExistingItemsKeepsOldPostersVisibleWhileLoading() async {
        let api = HomeAPISpy()
        api.pages = [[makeItem(id: "1", title: "First")]]
        let store = HomeStore(api: api)

        await store.loadInitial()
        api.requestDelayNanoseconds = 120_000_000

        let task = Task {
            await store.loadInitial()
        }
        try? await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertTrue(store.isLoading)
        XCTAssertTrue(store.isRefreshingItems)
        XCTAssertEqual(store.items.map(\.id), ["1"])

        await task.value
        XCTAssertFalse(store.isRefreshingItems)
    }

    func testLoadMoreDoesNotMarkExistingPostersAsRefreshing() async {
        let api = HomeAPISpy()
        api.pages = [
            [makeItem(id: "1", title: "First")],
            [makeItem(id: "2", title: "Second")]
        ]
        let store = HomeStore(api: api)

        await store.loadInitial()
        api.requestDelayNanoseconds = 120_000_000

        let task = Task {
            await store.loadMore()
        }
        try? await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertTrue(store.isLoading)
        XCTAssertFalse(store.isRefreshingItems)

        await task.value
        XCTAssertEqual(store.items.map(\.id), ["1", "2"])
    }

    func testOfflineRefreshAndPageRetryPreserveExistingFilms() async {
        let api = HomeAPISpy()
        api.pages = [[makeItem(id: "1", title: "First")], [makeItem(id: "2", title: "Second")]]
        let store = HomeStore(api: api)
        await store.loadInitial()
        api.error = URLError(.timedOut)
        await store.loadInitial()
        XCTAssertEqual(store.items.map(\.id), ["1"])
        XCTAssertTrue(store.errorMessage?.contains("连接超时") == true)
        XCTAssertFalse(store.failedLoadingMore)
        await store.loadMore()
        XCTAssertTrue(store.failedLoadingMore)
        XCTAssertEqual(store.page, 1)
        api.error = nil
        await store.loadMore()
        XCTAssertEqual(store.items.map(\.id), ["1", "2"])
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.failedLoadingMore)
    }

    func testCancelledInitialLoadDoesNotSurfaceError() async {
        let api = HomeAPISpy()
        api.error = URLError(.cancelled)
        let store = HomeStore(api: api)

        await store.loadInitial()

        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isLoading)
        XCTAssertTrue(store.items.isEmpty)
    }
}

@MainActor
final class RatingDestinationTests: XCTestCase {
    private func destination(_ source: String, _ link: String?) -> RatingDestination? {
        RatingDestination(HomeDetailRatingBadge(source: source, label: source, title: "Score", displayText: "8",
                                                logoAssetName: nil, url: link.flatMap { URL(string: $0) }))
    }

    func testDoubanSeriesOpensItsSubjectOnceWhenAppAcceptsLink() async throws {
        let route = try XCTUnwrap(destination("豆瓣", "https://movie.douban.com/subject/3016187?from=rating"))
        var attempts: [String] = []
        await route.open { url in
            attempts.append(url.absoluteString)
            return true
        } openWeb: { _ in XCTFail("Already opened in the app") }
        XCTAssertEqual(attempts, ["https://www.douban.com/doubanapp/dispatch/movie/3016187"])
    }

    func testUnavailableAppOrRejectedUniversalLinkFallsBackOnceToOriginalURL() async throws {
        let original = "https://movie.douban.com/subject/1292052/?from=rating%20card#reviews"
        let route = try XCTUnwrap(destination("douban", original))
        var attempts: [String] = []
        await route.open { url in
            attempts.append(url.absoluteString)
            return false
        } openWeb: { attempts.append($0.absoluteString) }
        XCTAssertEqual(attempts, ["https://www.douban.com/doubanapp/dispatch/movie/1292052", original])
    }

    func testTraktChartUsesProviderIDAndPreservesOriginalSearchFallback() async throws {
        for (kind, path, query) in [("MOV", "movies", "movie"), ("TV", "shows", "show")] {
            let data = Data("""
            {"key":"\(kind):12","tmdbid":"12","title":"Example","type":"\(kind)",
             "rating":{"label":"Trakt","display":"8.1","trakt_id":"731"}}
            """.utf8)
            let film = try JSONDecoder().decode(CompanionFilm.self, from: data)
            let scores = FilmDetailScores(film: film, home: nil, vote: 7, douban: nil, external: [])
            let badge = try XCTUnwrap(scores.primary.first { $0.label == "Trakt" })
            let route = try XCTUnwrap(RatingDestination(badge))
            for installed in [true, false] {
                var attempts: [String] = []
                await route.open { url in
                    attempts.append(url.absoluteString)
                    return installed
                } openWeb: { attempts.append($0.absoluteString) }
                let app = "https://app.trakt.tv/\(path)/731"
                let web = "https://trakt.tv/search/tmdb/12?id_type=\(query)"
                XCTAssertEqual(attempts, installed ? [app] : [app, web])
            }
        }
    }

    func testTraktRecommendationSurvivesLoadingDetailsWithoutGuessingFromTMDB() throws {
        for original in [731, 12, 0] {
            let data = Data("""
            {"id":12,"orgid":\(original),"tmdbid":12,"title":"Show","type":"TV",
             "ratings":[{"source":"trakt","display":"8.1"}]}
            """.utf8)
            let card = try JSONDecoder().decode(HomePosterItem.self, from: data)
            let route = try XCTUnwrap(HomeDetailRating.badges(for: card).first.flatMap(RatingDestination.init))
            XCTAssertEqual(route.appURL?.absoluteString, original == 731 ? "https://app.trakt.tv/shows/731" : nil)
            guard original == 731 else { continue }
            let detail = HomeMediaDetail(tmdbID: "12", ratings: [.init(source: "tmdb", label: "TMDB", displayText: "7")])
            let merged = card.mediaDetailItem.merged(with: detail)
            let badge = try XCTUnwrap(HomeDetailRating.badges(for: merged).first { $0.source == "trakt" })
            XCTAssertEqual(RatingDestination(badge)?.appURL, route.appURL)
        }
    }

    func testTraktDirectTitleLinksUseTheAssociatedAppDomain() throws {
        let film = try XCTUnwrap(destination("Trakt", "https://trakt.tv/movies/tron-legacy-2010/?ref=share"))
        XCTAssertEqual(film.appURL?.absoluteString, "https://app.trakt.tv/movies/tron-legacy-2010")
        XCTAssertEqual(film.webURL.absoluteString, "https://trakt.tv/movies/tron-legacy-2010/?ref=share")
        let tv = try XCTUnwrap(destination("trakt", "https://app.trakt.tv/shows/hacks-2021"))
        XCTAssertEqual(tv.appURL, tv.webURL)
    }

    func testOtherAssociatedSitesUseTheirOwnDetailPages() throws {
        for (source, link) in [
            ("IMDb", "https://www.imdb.com/title/tt0111161/"),
            ("imdb", "https://m.imdb.com/title/tt0944947"),
            ("letterboxd", "https://letterboxd.com/film/man-on-fire/"),
            ("tomatoes", "https://www.rottentomatoes.com/m/man_on_fire"),
            ("rotten_popcorn", "https://www.rottentomatoes.com/tv/hacks/s04")
        ] {
            let route = try XCTUnwrap(destination(source, link))
            XCTAssertEqual(route.appURL?.absoluteString, link)
            XCTAssertEqual(route.webURL.absoluteString, link)
        }
    }

    func testMismatchedSourcesNonTitlePagesAndUnverifiedLinksPreserveWebBehavior() async throws {
        for (source, link) in [
            ("douban", "https://movie.douban.com.example.org/subject/1292052/"),
            ("douban", "https://movie.douban.com@other.example/subject/1292052/"),
            ("douban", "https://user@movie.douban.com/subject/1292052/"),
            ("douban", "https://movie.douban.com:8443/subject/1292052/"),
            ("douban", "https://movie.douban.com/subject/0/"),
            ("douban", "https://movie.douban.com/subject/12%2F34/"),
            ("douban", "https://movie.douban.com/subject/1292052/reviews/"),
            ("douban", "http://movie.douban.com/subject/1292052/"),
            ("douban", "https://www.imdb.com/title/tt0111161/"),
            ("imdb", "https://www.imdb.com/title/ttxxx/"),
            ("imdb", "https://www.imdb.com/title/tt0111161/fullcredits/"),
            ("letterboxd", "https://letterboxd.com/film/man-on-fire/reviews/"),
            ("rotten_tomatoes", "https://www.rottentomatoes.com/"),
            ("trakt", "https://trakt.tv/search/tmdb/278?id_type=movie"),
            ("trakt", "https://app.trakt.tv/shows/hacks-2021/seasons/4"),
            ("trakt", "https://app.trakt.tv/movies/"),
            ("trakt", "https://app.trakt.tv.example.org/movies/731"),
            ("trakt", "https://trakt.tv/movies/73%2F1"),
            ("tmdb", "https://trakt.tv/movies/731"),
            ("tmdb", "https://www.themoviedb.org/movie/278"),
            ("unknown", "https://movie.douban.com/subject/1292052/")
        ] {
            let route = try XCTUnwrap(destination(source, link))
            var opened: [String] = []
            await route.open { _ in
                XCTFail("Unexpected app attempt for \(source) \(link)")
                return false
            } openWeb: { opened.append($0.absoluteString) }
            XCTAssertEqual(opened, [link])
        }
    }

    func testNoInteractiveDestinationForMissingOrInvalidWebURLs() {
        for link in [nil, "", "https:///subject/1292052/", "/subject/1292052/", "otherapp://movie/1292052"] {
            XCTAssertNil(destination("douban", link))
        }
    }
}

private final class HomeAPISpy: HomeAPI, @unchecked Sendable {
    struct Request: Equatable {
        let group: HomeFeedGroup
        let filter: HomeFeedFilter
        let region: String?
        let page: Int
    }

    var requests: [Request] = []
    var pages: [[HomePosterItem]] = [[]]
    var error: Error?
    var requestDelayNanoseconds: UInt64?

    func fetchHomeFeed(
        group: HomeFeedGroup,
        filter: HomeFeedFilter,
        region: String?,
        page: Int
    ) async throws -> HomeFeedResponse {
        if let requestDelayNanoseconds {
            try await Task.sleep(nanoseconds: requestDelayNanoseconds)
        }
        if let error {
            throw error
        }
        requests.append(Request(group: group, filter: filter, region: region, page: page))
        let index = max(0, min(page - 1, pages.count - 1))
        return HomeFeedResponse(
            code: 0,
            success: true,
            message: nil,
            data: HomeFeedPayload(
                group: group,
                filter: filter,
                region: region,
                page: page,
                hasMore: page < pages.count,
                items: pages[index]
            )
        )
    }
}

private final class HomeFeaturedAPISpy: HomeFeaturedAPI, @unchecked Sendable {
    var offsets: [Int] = []
    var continueItemIDs: [String] = []
    var responses: [LibraryFeaturedMovieResponse] = []
    var error: Error?

    func fetchLibraryFeaturedMovie(offset: Int) async throws -> LibraryFeaturedMovieResponse {
        offsets.append(offset)
        if let error {
            throw error
        }
        return responses[min(offsets.count - 1, responses.count - 1)]
    }

    func addLibraryFeaturedMovieToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse {
        continueItemIDs.append(itemID)
        if let error {
            throw error
        }
        return NastoolCommandResponse(
            code: 0,
            retcode: nil,
            success: true,
            message: nil,
            msg: "已加入继续播放",
            retmsg: nil
        )
    }
}

private final class ForYouAPISpy: ForYouAPI, @unchecked Sendable {
    var response = makeForYouResponse()
    var fetchLimits: [Int] = []
    var hiddenItemKeys: [String] = []
    var hiddenSections: [String] = []
    var undoTokens: [String] = []
    var continueItemIDs: [String] = []

    func fetchForYou(limit: Int) async throws -> ForYouResponse {
        fetchLimits.append(limit)
        return response
    }

    func hideForYouItem(
        itemKey: String,
        section: String
    ) async throws -> ForYouFeedbackResponse {
        hiddenItemKeys.append(itemKey)
        hiddenSections.append(section)
        return ForYouFeedbackResponse(
            code: 0,
            success: true,
            message: nil,
            data: ForYouFeedbackPayload(undoToken: "undo-token")
        )
    }

    func undoForYouFeedback(
        token: String
    ) async throws -> NastoolCommandResponse {
        undoTokens.append(token)
        return successfulCommandResponse()
    }

    func addForYouItemToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse {
        continueItemIDs.append(itemID)
        return successfulCommandResponse()
    }
}

private final class InMemoryHomeFeaturedPositionStorage: HomeFeaturedPositionStorage {
    var offset: Int

    init(offset: Int) {
        self.offset = offset
    }

    func loadOffset() -> Int {
        offset
    }

    func saveOffset(_ offset: Int) {
        self.offset = offset
    }
}

private func makeFeaturedResponse(
    index: Int,
    total: Int,
    title: String
) -> LibraryFeaturedMovieResponse {
    LibraryFeaturedMovieResponse(
        code: 0,
        success: true,
        message: nil,
        data: LibraryFeaturedMoviePayload(
            personalized: true,
            index: index,
            total: total,
            item: LibraryFeaturedMovie(
                id: "featured-\(index)",
                tmdbID: "\(10404 + index)",
                title: title,
                year: "1991",
                overview: "Overview",
                genres: ["Drama"],
                runtimeMinutes: 125,
                posterPath: "/poster-\(index)",
                backdropPath: "/backdrop-\(index)",
                ratings: [
                    HomeMediaRating(
                        source: "tmdb",
                        label: "TMDB",
                        value: 7.9,
                        maxValue: 10,
                        displayText: "7.9"
                    )
                ],
                reason: "Library pick"
            )
        )
    )
}

private func makeForYouResponse() -> ForYouResponse {
    ForYouResponse(
        code: 0,
        success: true,
        message: nil,
        data: ForYouPayload(
            personalized: true,
            sections: [
                ForYouSection(
                    id: "top_picks",
                    title: "馆内精选",
                    subtitle: nil,
                    items: [
                        makeForYouItem(id: "movie-1", title: "大红灯笼高高挂"),
                        makeForYouItem(id: "movie-2", title: "霸王别姬")
                    ]
                )
            ]
        )
    )
}

private func makeForYouItem(
    id: String,
    title: String,
    genres: [String] = [],
    runtimeMinutes: Int = 0,
    rating: HomeMediaRating? = nil
) -> ForYouItem {
    ForYouItem(
        key: "local:\(id)",
        local: true,
        itemID: id,
        tmdbID: id.replacingOccurrences(of: "movie-", with: ""),
        title: title,
        year: "1993",
        overview: "Overview",
        genres: genres,
        runtimeMinutes: runtimeMinutes,
        imagePath: "/mediaserver/image?item_id=\(id)&image_type=Primary",
        rating: rating,
        reason: "馆内精选"
    )
}

private func successfulCommandResponse() -> NastoolCommandResponse {
    NastoolCommandResponse(
        code: 0,
        retcode: nil,
        success: true,
        message: nil,
        msg: nil,
        retmsg: nil
    )
}

private func makeItem(
    id: String,
    title: String,
    voteText: String? = "8.1",
    ratings: [HomeMediaRating] = [],
    posterPath: String? = "/poster.jpg",
    backdropPath: String? = nil
) -> HomePosterItem {
    HomePosterItem(
        id: id,
        title: title,
        type: "MOV",
        mediaType: "电影",
        year: "2026",
        voteText: voteText,
        ratings: ratings,
        posterPath: posterPath,
        backdropPath: backdropPath,
        overview: "Overview"
    )
}

private func makePlaybackSession(
    subtitle: String? = nil,
    positionSeconds: Int = 0,
    durationSeconds: Int = 0,
    progress: Double = 0
) -> MobilePlaybackSession {
    MobilePlaybackSession(
        sessionID: "session",
        title: "Movie",
        subtitle: subtitle,
        positionSeconds: positionSeconds,
        durationSeconds: durationSeconds,
        progress: progress
    )
}
