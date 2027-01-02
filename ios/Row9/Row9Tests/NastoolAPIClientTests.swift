import SwiftUI
import XCTest
@testable import Row9

final class NastoolAPIClientTests: XCTestCase {
    @MainActor
    func testSharedDownloadsKeepSeedsHistoryAndConfirmedAddsSeparate() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let session = CompanionSession(api: api)
        let live = #"{"id":"a","name":"One","state":"Downloading","complete":false}"#
        let seed = #"{"id":"b","identity":"v1","client":"Qbittorrent","name":"Two","progress":100,"state":"Seeding","complete":true,"up":1234,"ratio":2.1}"#
        let magnet = "magnet:?xt=urn:btih:" + String(repeating: "a", count: 40)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let reply: String
            switch url.lastPathComponent {
            case "capabilities":
                reply = #"{"permissions":["下载管理"],"activityTools":true,"sharedDownloads":true}"#
            case "manager":
                if query.contains(URLQueryItem(name: "view", value: "seed")) {
                    XCTAssertTrue(query.contains(URLQueryItem(name: "page", value: "1")))
                    reply = #"{"items":[\#(seed)],"more":true}"#
                } else {
                    XCTAssertTrue(query.isEmpty)
                    reply = #"{"items":[\#(live)]}"#
                }
            case "history":
                if query.contains(URLQueryItem(name: "scope", value: "tasks")) {
                    reply = query.contains(URLQueryItem(name: "before", value: "52"))
                        ? #"{"items":[{"id":"activity-41","activity":41,"stage":"complete"}],"more":false}"#
                        : #"{"items":[{"id":"activity-52","activity":52,"stage":"ready"}],"more":true}"#
                } else {
                    XCTAssertEqual(query, [URLQueryItem(name: "page", value: "1")])
                    reply = #"{"items":[{"id":"1","title":"Film","year":1994,"site":"Local"}],"more":false}"#
                }
            case "choices":
                reply = #"{"setting":"qb","profiles":[{"id":"qb","label":"QB"}],"disks":[{"id":"d","label":"NAS","free":400,"used":500,"total":1000}]}"#
            case "review-add", "add":
                let data = try requestBodyData(from: request)
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(fields["disk"] as? String, "d")
                XCTAssertEqual(fields["magnet"] as? String, magnet)
                XCTAssertNil(fields["torrent"])
                XCTAssertEqual(fields["paused"] as? Bool, true)
                if url.lastPathComponent == "review-add" {
                    XCTAssertNil(fields["ticket"])
                    reply = #"{"title":"Film","size":null,"ticket":"verified","disk":"NAS","client":"QB","paused":true}"#
                } else {
                    XCTAssertEqual(fields["ticket"] as? String, "verified")
                    reply = #"{"submitted":true,"client":"Qbittorrent"}"#
                }
            default:
                XCTFail("Unexpected path \(url.path)")
                return try authReply(request, 404, "")
            }
            return try authReply(request, 200, reply)
        }
        await session.connect()
        XCTAssertTrue(session.sharedDownloads)
        let queue = ActivityQueue()
        let seeds = ActivityQueue(seeding: true)
        await queue.refresh(session)
        XCTAssertEqual(queue.entries.map(\.id), ["a"])
        await seeds.refresh(session)
        let row = try XCTUnwrap(seeds.entries.first)
        XCTAssertEqual(row.stateText, "做种中")
        XCTAssertEqual(row.actionTitle, "暂停做种")
        XCTAssertEqual(row.info?.ratio, 2.1)
        XCTAssertTrue(seeds.more)
        let history = DownloadHistory()
        await history.load(session, scope: .tasks)
        await history.load(session, scope: .tasks, next: true)
        XCTAssertEqual(history.items.compactMap { $0.info?.activity }, [52, 41])
        await history.load(session, scope: .submissions)
        XCTAssertEqual(history.items.map(\.title), ["Film"])
        let form = ManualDownloadStore()
        await form.load(session)
        form.magnet = " \(magnet)\n"
        form.paused = true
        let premature = await form.submit(session)
        XCTAssertNil(premature)
        await form.preview(session)
        XCTAssertEqual(form.review?.title, "Film")
        form.edit()
        let abandoned = await form.submit(session)
        XCTAssertNil(abandoned)
        await form.preview(session)
        let submitted = await form.submit(session)
        XCTAssertEqual(submitted, "Qbittorrent")
        let repeatSubmit = await form.submit(session)
        XCTAssertNil(repeatSubmit)

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "capabilities")
            return try authReply(request, 200, #"{"permissions":["下载管理"],"activityTools":true}"#)
        }
        await session.connect()
        XCTAssertFalse(session.sharedDownloads)
        await seeds.refresh(session)
        XCTAssertTrue(seeds.entries.isEmpty)
        await form.preview(session)
    }

    func testTorrentAttachmentIsSizeBounded() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".torrent")
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data("torrent".utf8)
        try bytes.write(to: url)
        let file = try await ManualDownloadStore.Torrent.read(url)
        XCTAssertEqual(file.base64, bytes.base64EncodedString())
        try Data(repeating: 1, count: 3 * 1024 * 1024 + 1).write(to: url)
        do {
            _ = try await ManualDownloadStore.Torrent.read(url)
            XCTFail("Oversized attachment accepted")
        } catch NastoolAPIError.serverMessage { }
    }

    @MainActor
    func testPersonalChartCatalogAndLegacyFallback() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let session = CompanionSession(api: api)
        let options = #"[{"id":"week","provider":"TMDB","title":"本周趋势","kinds":["all","MOV","TV"],"regional":false,"interleave":false}]"#
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            return try authReply(request, 200, #"{"permissions":["探索"],"charts":\#(options)}"#)
        }
        await session.connect()
        let chart = try XCTUnwrap(session.charts.first)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/companion/discover/browse")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            XCTAssertFalse(request.httpShouldHandleCookies)
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(Set(query ?? []), [URLQueryItem(name: "source", value: "week"),
                                              URLQueryItem(name: "kind", value: "all"), URLQueryItem(name: "page", value: "1")])
            return try authReply(request, 200, #"{"items":[{"key":"TV:2","title":"剧","type":"TV","tmdbid":"2"}],"more":false}"#)
        }
        let store = DiscoveryChartStore()
        await store.load(ChartSelection(chart).query(region: nil), fetch: api.discoveryChart)
        XCTAssertEqual(store.films.first?.catalogID, "2")
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"permissions":[],"charts":\#(options)}"#) }
        await session.connect()
        XCTAssertTrue(session.charts.isEmpty)
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"permissions":["探索"]}"#) }
        await session.connect()
        XCTAssertTrue(session.charts.isEmpty && session.can("探索") && !session.legacy)
        MockURLProtocol.requestHandler = { try authReply($0, 404, "") }
        await session.connect()
        XCTAssertTrue(session.charts.isEmpty && session.legacy)
    }

    @MainActor
    func testReconnectingRestoresPermissionsAndLaterTimeoutKeepsWorkspace() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let session = CompanionSession(api: api)
        MockURLProtocol.requestHandler = { request in try authReply(request, 503, "Unavailable") }
        await session.connect()
        XCTAssertEqual(session.initialConnectionIssue, .unavailable)
        MockURLProtocol.requestHandler = { request in try authReply(request, 200, #"{"permissions":["探索"]}"#) }
        await session.connect()
        XCTAssertNil(session.connectionError)
        XCTAssertTrue(session.can("探索"))
        MockURLProtocol.requestHandler = { _ in throw URLError(.timedOut) }
        await session.connect()
        XCTAssertNil(session.initialConnectionIssue)
        XCTAssertTrue(session.can("探索"))
        XCTAssertTrue(session.connectionError?.contains("连接超时") == true)
    }

    @MainActor
    func testDiscoveryPreloadsTaggedArtworkIntoTheFirstDetailPresentation() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"local:c","title":"Fight Club","tmdbid":550,"type":"MOV","item_id":"c"}"#.utf8))
        let target = try XCTUnwrap(FilmLogoTarget(film, library: true))
        let restricted = try XCTUnwrap(FilmLogoTarget(film, library: false))
        let path = "/mediaserver/image?item_id=c&image_type=Logo&tag=v1"
        XCTAssertNil(restricted.url(path, baseURL: api.baseURL))
        XCTAssertNil(target.url(path.replacingOccurrences(of: "item_id=c", with: "item_id=d"), baseURL: api.baseURL))
        XCTAssertNil(target.url("/tmdb/logo?kind=TV&id=550", baseURL: api.baseURL))
        XCTAssertNil(target.url("https://other.example/image", baseURL: api.baseURL))
        let png = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 40)).pngData { _ in }
        var paths: [String] = []
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            XCTAssertEqual(url.host, "media.example")
            paths.append(url.path)
            let batch = request.httpMethod == "POST"
            let body = batch ? try JSONSerialization.data(withJSONObject: ["logos": [path]]) : png
            if !batch { XCTAssertTrue(url.query?.contains("preload=1") == true) }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": batch ? "application/json" : "image/png"])!, body)
        }
        let cache = FilmLogoCache()
        await cache.preload([target, target], using: api)
        let key = film.logoKey(library: true, legacy: false)
        let first = FilmLogoChoice(key: key, cached: cache.cached(key))
        XCTAssertTrue(first.ready)
        XCTAssertNotNil(first.image)
        XCTAssertNil(cache.cached(restricted.key))
        await cache.preload([target], using: api)
        let canonical = try XCTUnwrap(target.url(path, baseURL: api.baseURL))
        let reused = await cache.load(canonical, for: key, using: api)
        XCTAssertTrue(reused === first.image)
        XCTAssertEqual(paths, ["/api/v1/mobile/companion/discover/logos", "/mediaserver/image"])
    }

    @MainActor
    func testActivityBannerRequestsHDThroughRow9ThenRetriesTheSameLegacyStill() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let hd = expectation(description: "Request high resolution")
        let fallback = expectation(description: "Retry stored URL")
        let original = "https://image.tmdb.org/t/p/w500/scene.jpg"
        let data = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 18)).pngData { _ in }
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "media.example")
            XCTAssertEqual(url.path, "/tmdb/image")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(query.first { $0.name == "framing" }?.value, "1")
            let target = query.first { $0.name == "url" }?.value
            let retry = target == original
            if retry {
                fallback.fulfill()
            } else {
                XCTAssertEqual(target, "https://image.tmdb.org/t/p/original/scene.jpg")
                hd.fulfill()
            }
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: retry ? 200 : 404, httpVersion: nil,
                                                  headerFields: ["Content-Type": "image/png"])), retry ? data : Data())
        }
        let banner = FilmBanner(session: CompanionSession(api: api), film: nil, image: nil, backdrop: original,
                                original: nil, title: "Test Film", subtitle: "2013")
            .frame(width: 791, height: 352)
            .environment(\.displayScale, 2)
        window.rootViewController = UIHostingController(rootView: banner)
        window.isHidden = false
        let result = await XCTWaiter.fulfillment(of: [hd, fallback], timeout: 4, enforceOrder: true)
        XCTAssertEqual(result, .completed)
    }

    @MainActor
    func testTaskBannerPrefersLibraryArtAndFallsBackWithoutReadingEpisodes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"TV:42","title":"Example","tmdbid":"42","type":"TV","season":3}"#.utf8))
        let target = try XCTUnwrap(FilmLogoTarget(film, library: true))
        let restricted = try XCTUnwrap(FilmLogoTarget(film, library: false))
        let png = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 60)).pngData { context in
            context.fill(CGRect(x: 4, y: 4, width: 192, height: 52))
        }
        let session = CompanionSession(api: api)
        let cache = session.filmLogos
        func bannerSizes() -> [CGSize] {
            [320, 390, 480, 768].flatMap { width in
                [ColorScheme.light, .dark].map { scheme in
                    let banner = FilmBanner(session: session, film: film, image: "/poster", backdrop: nil,
                                            original: "Original series title", title: film.title, subtitle: "2021 · S03E04")
                    return UIHostingController(rootView: banner.environment(\.colorScheme, scheme))
                        .sizeThatFits(in: CGSize(width: width, height: 900))
                }
            }
        }
        let before = bannerSizes()
        var paths: [String] = []
        var missing = false
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            paths.append(url.lastPathComponent)
            switch url.path {
            case "/api/v1/mobile/companion/films/TV/42/library":
                XCTAssertTrue(url.query?.contains("fields=logo") == true)
                return try authReply(request, 200, #"{"metadata":{"logo":"/mediaserver/image?item_id=series&image_type=Logo&tag=one"}}"#)
            case "/api/v1/mobile/companion/films/TV/42/info":
                XCTAssertEqual(url.query, "fields=logo")
                return try authReply(request, 200, #"{"logo":"/tmdb/logo?kind=TV&id=42&original=en&lang=zh"}"#)
            case "/mediaserver/image", "/tmdb/logo":
                if missing && url.path == "/mediaserver/image" { return try authReply(request, 204, "") }
                return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                     headerFields: ["Content-Type": "image/png"])), png)
            default:
                XCTFail("Unexpected request \(url.path)")
                return try authReply(request, 404, "")
            }
        }
        let local = await cache.taskLogo(target, using: api)
        XCTAssertNotNil(local)
        let repeated = await cache.taskLogo(target, using: api)
        XCTAssertTrue(repeated === local)
        XCTAssertEqual(paths, ["library", "image"])
        paths.removeAll()
        let online = await cache.taskLogo(restricted, using: api)
        XCTAssertNotNil(online)
        XCTAssertEqual(paths, ["info", "logo"])
        XCTAssertEqual(bannerSizes(), before)
        cache.forget(target.key)
        missing = true
        paths.removeAll()
        let fallback = await cache.taskLogo(target, using: api)
        XCTAssertNotNil(fallback)
        XCTAssertEqual(paths, ["library", "image", "info", "logo"])
    }

    @MainActor
    func testFilmTabFiltersLiveDownloadsAndDoesNotLeakAcrossPermissionsOrTitles() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let session = CompanionSession(api: api)
        MockURLProtocol.requestHandler = { request in
            try authReply(request, 200, #"{"permissions":["下载管理","资源搜索"],"activityTools":true}"#)
        }
        await session.connect()
        let records = FilmTaskStore()
        let movie = FilmTaskStore.Scope(key: "MOV:42", permissions: ["下载管理", "资源搜索"], activityTools: true)
        let restricted = FilmTaskStore.Scope(key: "MOV:42", permissions: ["下载管理"], activityTools: true)
        let tv = FilmTaskStore.Scope(key: "TV:42", permissions: movie.permissions, activityTools: true)
        let empty = #"{"items":[],"history":[],"more":false,"issues":0,"unread":0,"revision":0}"#
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            if request.url?.lastPathComponent == "activity" { return try authReply(request, 200, empty) }
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/companion/downloads/manager")
            return try authReply(request, 200, """
                {"items":[{"id":"a","type":"MOV","tmdbid":42,"progress":37,"state":"Downloading"},
                          {"id":"b","type":"TV","tmdbid":"42"},{"id":"c","type":"MOV","tmdbid":"43"},
                          {"id":"d","type":"MOV","tmdbid":"42","complete":true}]}
                """)
        }
        await records.load(movie, session: session)
        XCTAssertEqual(records.transfers.map(\.id), ["a"])
        XCTAssertTrue(records.offersTasks(in: movie, subscribed: false, fromTask: false, selected: false))
        XCTAssertFalse(records.offersTasks(in: tv, subscribed: false, fromTask: false, selected: false))
        XCTAssertFalse(records.offersTasks(in: restricted, subscribed: false, fromTask: false, selected: false))
        MockURLProtocol.requestHandler = { request in
            if request.url?.lastPathComponent == "activity" { return try authReply(request, 200, empty) }
            return try authReply(request, 503, #"{"msg":"暂时无法连接下载器"}"#)
        }
        await records.load(movie, session: session)
        XCTAssertTrue(records.failed)
        XCTAssertEqual(records.transfers.map(\.id), ["a"])
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "activity")
            return try authReply(request, 503, #"{"msg":"稍后重试"}"#)
        }
        await records.load(restricted, session: session)
        XCTAssertTrue(records.transfers.isEmpty)
        XCTAssertTrue(records.failed)
        XCTAssertTrue(records.offersTasks(in: restricted, subscribed: false, fromTask: false, selected: false))
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "activity")
            return try authReply(request, 200, empty)
        }
        await records.load(restricted, session: session)
        XCTAssertFalse(records.offersTasks(in: restricted, subscribed: false, fromTask: true, selected: true))

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "activity")
            return try authReply(request, 200, """
                {"items":[],"more":false,"issues":0,"unread":0,"revision":0,
                 "history":[{"kind":"submitted","time":1796735310,"detail":"test.mkv"}]}
                """)
        }
        await records.load(movie, session: session)
        XCTAssertTrue(records.queuePending)
        XCTAssertTrue(records.offersTasks(in: movie, subscribed: false, fromTask: false, selected: false))
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "manager")
            return try authReply(request, 200, #"{"items":[{"id":"a","type":"MOV","tmdbid":42}]}"#)
        }
        await records.loadQueue(movie, session: session)
        XCTAssertFalse(records.queuePending)
        XCTAssertEqual(records.transfers.map(\.id), ["a"])
        XCTAssertEqual(records.page.history.count, 1)
    }

    @MainActor
    func testDetailPausesAndResumesTheIdentifiedTransferAndRefreshesItsStatus() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let session = CompanionSession(api: api)
        let records = FilmTaskStore()
        let scope = FilmTaskStore.Scope(key: "TV:42", permissions: ["下载管理", "资源搜索"],
                                        activityTools: true, client: "Qbittorrent")
        var operations: [String] = []
        var readOnly = false
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            switch request.url?.lastPathComponent {
            case "capabilities":
                return try authReply(request, 200, #"{"permissions":["下载管理","资源搜索"],"activityTools":true}"#)
            case "activity":
                return try authReply(request, 200, #"{"items":[],"more":false,"issues":0,"unread":0,"revision":0}"#)
            case "manager":
                XCTAssertEqual(request.url?.query, "client=Qbittorrent")
                let state = operations.last == "pause" ? "Stoped" : "Downloading"
                return try authReply(request, 200, """
                    {"client":"Qbittorrent","read_only":\(readOnly),"items":[
                     {"id":"hash","client":"Transmission","identity":"other","type":"TV","tmdbid":42,"episode":"S01E03"},
                     {"id":"hash","client":"Qbittorrent","identity":"identity-1","type":"TV","tmdbid":42,
                     "episode":"S01E03","progress":38,"state":"\(state)"},
                     {"id":"blocked","client":"Qbittorrent","identity":"identity-2","type":"TV","tmdbid":42,"nomenu":true},
                     {"id":"unverified","client":"Qbittorrent","type":"TV","tmdbid":42}]}
                    """)
            case "pause", "resume":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONSerialization.jsonObject(with: requestBodyData(from: request))
                XCTAssertEqual(body as? [String: String], ["id":"hash", "client":"Qbittorrent", "identity":"identity-1"])
                operations.append(try XCTUnwrap(request.url?.lastPathComponent))
                return try authReply(request, 200, #"{"submitted":true}"#)
            default:
                XCTFail("Unexpected request")
                throw URLError(.badURL)
            }
        }
        await session.connect()
        await records.load(scope, session: session)
        let queue = records.queue
        let first = try XCTUnwrap(records.transfers.first)
        XCTAssertEqual(first.id, "identity-1")
        XCTAssertTrue(first.canToggleInFilm(session: session, queue: queue))
        XCTAssertTrue(records.transfers.dropFirst().allSatisfy { !$0.canToggleInFilm(session: session, queue: queue) })
        XCTAssertEqual(first.action, "pause")
        await queue.perform(first, session: session)
        let paused = try XCTUnwrap(records.transfers.first)
        XCTAssertEqual(paused.action, "resume")
        let stale = await queue.perform(first, session: session)
        XCTAssertFalse(stale)
        await queue.perform(paused, session: session)
        XCTAssertEqual(records.transfers.first?.action, "pause")
        readOnly = true
        await records.loadQueue(scope, session: session)
        XCTAssertFalse(first.canToggleInFilm(session: session, queue: queue))
        let denied = await queue.perform(first, session: session)
        XCTAssertFalse(denied)
        XCTAssertEqual(operations, ["pause", "resume"])
    }

    @MainActor
    func testFilmTasksRequestHistoryAndRenderWithoutPersonalActivity() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let loaded = expectation(description: "Load history in film tab")
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            XCTAssertEqual(url.path, "/api/v1/mobile/companion/activity")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(query.contains(URLQueryItem(name: "film", value: "MOV:9277")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "history", value: "1")))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            loaded.fulfill()
            return (response, Data("""
            {"items":[],"more":false,"issues":0,"unread":0,"revision":0,"history":[
             {"kind":"indexed","time":1797548622,"detail":"Jellyfin · The Sting (1973).mkv"},
             {"kind":"sorted","time":1797548519,"detail":"硬链接 · The Sting (1973).mkv"},
             {"kind":"submitted","time":1796735310,"detail":"The.Sting.1973.2160p.BluRay"}]}
            """.utf8))
        }
        let session = CompanionSession(api: api)
        let records = FilmTaskStore()
        let scope = FilmTaskStore.Scope(key: "MOV:9277", permissions: ["媒体整理"], activityTools: true)
        let controller = UIHostingController(rootView:
            FilmTaskList(session: session, scope: scope, records: records, originTaskID: nil) { _ in
                XCTFail("History must not open a personal task")
            }.task { await records.load(scope, session: session) })
        window.rootViewController = controller
        window.isHidden = false
        let result = await XCTWaiter.fulfillment(of: [loaded], timeout: 4)
        XCTAssertEqual(result, .completed)
        let phone = CGSize(width: 320, height: 1400)
        for _ in 0..<50 where controller.sizeThatFits(in: phone).height < 180 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(records.offersTasks(in: scope, subscribed: false, fromTask: false, selected: false))
        for width: CGFloat in [320, 402, 560] {
            let size = controller.sizeThatFits(in: CGSize(width: width, height: 1400))
            XCTAssertGreaterThan(size.height, 180)
            XCTAssertLessThanOrEqual(size.width, width + 1)
        }
    }

    @MainActor
    func testWatchedActivityUsesPersonalSettingsRatingsAndReadState() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel(); MockURLProtocol.requestHandler = nil }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let companion = CompanionSession(api: api)
        let settings = expectation(description: "Read movie preferences")
        let ratings = expectation(description: "Only get ratings when opening this record")
        let root = "/api/v1/mobile/companion/"
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            switch url.path {
            case root + "capabilities":
                return try authReply(request, 200, #"{"permissions":["订阅管理","我的媒体库"],"watchedActivity":true}"#)
            case root + "activity/watched":
                XCTAssertEqual(request.httpMethod, "GET")
                settings.fulfill()
                return try authReply(request, 200, #"{"enabled":true,"bound":true}"#)
            case root + "activity":
                XCTAssertTrue(url.query?.contains("watched=1") == true)
                if url.query?.contains("count=1") == true { return try authReply(request, 200, #"{"unread":0}"#) }
                XCTAssertTrue(url.query?.contains("tab=watched") == true)
                return try authReply(request, 200, """
                    {"items":[{"id":7,"revision":9,"unread":true,"title":"Movie","state":"watched",
                      "events":[{"kind":"watched","time":1,"detail":"Jellyfin"}]}],
                     "revision":9,"issues":0,"more":false,"unread":1}
                    """)
            case root + "activity/watched/7/ratings":
                XCTAssertEqual(request.httpMethod, "GET")
                ratings.fulfill()
                return try authReply(request, 200, #"{"ratings":[]}"#)
            case root + "activity/read":
                let body = try JSONSerialization.jsonObject(with: requestBodyData(from: request)) as? [String: Any]
                XCTAssertEqual(body?["watched"] as? Bool, true)
                XCTAssertEqual(body?["id"] as? Int, 7)
                return try authReply(request, 200, "{}")
            default:
                XCTFail("Unexpected request \(url.path)")
                return try authReply(request, 404, "{}")
            }
        }
        XCTAssertNil(companion.activityQuery([:])["watched"])
        await companion.connect()
        XCTAssertTrue(companion.watchedActivity)
        let page: InboxPage = try await api.companion("activity", query: companion.activityQuery(["tab": "watched"]))
        companion.observe(page)
        XCTAssertEqual(companion.unread, 1)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.rootViewController = UIHostingController(rootView: ActivitySettings(session: companion))
        window.isHidden = false
        await fulfillment(of: [settings], timeout: 4)
        let item = try XCTUnwrap(page.items.first)
        _ = try await companion.mark("read", item: item)
        XCTAssertEqual(companion.unread, 0)
        window.rootViewController = UIHostingController(rootView:
            TaskRecord(session: companion, initial: item, backTitle: nil, opened: false) {})
        await fulfillment(of: [ratings], timeout: 4)
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"permissions":["订阅管理","我的媒体库"]}"#) }
        await companion.connect()
        XCTAssertNil(companion.activityQuery([:])["watched"])
    }

    @MainActor
    func testReleaseAlertsArePersonalAndKeepThePremiereSeason() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel(); MockURLProtocol.requestHandler = nil }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let companion = CompanionSession(api: api)
        let page = """
        {"items":[],"revision":0,"unread":1,"issues":0,"more":false,"releaseUnread":["TV:41:3"],
         "releases":[{"id":"TV:41:3","date":"2026-12-26","unread":true,
         "film":{"type":"TV","tmdbid":"41","key":"TV:41","title":"Show","season":3}}]}
        """
        let preferences = expectation(description: "Reads personal opt-ins")
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            switch url.lastPathComponent {
            case "capabilities":
                return try authReply(request, 200, """
                    {"permissions":["订阅管理","资源搜索","探索"],"subscriptionSettings":true,"releaseAlerts":true}
                    """)
            case "releases":
                XCTAssertEqual(request.httpMethod, "GET")
                preferences.fulfill()
                return try authReply(request, 200, #"{"MOV":false,"TV":true}"#)
            case "activity":
                XCTAssertTrue(url.query?.contains("alerts=1") == true)
                return try authReply(request, 200, url.query?.contains("count=1") == true ? #"{"unread":0}"# : page)
            case "read":
                XCTAssertEqual(request.httpMethod, "POST")
                return try authReply(request, 200, #"{"batch":"test"}"#)
            default:
                XCTFail("Unexpected request \(url.path)")
                return try authReply(request, 404, "{}")
            }
        }
        XCTAssertNil(companion.activityQuery([:])["alerts"])
        await companion.connect()
        XCTAssertTrue(companion.releaseAlerts)
        let result: InboxPage = try await api.companion("activity", query: companion.activityQuery(["tab": "all"]))
        companion.observe(result)
        XCTAssertEqual(companion.unread, 1)
        let alert = try XCTUnwrap(result.releases?.first)
        XCTAssertEqual(alert.subtitle, "12 月 26 日 · 第 3 季开播")
        let subscription = SubscriptionRequest(film: alert.film, mediaID: try XCTUnwrap(alert.film.mediaID),
                                               season: alert.film.seasonNumber)
        XCTAssertEqual(subscription.season, 3)
        XCTAssertEqual(subscription.endpoint, "films/TV/41/subscription-settings")
        let batch = try await companion.mark("all", at: result.revision, releases: result.releaseUnread)
        XCTAssertEqual(batch, "test")
        XCTAssertEqual(companion.unread, 0)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.rootViewController = UIHostingController(rootView: ReleaseAlertSettings(session: companion))
        window.isHidden = false
        let loaded = await XCTWaiter.fulfillment(of: [preferences], timeout: 4)
        XCTAssertEqual(loaded, .completed)
    }

    @MainActor
    func testSubscriptionEditorLoadsWithPersonalTokenWithoutWriting() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        for kind in ["TV", "MOV"] {
            let loaded = expectation(description: "Load \(kind) settings")
            MockURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/api/v1/mobile/companion/films/\(kind)/41/subscription-settings")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
                XCTAssertEqual(request.httpMethod, "GET")
                loaded.fulfill()
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (response, Data("""
                {"options":{"quality":["4k","1080p","720p"],"source":["WEB"],"audio":["Atmos"],"rss":[],"search":[]},
                 "future":"","entries":[],"movieOwned":true,
                 "seasons":[{"number":1,"total":6,"owned":[1,2,3,4,5,6]},{"number":2,"total":6,"owned":[1,2,3]},
                 {"number":3,"total":6,"owned":[]},{"number":4,"total":6,"owned":[]},{"number":5,"total":6,"owned":[]}]}
                """.utf8))
            }
            let film = try JSONDecoder().decode(CompanionFilm.self, from: Data("""
            {"key":"\(kind):41","tmdbid":"41","type":"\(kind)","title":"\(kind == "TV" ? "流人" : "教父")"}
            """.utf8))
            window.overrideUserInterfaceStyle = kind == "TV" ? .dark : .light
            let presentation = SubscriptionPresentationState()
            let request = SubscriptionRequest(film: film, mediaID: "41", season: 2)
            window.rootViewController = UIHostingController(rootView:
                SubscriptionPresentation(request: request, session: CompanionSession(api: api), state: presentation))
            window.isHidden = false
            let result = await XCTWaiter.fulfillment(of: [loaded], timeout: 4)
            XCTAssertEqual(result, .completed)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNotNil(request.draft)
            let modal = try XCTUnwrap(window.rootViewController?.presentedViewController)
            let view = try XCTUnwrap(modal.view)
            XCTAssertGreaterThan(view.bounds.height, 200)
            let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Subscription-\(kind)"
            attachment.lifetime = .keepAlways
            add(attachment)
            presentation.showing = nil
            for _ in 0..<50 where window.rootViewController?.presentedViewController != nil {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertNil(window.rootViewController?.presentedViewController)
            window.rootViewController = nil
        }
    }

    @MainActor
    func testDoubanWishPreview() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: URLSession(configuration: config), token: "personal", fallbackToken: "shared")
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/v1/mobile/companion/douban-wish")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            if request.httpMethod == "GET" {
                return (response, Data("""
                {"revision":"sample","configured":true,"warning":"","interval":"1","days":"2",
                 "choices":{"source":["Blu-ray","WEB-DL","REMUX"],"hdr":["Dolby Vision","HDR10+","HDR10"],"audio":["TrueHD","DTS-HD MA","Atmos"]},
                 "preferences":{"enabled":true,
                  "film":{"target":"2160","fallback":"wait","library":"skip","source":["Blu-ray"],"hdr":["Dolby Vision","HDR10+"],"audio":["TrueHD","DTS-HD MA"]},
                  "tv":{"target":"1080","fallback":"lower","library":"skip","source":["WEB-DL"],"hdr":["HDR10+"],"audio":["Atmos"]}}}
                """.utf8))
            }
            let data = try requestBodyData(from: request)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["action"] as? String, "preview")
            XCTAssertNil(body["confirm"])
            return (response, Data("""
            {"status":"take","title":"会选择 4K · Blu-ray","reason":"符合目标分辨率，命中 3 项版本偏好。",
             "items":[{"title":"4K · Blu-ray","chosen":true,"size":"48.6 GB","details":"Dolby Vision · TrueHD · Atmos"}]}
            """.utf8))
        }
        let prefs: WishSettings = try await api.companion("douban-wish")
        let sample: WishSample = try await api.companion("douban-wish", body: [
            "action": "preview", "preferences": prefs.preferences.payload, "kind": "film", "scene": "all"
        ])
        XCTAssertEqual(sample.items.first?.chosen, true)
    }

    @MainActor
    func testFilmographyRequiresPersonIDPermissionAndServerSupport() async throws {
        for invalid in ["", "0", "-1", "name:Ford", "3/4", "12345678901234"] {
            let credit = FilmCatalog.Credit(id: invalid, name: "Actor", role: "actor", image: nil, character: nil)
            XCTAssertNil(credit.personID)
            XCTAssertNil(FilmographySheet.Person(credit))
        }
        for role in ["actor", "creator"] {
            let credit = FilmCatalog.Credit(id: "45", name: "A", role: role, image: nil, character: nil)
            XCTAssertEqual(credit.personID, 45)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: URLSession(configuration: config), token: "personal")
        let session = CompanionSession(api: api)
        defer { MockURLProtocol.requestHandler = nil }
        for (body, allowed, profile) in [
            (#"{"permissions":["探索"],"filmography":true,"personProfile":true}"#, true, true),
            (#"{"permissions":["探索"],"filmography":true}"#, true, false),
            (#"{"permissions":["探索"]}"#, false, false),
            (#"{"permissions":["我的媒体库"],"filmography":true,"personProfile":true}"#, false, false),
        ] {
            MockURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/api/v1/mobile/companion/capabilities")
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (response, Data(body.utf8))
            }
            await session.connect()
            XCTAssertEqual(session.canBrowsePeople, allowed)
            XCTAssertEqual(session.canReadPersonProfile, profile)
        }
    }

    @MainActor
    func testFilmographyProfileUsesCreditIdentityAndIgnoresUnrelatedOrUnavailableData() async throws {
        let credit = FilmCatalog.Credit(id: "45", name: "成龙", role: "actor", image: "/face.jpg", character: "Role")
        let entry = try XCTUnwrap(FilmographySheet.Person(credit))
        XCTAssertEqual(entry.link.absoluteString, "https://www.themoviedb.org/person/45")
        XCTAssertEqual(entry.name, "成龙")
        XCTAssertEqual(entry.image, "/face.jpg")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: URLSession(configuration: config), token: "personal")
        defer { MockURLProtocol.requestHandler = nil }
        for (status, body, expected) in [
            (200, #"{"id":"45","biography":"简介","image":""}"#, "简介"),
            (200, #"{"id":"46","biography":"另一个人"}"#, nil),
            (503, #"{"msg":"暂时无法读取人物简介"}"#, nil),
        ] {
            MockURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/api/v1/mobile/companion/discover/people/45/profile")
                XCTAssertNil(url.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
                XCTAssertFalse(request.httpShouldHandleCookies)
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (response, Data(body.utf8))
            }
            let result = await entry.profile(using: api)
            XCTAssertEqual(result?.biography, expected)
        }
    }

    @MainActor
    func testFilmographyKeepsRowsAndRetriesTheSamePage() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: URLSession(configuration: config), token: "personal", fallbackToken: "shared")
        defer { MockURLProtocol.requestHandler = nil }
        let movie = #"{"key":"MOV:8","tmdbid":"8","type":"MOV","title":"A","year":"2024","role":"Lead"}"#
        let other = #"{"key":"MOV:9","tmdbid":"9","type":"MOV","title":"B","role":"Director"}"#
        func respond(_ kind: String, _ page: Int, _ status: Int, _ body: String) {
            MockURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/api/v1/mobile/companion/discover/people/45")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
                XCTAssertFalse(request.httpShouldHandleCookies)
                XCTAssertEqual(request.httpMethod, "GET")
                let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertTrue(params.contains(URLQueryItem(name: "kind", value: kind)))
                XCTAssertTrue(params.contains(URLQueryItem(name: "page", value: String(page))))
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (response, Data(body.utf8))
            }
        }
        let movies = FilmographyResults()
        respond("MOV", 1, 200, #"{"items":[\#(movie)],"more":true}"#)
        await movies.loadNext(api, personID: 45, kind: "MOV")
        XCTAssertEqual(movies.items.first?.role, "Lead")
        XCTAssertEqual(movies.items.first?.released, "2024")
        respond("MOV", 2, 503, #"{"msg":"暂时无法读取人物作品"}"#)
        await movies.loadNext(api, personID: 45, kind: "MOV")
        XCTAssertTrue(movies.failed)
        XCTAssertEqual(movies.nextPage, 2)
        XCTAssertEqual(movies.items.map(\.id), ["MOV:8"])
        movies.retry()
        respond("MOV", 2, 200, #"{"items":[\#(movie),\#(other)],"more":false}"#)
        await movies.loadNext(api, personID: 45, kind: "MOV")
        XCTAssertEqual(movies.items.map(\.id), ["MOV:8", "MOV:9"])
        XCTAssertEqual(movies.items.last?.role, "Director")
        XCTAssertNil(movies.nextPage)
        let shows = FilmographyResults()
        respond("TV", 1, 200, #"{"items":[],"more":false}"#)
        await shows.loadNext(api, personID: 45, kind: "TV")
        XCTAssertTrue(shows.items.isEmpty)
        XCTAssertFalse(shows.failed)
        XCTAssertNil(shows.nextPage)
    }

    @MainActor
    func testDiscoveryChecksIdentityWithoutCredentials() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let txt = ["id": "0123456789abcdef", "host": "row9-0123456789abcdef.local",
                   "port": "3000", "scheme": "http", "url": "https://media.example:8443/path"]
        let item = try XCTUnwrap(NearbyServer(name: "影院", txt: txt))
        defer { MockURLProtocol.requestHandler = nil }
        for id in [item.id, "another-server"] {
            MockURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.absoluteString, "https://media.example:8443/path/api/web/discovery")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(request.httpBody)
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (response, try JSONEncoder().encode(["id": id]))
            }
            let matches = await item.matchesPreferred(configuration: config)
            XCTAssertEqual(matches, item.id == id)
        }
    }

    @MainActor
    func testFavoriteHeartReadsBothDirectionsAndKeepsMovieAndSeriesSeparate() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: URLSession(configuration: config), token: "personal", fallbackToken: "shared")
        let row = #"{"key":"MOV:51","tmdbid":"51","type":"MOV","title":"Film","item_id":"jf51"}"#
        let movie = try JSONDecoder().decode(CompanionFilm.self, from: Data(row.utf8))
        let tv = try JSONDecoder().decode(CompanionFilm.self, from: Data(row.replacingOccurrences(of: "MOV", with: "TV").utf8))
        let store = FilmFavorites()
        defer { MockURLProtocol.requestHandler = nil }
        for (included, action) in [(true, "read"), (false, "unsave"), (true, "save"), (false, "read")] {
            MockURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/api/v1/mobile/companion/favorites")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
                XCTAssertEqual(request.httpMethod, action == "read" ? "GET" : "POST")
                if action != "read" {
                    let body = try JSONSerialization.jsonObject(with: requestBodyData(from: request)) as? [String: Any]
                    XCTAssertEqual(body?["action"] as? String, action)
                    XCTAssertEqual(body?["key"] as? String, "MOV:51")
                    XCTAssertEqual(body?["revision"] as? String, "scope")
                }
                let payload = #"{"revision":"scope","saved":[\#(included ? row : "")]}"#
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (response, Data(payload.utf8))
            }
            if action == "read" { await store.reload(api) } else { await store.toggle(movie, api: api) }
            XCTAssertTrue(store.ready)
            XCTAssertEqual(store.entry(movie) != nil, included)
            XCTAssertNil(store.entry(tv))
            MockURLProtocol.requestHandler = { _ in
                XCTFail("A stale context menu must not invert a newer favorite state.")
                throw URLError(.badServerResponse)
            }
            await store.toggle(movie, api: api, expectingSaved: !included)
            XCTAssertTrue(store.ready)
            XCTAssertEqual(store.entry(movie) != nil, included)
        }
    }

    @MainActor
    func testTitleLogoCacheWarmsAfterTimeoutAndIsolatesCopiesAndSessions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let url = try XCTUnwrap(URL(string: "https://media.example/mediaserver/image?item_id=a&image_type=Logo&tag=v1"))
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let cache = CompanionSession(api: api).filmLogos
        let pixels = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 20)).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 48, height: 20))
        }
        let requested = expectation(description: "Single authorized image request")
        requested.assertForOverFulfill = true
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url, url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            requested.fulfill()
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                        headerFields: ["Content-Type": "image/png"]))
            return (response, pixels)
        }
        var first = FilmLogoChoice(key: "a", cached: nil)
        first.finish(nil, now: first.deadline)
        async let pending = cache.load(url, for: "a", using: api)
        let another = await cache.load(url, for: "a", using: api)
        let image = await pending
        first.finish(image)
        XCTAssertTrue(first.ready && first.image == nil)
        XCTAssertNotNil(another)
        XCTAssertTrue(cache.cached("a") === another)
        XCTAssertNil(cache.cached("b"))
        XCTAssertNil(cache.cached("a", url: url.appending(queryItems: [.init(name: "rev", value: "2")])))
        XCTAssertNil(CompanionSession(api: api).filmLogos.cached("a"))
        cache.forget("a")
        XCTAssertNil(cache.cached("a"))
        let result = await XCTWaiter.fulfillment(of: [requested], timeout: 2)
        XCTAssertEqual(result, .completed)
    }

    @MainActor
    func testJellyfinFilmUsesItsOwnCopyAndVersionedArtwork() async throws {
        try await checkLibraryArtwork(kind: "MOV", failLogo: false)
    }

    @MainActor
    func testSeriesFallsBackToOnlineLogoWithoutChangingBackdrop() async throws {
        try await checkLibraryArtwork(kind: "TV", failLogo: true)
    }

    @MainActor
    private func checkLibraryArtwork(kind: String, failLogo: Bool) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let session = CompanionSession(api: api)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let loaded = expectation(description: "Versioned Jellyfin artwork")
        let requested = expectation(description: "External supplements")
        let logo = expectation(description: "Authenticated title logo")
        let fallback = XCTestExpectation(description: "Optional TMDB logo")
        let pixels = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            switch url.path {
            case "/api/v1/mobile/companion/capabilities":
                return (response, Data(#"{"permissions":["我的媒体库"],"libraryMetadata":true}"#.utf8))
            case "/api/v1/mobile/companion/films/\(kind)/42/info":
                requested.fulfill()
                return (response, Data("""
                {"title":"Remote","backdrop":"https://image.tmdb.org/t/p/w780/other.jpg","logo":"/tmdb/logo?kind=\(kind)&id=42"}
                """.utf8))
            case "/api/v1/mobile/companion/films/\(kind)/42/library":
                XCTAssertTrue(url.query?.contains("metadata=1") == true)
                XCTAssertTrue(url.query?.contains("item=copy2") == true)
                return (response, Data("""
                {"local":true,"complete":true,"versions":[],"episodes":{},"item_id":"copy2","media_server":"jellyfin",
                 "metadata":{"title":"自定片名","etag":"v2","backdrop":"/mediaserver/image?item_id=copy2&image_type=Backdrop&tag=art2",
                 "logo":"/mediaserver/image?item_id=copy2&image_type=Logo&tag=logo2"}}
                """.utf8))
            case "/mediaserver/image", "/tmdb/logo":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
                if url.path == "/tmdb/logo" {
                    XCTAssertTrue(failLogo)
                    XCTAssertEqual(url.query, "kind=\(kind)&id=42")
                    fallback.fulfill()
                } else if url.query?.contains("image_type=Logo") == true {
                    XCTAssertEqual(url.query, "item_id=copy2&image_type=Logo&tag=logo2")
                    logo.fulfill()
                    if failLogo { return (response, Data()) }
                } else {
                    XCTAssertTrue(url.query?.contains("tag=art2") == true)
                    loaded.fulfill()
                }
                return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                      headerFields: ["Content-Type": "image/png"])), pixels)
            default:
                XCTFail("Unexpected request for \(url.path)")
                return (response, Data())
            }
        }
        await session.connect()
        XCTAssertTrue(session.libraryMetadata)
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data("""
        {"key":"\(kind):42","tmdbid":"42","title":"Seed","type":"\(kind)","item_id":"copy2","media_server":"jellyfin",
         "backdrop":"https://image.tmdb.org/t/p/w780/seed.jpg"}
        """.utf8))
        let host = UIHostingController(rootView: MovieSheet(session: session, film: film))
        window.rootViewController = host
        window.isHidden = false
        let waits = [loaded, requested, logo] + (failLogo ? [fallback] : [])
        let result = await XCTWaiter.fulfillment(of: waits, timeout: 4)
        XCTAssertEqual(result, .completed)
    }

    @MainActor
    func testFilmSummaryKeepsLibraryBackdropAfterCatalogArrives() async throws {
        try await checkSummaryBackdrop(source: "/mediaserver/image")
    }

    @MainActor
    func testFilmSummaryKeepsSearchBackdropAfterCatalogArrives() async throws {
        try await checkSummaryBackdrop(source: "/search.jpg")
    }

    @MainActor
    func testFilmSummaryUsesCatalogIfBackdropFailsOrIsAbsent() async throws {
        try await checkSummaryBackdrop(source: "/mediaserver/image", fail: true)
        try await checkSummaryBackdrop(source: nil)
    }

    @MainActor
    private func checkSummaryBackdrop(source: String?, fail: Bool = false) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")), session: session)
        var row = ["key": "MOV:671", "title": "Film", "type": "MOV", "tmdbid": "671"]
        if source == "/mediaserver/image" {
            row["media_server"] = "jellyfin"
            row["item_id"] = "abc"
        } else {
            row["backdrop"] = source
        }
        let film = try JSONDecoder().decode(CompanionFilm.self, from: JSONSerialization.data(withJSONObject: row))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        let primary = XCTestExpectation(description: "Initial backdrop")
        primary.assertForOverFulfill = true
        let details = XCTestExpectation(description: "Independent catalog request")
        let replacement = XCTestExpectation(description: "Catalog backdrop")
        replacement.isInverted = source != nil && !fail
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/films/MOV/671/info") {
                details.fulfill()
                let json = #"{"backdrop":"https://image.tmdb.org/t/p/w1280/other.jpg","overview":"Details","genres":["Fantasy"]}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }
            if url.path == source {
                if source == "/mediaserver/image" { XCTAssertTrue(url.query?.contains("image_type=Backdrop") == true) }
                primary.fulfill()
                if fail {
                    return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
                }
            } else if url.path == "/tmdb/image" {
                replacement.fulfill()
            } else {
                XCTFail("Unexpected request for \(url.path)")
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/png"])!
            return (response, image)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            session.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        window.rootViewController = UIHostingController(rootView:
            MovieSheet(session: CompanionSession(api: api), film: film))
        window.isHidden = false
        let expectations = source == nil ? [details, replacement] : [primary, details, replacement]
        let result = await XCTWaiter.fulfillment(of: expectations, timeout: 1.5)
        XCTAssertEqual(result, .completed)
    }

    @MainActor
    func testSwitchingToDoubanOnlyReplacesTheOnlineSearchResults() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel(); MockURLProtocol.requestHandler = nil }
        let library = expectation(description: "local query stays cached")
        library.assertForOverFulfill = true
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            if url.lastPathComponent == "capabilities" {
                return try authReply(request, 200, #"{"permissions":["资源搜索","我的媒体库"],"unifiedSearch":true}"#)
            }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if query.contains(URLQueryItem(name: "scope", value: "library")) {
                library.fulfill()
                return try authReply(request, 200, #"{"items":[{"key":"local:1","title":"Local","type":"MOV"}]}"#)
            }
            let douban = query.contains(URLQueryItem(name: "source", value: "douban"))
            let mid = douban ? "DB:26184352" : "327528"
            return try authReply(request, 200, """
                {"items":[{"key":"MOV:\(mid)","tmdbid":"\(mid)","title":"Born to Be Blue","type":"MOV"}]}
                """)
        }
        let client = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
                                      session: transport, token: "personal")
        let session = CompanionSession(api: client)
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "test")
        search.text = "born to be blue"
        await search.search()
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:327528")])
        search.provider = .douban
        XCTAssertTrue(search.filtered(.online).isEmpty)
        await search.search()
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:DB:26184352")])
        XCTAssertEqual(search.filtered(.library).map(\.id), [.film("local:1")])
        await fulfillment(of: [library], timeout: 1)
    }

    @MainActor
    func testFullRecentSearchListScrollsBelowFixedActions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        let suite = "Row9.Recents." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "capabilities")
            return try authReply(request, 200, #"{"permissions":["资源搜索"]}"#)
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
                                   session: transport, token: "personal")
        let session = CompanionSession(api: api)
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "qa", defaults: defaults)
        for index in 1...10 {
            search.text = "Film \(index)"
            search.remember()
        }
        search.reset()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        // Reserve room for the keyboard so even the four recent rows and disclosure need to scroll.
        let host = UIHostingController(rootView: GlobalSearchView(store: search, hideKeyboard: {})
            .frame(height: 240).frame(maxHeight: .infinity, alignment: .top))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()

        func firstScroll(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for child in view.subviews {
                if let scroll = firstScroll(in: child) { return scroll }
            }
            return nil
        }
        let list = try XCTUnwrap(firstScroll(in: host.view))
        XCTAssertGreaterThan(list.contentSize.height, list.bounds.height)
        // The title and both actions have a full tap target outside the scrolling rows.
        XCTAssertGreaterThanOrEqual(list.convert(list.bounds, to: host.view).minY - host.view.safeAreaInsets.top, 44)
    }

    @MainActor
    func testGlobalSearchGroupsAndPagesPersonalTasksWithoutStartingResourceSearch() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
                                   session: URLSession(configuration: config), token: "personal", fallbackToken: "shared")
        let session = CompanionSession(api: api)
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            let json: String
            switch url.path {
            case "/api/v1/mobile/companion/capabilities":
                json = #"{"permissions":["资源搜索","我的媒体库","下载管理"],"unifiedSearch":true}"#
            case "/api/v1/mobile/companion/activity":
                XCTAssertTrue(query.contains(URLQueryItem(name: "q", value: "哈利波特")))
                XCTAssertTrue(query.contains(URLQueryItem(name: "tab", value: "all")))
                if query.contains(URLQueryItem(name: "before", value: "51")) {
                    json = #"{"revision":51,"issues":0,"unread":1,"more":false,"items":[{"id":2,"title":"B","state":"ready","revision":50,"type":"TV","unread":false,"events":[]}]}"#
                } else {
                    json = #"{"revision":51,"issues":0,"unread":1,"more":true,"items":[{"id":1,"title":"A","state":"ready","revision":51,"type":"MOV","unread":true,"events":[]}]}"#
                }
            case "/api/v1/search/films":
                XCTAssertTrue(query.contains(URLQueryItem(name: "q", value: "哈利波特")))
                json = query.contains(URLQueryItem(name: "scope", value: "library"))
                    ? #"{"items":[{"key":"MOV:1","type":"MOV","title":"A"}]}"#
                    : #"{"items":[{"key":"MOV:1","type":"MOV","title":"A"},{"key":"TV:2","type":"TV","title":"B"}]}"#
            default:
                XCTFail("Unexpected request \(url.path)")
                json = "{}"
            }
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(json.utf8))
        }
        defer { MockURLProtocol.requestHandler = nil }
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "qa")
        search.text = " 哈利波特 "
        await search.search()
        XCTAssertEqual(search.filtered(.library).map(\.id), [.film("MOV:1")])
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("TV:2")])
        XCTAssertEqual(search.filtered(.activity).map(\.id), [.task(1)])
        search.scope = .online
        XCTAssertEqual(search.filtered(.online).count, 2)
        search.scope = .activity
        await search.load(.activity, more: true)
        XCTAssertEqual(search.filtered(.activity).map(\.id), [.task(1), .task(2)])
        XCTAssertNil(search.groups[.activity]?.cursor)
        search.mediaType = "TV"
        XCTAssertEqual(search.filtered(.activity).map(\.id), [.task(2)])
        search.reset()
        XCTAssertTrue(search.groups.isEmpty)
        XCTAssertNil(search.scope)
    }

    @MainActor
    func testActivityOnlySearchAndCancellation() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
                                   session: URLSession(configuration: config), token: "personal")
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let json: String
            if url.path.hasSuffix("/capabilities") {
                json = #"{"permissions":["媒体整理"],"unifiedSearch":true}"#
            } else {
                XCTAssertEqual(url.path, "/api/v1/mobile/companion/activity")
                XCTAssertTrue(url.query?.contains("q=S01E08") == true)
                json = #"{"items":[],"revision":1,"issues":0,"unread":0,"more":false}"#
            }
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(json.utf8))
        }
        defer { MockURLProtocol.requestHandler = nil }
        let session = CompanionSession(api: api)
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "qa")
        XCTAssertEqual(search.sources, [.activity])
        search.text = "S01"
        let obsolete = Task { await search.search() }
        await Task.yield()
        search.text = "S01E08"
        await search.search()
        await obsolete.value
        XCTAssertEqual(search.groups[.activity]?.pages, 1)
        XCTAssertNil(search.groups[.library])
        XCTAssertNil(search.groups[.online])
        search.text = ""
        await search.search()
        XCTAssertTrue(search.groups.isEmpty)
    }

    @MainActor
    func testSearchMergesIdenticalFailuresAndRetriesOnlyThoseSources() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel(); MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            if url.lastPathComponent == "capabilities" {
                return try authReply(request, 200, #"{"permissions":["资源搜索","我的媒体库","订阅管理"],"unifiedSearch":true}"#)
            }
            if url.query?.contains("scope=online") == true {
                return try authReply(request, 200, #"{"items":[{"key":"MOV:1","type":"MOV","title":"Local"}]}"#)
            }
            throw URLError(.notConnectedToInternet)
        }
        let client = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
                                      session: transport, token: "personal")
        let session = CompanionSession(api: client)
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "test")
        search.text = "Local"
        await search.search()
        XCTAssertEqual(search.feedback.count, 1)
        let issue = try XCTUnwrap(search.feedback.first)
        XCTAssertEqual(issue.sources, [.library, .activity])
        XCTAssertEqual(issue.label(visibleCount: 3), "片库、动态 · 网络未连接")
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:1")])
        MockURLProtocol.requestHandler = { request in
            XCTAssertFalse(request.url?.query?.contains("scope=online") == true)
            return try authReply(request, 200, #"{"items":[],"revision":2,"more":false,"issues":0,"unread":0}"#)
        }
        await search.refresh(retrying: issue)
        XCTAssertTrue(search.feedback.isEmpty)
        XCTAssertTrue(search.groups.values.allSatisfy { $0.pages == 1 && $0.loading == nil })
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:1")])
    }

    @MainActor
    func testSearchFailedAppendRetriesTheSamePageOnce() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel(); MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            if request.url?.lastPathComponent == "capabilities" {
                return try authReply(request, 200, #"{"permissions":["资源搜索"],"unifiedSearch":true}"#)
            }
            if request.url?.query?.contains("page=2") == true { throw URLError(.timedOut) }
            return try authReply(request, 200, #"{"items":[{"key":"MOV:1","type":"MOV","title":"One"}],"more":true}"#)
        }
        let client = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
                                      session: transport, token: "personal")
        let session = CompanionSession(api: client)
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "test")
        search.text = "Film"
        await search.search()
        await search.load(.online, more: true)
        let issue = try XCTUnwrap(search.feedback.first)
        XCTAssertEqual(issue.label(visibleCount: 1), "连接超时")
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:1")])
        MockURLProtocol.requestHandler = { request in
            XCTAssertTrue(request.url?.query?.contains("page=2") == true)
            return try authReply(request, 200, #"{"items":[{"key":"MOV:2","type":"MOV","title":"Two"}],"more":false}"#)
        }
        await search.refresh(retrying: issue)
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:1"), .film("MOV:2")])
        XCTAssertNil(search.groups[.online]?.cursor)
        XCTAssertEqual(search.groups[.online]?.failedAppend, false)
        XCTAssertTrue(search.feedback.isEmpty)
    }

    @MainActor
    func testLateSearchFailureCannotReplaceTheNewQuery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel(); MockURLProtocol.requestHandler = nil }
        let started = expectation(description: "First search is in flight")
        let finish = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            if request.url?.lastPathComponent == "capabilities" {
                return try authReply(request, 200, #"{"permissions":["资源搜索"],"unifiedSearch":true}"#)
            }
            if request.url?.query?.contains("q=first") == true {
                started.fulfill()
                _ = finish.wait(timeout: .now() + 3)
                throw URLError(.timedOut)
            }
            return try authReply(request, 200, #"{"items":[{"key":"MOV:2","type":"MOV","title":"Second"}]}"#)
        }
        let client = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
                                      session: transport, token: "personal")
        let session = CompanionSession(api: client)
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "test")
        search.text = "first"
        let old = Task { await search.search() }
        await fulfillment(of: [started], timeout: 2)
        search.text = "second"
        finish.signal()
        await old.value
        XCTAssertNil(search.groups[.online]?.error)
        XCTAssertTrue(search.feedback.isEmpty)
        await search.search()
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:2")])
    }

    @MainActor
    func testSearchKeepsOnlineResultsIfInboxFailsAndSkipsInactiveSources() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = CompanionSession(api: NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://search.example.com")),
            session: URLSession(configuration: config), token: "personal"))
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let status: Int
            let json: String
            switch url.path {
            case "/api/v1/mobile/companion/capabilities":
                status = 200
                json = #"{"permissions":["订阅管理","资源搜索"],"unifiedSearch":true}"#
            case "/api/v1/search/films":
                XCTAssertTrue(url.query?.contains("scope=online") == true)
                status = 200
                json = #"{"items":[{"key":"MOV:7","type":"MOV","title":"Only match"}]}"#
            case "/api/v1/mobile/companion/activity":
                status = 503
                json = "{}"
            default:
                XCTFail("Unexpected request \(url.path)")
                status = 404
                json = "{}"
            }
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)), Data(json.utf8))
        }
        defer { MockURLProtocol.requestHandler = nil }
        await session.connect()
        let search = GlobalSearchStore(session: session, username: "demo")
        search.text = "Only"
        search.scope = .online
        await search.search()
        XCTAssertNil(search.groups[.activity])
        search.scope = nil
        await search.search()
        XCTAssertNotNil(search.groups[.activity]?.error)
        XCTAssertNil(search.groups[.activity]?.loading)
        XCTAssertEqual(search.filtered(.online).map(\.id), [.film("MOV:7")])
        XCTAssertNil(search.groups[.library])
    }

    @MainActor
    func testHomeLayoutSyncRequiresAccessAndDoesNotChangeDensityOrWriteThroughOnFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal", fallbackToken: "shared")
        let session = CompanionSession(api: api)
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"permissions":[],"homeLayout":true}"#) }
        await session.connect()
        XCTAssertFalse(session.canSyncHome)
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"permissions":["探索"]}"#) }
        await session.connect()
        XCTAssertFalse(session.canSyncHome)
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"permissions":["探索"],"homeLayout":true}"#) }
        await session.connect()
        XCTAssertTrue(session.canSyncHome)
        let store = session.homeLayout
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/companion/discover/layout")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            XCTAssertFalse(request.httpShouldHandleCookies)
            if request.httpMethod == "GET" {
                return try authReply(request, 200, """
                    {"order":["recent","continue","festival","trending","because_watched","high_rated","saved"],
                     "hidden":["festival"],"revision":"viewer"}
                    """)
            }
            let data = try requestBodyData(from: request)
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["order", "hidden", "revision"])
            XCTAssertEqual(body["revision"] as? String, "viewer")
            XCTAssertEqual(body["hidden"] as? [String], ["festival", "saved"])
            XCTAssertEqual((body["order"] as? [String])?.first, "continue")
            return try authReply(request, 200, String(decoding: data, as: UTF8.self))
        }
        await store.load()
        XCTAssertEqual(store.layout.visible.first, .recent)
        XCTAssertFalse(store.layout.visible.contains(.festival))
        var draft = store.layout
        draft.move(.resume, by: -1)
        draft.hidden.insert(.saved)
        try await store.save(draft, sync: true)
        XCTAssertEqual(store.layout, draft)
        MockURLProtocol.requestHandler = { try authReply($0, 409, "{}") }
        do {
            try await store.save(HomeLayout(), sync: true)
            XCTFail("A rejected layout must not be applied")
        } catch {}
        XCTAssertEqual(store.layout, draft)
        await store.load()
        XCTAssertTrue(store.loadFailed)
        XCTAssertEqual(store.layout, draft)
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"order":["saved"],"hidden":[],"revision":"viewer"}"#) }
        await store.load()
        XCTAssertTrue(store.loadFailed)
        XCTAssertEqual(store.layout, draft)
    }

    func testShelfFiltersAreSentOnEveryPageAndNeverLeakIntoOnlineSearch() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let client = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                      session: transport, token: "personal")
        let filter = ShelfFilters(lossless: true, resolution: .fhd, copies: true, kind: "movie",
                                  chinese: .missing, effect: "hdr")
        var parameters = filter.parameters
        parameters["sort"] = ShelfSort.year.rawValue
        parameters["unexpected"] = "ignored"
        for page in 1...3 {
            let library = page != 3
            MockURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                var expected = ["page": String(page), "q": "film", "source": "tmdb", "scope": library ? "library" : "online"]
                if library {
                    expected.merge(["sort": "year", "type": "movie", "copies": "true", "resolution": "1080p",
                                    "subtitles": "no", "effect": "hdr", "lossless_surround": "true"]) { $1 }
                }
                XCTAssertEqual(Set(fields), Set(expected.map { URLQueryItem(name: $0.key, value: $0.value) }))
                return try authReply(request, 200, #"{"items":[]}"#)
            }
            _ = try await client.searchFilms("film", library: library, page: page, filters: parameters)
        }
    }

    func testSharedFilmSearchUsesPersonalSessionAndGroupsByMediaType() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com/base/")),
            session: URLSession(configuration: configuration), token: "personal", fallbackToken: "shared")
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/base/api/v1/search/films")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            XCTAssertFalse(request.httpShouldHandleCookies)
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(fields.contains(URLQueryItem(name: "q", value: "哈利波特")))
            let local = fields.contains(URLQueryItem(name: "scope", value: "library"))
            let data = Data((local ? """
                {"items":[{"key":"MOV:1","title":"Harry Potter","type":"MOV"}],"total":1,"fallback":true}
                """ : """
                {"items":[{"key":"MOV:1","title":"哈利波特","type":"MOV"},{"key":"TV:1","title":"A","type":"TV"}],"more":true}
                """).utf8)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }
        let shelf = try await client.searchFilms("哈利波特", library: true, page: 1)
        let online = try await client.searchFilms("哈利波特", library: false, page: 1)
        XCTAssertEqual(shelf.total, 1)
        XCTAssertNotNil(shelf.notice)
        XCTAssertEqual(online.more, true)
        let groups = FilmGroups(owned: shelf.items, results: online.items, filter: "all")
        XCTAssertEqual(groups.owned.map(\.id), ["MOV:1"])
        XCTAssertEqual(groups.results.map(\.id), ["TV:1"])
    }

    func testMakeFormRequestUsesNastoolTokenHeaderAndEncodedBody() throws {
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com/nastool/")),
            token: "jwt-token"
        )

        let request = try client.makeFormRequest(
            path: "/api/v1/download/info",
            fields: ["ids": "abc 123", "empty": nil]
        )

        XCTAssertEqual(request.url?.absoluteString, "https://nas.example.com/nastool/api/v1/download/info")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "jwt-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded; charset=utf-8")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        XCTAssertEqual(String(data: try XCTUnwrap(request.httpBody), encoding: .utf8), "ids=abc%20123")
    }

    func testMakeWebSocketRequestUsesWebSocketSchemeBasePathAndToken() throws {
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com/nastool/")),
            token: "jwt-token"
        )

        let request = try client.makeWebSocketRequest(path: "/api/v1/mobile/downloads/ws")

        XCTAssertEqual(request.url?.absoluteString, "wss://nas.example.com/nastool/api/v1/mobile/downloads/ws")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "jwt-token")
    }

    func testMakeWebSocketRequestMapsHttpToWs() throws {
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "http://nas.example.com")),
            token: "jwt-token"
        )

        let request = try client.makeWebSocketRequest(path: "/api/v1/mobile/downloads/ws")

        XCTAssertEqual(request.url?.scheme, "ws")
    }

    func testFetchDownloadHistoryPostsFirstPage() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/download/history")
            XCTAssertEqual(String(data: try requestBodyData(from: request), encoding: .utf8), "page=1")

            let data = Data("""
            {
              "code": 0,
              "Items": [
                {
                  "id": "278",
                  "title": "Movie",
                  "type": "MOV",
                  "date": "2026-06-29 16:40:00"
                }
              ]
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchDownloadHistory(page: 1)

        XCTAssertEqual(response.items.first?.id, "278")
    }

    func testLoginPostsCredentialsAndDecodesResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/user/login")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(String(data: try requestBodyData(from: request), encoding: .utf8), "password=p%40ss&username=admin")

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "data": {
                "token": "jwt-token",
                "apikey": "api-key",
                "userinfo": {
                  "userid": "8",
                  "username": "admin",
                  "userpris": ["admin"]
                }
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let login = try await client.login(username: "admin", password: "p@ss")

        XCTAssertEqual(login.data.token, "jwt-token")
        XCTAssertEqual(login.data.apiKey, "api-key")
        XCTAssertEqual(login.data.user.id, "8")
    }

    func testFetchMediaCandidatesPostsKeywordAndTMDBSource() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/search")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "jwt-token")
            XCTAssertEqual(String(data: try requestBodyData(from: request), encoding: .utf8), "keyword=Arrival&searchtype=tmdb")

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "data": {
                "result": [
                  {
                    "id": 101,
                    "title": "Arrival",
                    "type": "电影",
                    "tmdb_id": 101
                  }
                ]
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchMediaCandidates(keyword: "Arrival", source: "tmdb")

        XCTAssertEqual(response.result.map(\.title), ["Arrival"])
    }

    @MainActor
    func testEpisodeSearchKeepsReceiptsSeparateFromSeasonAndOtherEpisodes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"TV:42","tmdbid":"42","title":"Show","type":"TV"}"#.utf8))
        let searches = ResourceSearches()
        let season = ResourceSearchSubject(type: "TV", mediaID: "42", season: 2)
        let first = ResourceSearchSubject(type: "TV", mediaID: "42", season: 2, episode: 1)
        let second = ResourceSearchSubject(type: "TV", mediaID: "42", season: 2, episode: 2)
        var posted: [Int?] = []
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/companion/searches")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(from: request)) as? [String: Any])
            XCTAssertEqual(body["season"] as? Int, 2)
            XCTAssertEqual(body["id"] as? String, "42")
            let episode = body["episode"] as? Int
            posted.append(episode)
            return try authReply(request, 200, #"{"search_id":"show-2-\#(episode ?? 0)"}"#)
        }
        for target in [first, season, second, first] {
            try await searches.submit(target, film: film, backdrop: nil, api: api)
        }
        XCTAssertEqual(posted, [1, nil, 2])
        XCTAssertEqual(searches.entry(for: first)?.searchID, "show-2-1")
        XCTAssertEqual(searches.entry(for: second)?.episode, 2)
        XCTAssertEqual(searches.entry(for: season)?.searchID, "show-2-0")
    }

    @MainActor
    func testVersionSizeOrderKeepsUnreportedSizesLastAndSelectionIntact() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel(); MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            try authReply(request, 200, """
                {"running":false,"items":[{"id":1},{"id":2,"size":1024},{"id":3,"size":0},
                 {"id":4,"size":4096},{"id":5,"size":1024}]}
                """)
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let store = VersionStore(session: CompanionSession(api: api), entry: VersionEntry(title: "Film", searchID: "sizes"))
        await store.load()
        store.toggle(try XCTUnwrap(store.releases.first { $0.id == 2 }))
        store.order = .large
        XCTAssertEqual(store.ordered.map(\.id), [4, 2, 5, 1, 3])
        store.order = .small
        XCTAssertEqual(store.ordered.map(\.id), [2, 5, 4, 1, 3])
        XCTAssertEqual(store.selected.map(\.id), [2])
    }

    @MainActor
    func testDownloadPickerSurvivesRebuildingTheVersionCover() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
                                   session: transport, token: "personal")
        let session = CompanionSession(api: api)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        MockURLProtocol.requestHandler = { request in
            switch request.url?.lastPathComponent {
            case "capabilities":
                return try authReply(request, 200, #"{"permissions":["下载管理","我的媒体库"],"resourceReview":true}"#)
            case "search-1":
                return try authReply(request, 200, #"{"running":false,"items":[{"id":7,"kind":"MOV","tmdbid":"12"}]}"#)
            case "resource-preferences":
                return try authReply(request, 200, #"{"weight":15}"#)
            case "library":
                return try authReply(request, 200, #"{"local":false,"complete":true,"versions":[],"episodes":{}}"#)
            case "preview":
                return try authReply(request, 200, """
                    {"reference":"r","size":12,"profiles":[{"id":"qb","label":"qBittorrent"}],"setting":"qb",
                     "disks":[{"id":"d1","label":"media-01","free":30},{"id":"d4","label":"media-04","free":70}],
                     "disk":"d1","method":"save","ticket":"ticket","rename":false}
                    """)
            default: throw NastoolAPIError.invalidResponse
            }
        }
        await session.connect()
        let entry = VersionEntry(title: "Film", searchID: "search-1")
        let review = VersionStore(session: session, entry: entry)
        await review.load()
        await review.updatePreferences()
        review.confirm(try XCTUnwrap(review.releases.first))
        await review.refreshLibrary()
        let plan = try XCTUnwrap(review.plan)
        await plan.review()
        XCTAssertTrue(plan.canSubmit)
        MockURLProtocol.requestHandler = { request in
            XCTFail("Rebuilding the cover repeated \(request.url?.path ?? "unknown")")
            throw NastoolAPIError.invalidResponse
        }

        let appeared = (0...1).map { XCTestExpectation(description: "Version cover \($0)") }
        func cover(_ generation: Int) -> some View {
            VersionFlow(store: review).onAppear { appeared[generation].fulfill() }.id(generation)
        }
        review.sheet = .disk
        let host = UIHostingController(rootView: cover(0))
        window.rootViewController = host
        window.isHidden = false
        for generation in appeared.indices {
            if generation > 0 { host.rootView = cover(generation) }
            let result = await XCTWaiter.fulfillment(of: [appeared[generation]], timeout: 2)
            XCTAssertEqual(result, .completed)
            for _ in 0..<80 {
                if let panel = host.presentedViewController, panel.viewIfLoaded?.window != nil,
                   !panel.isBeingPresented, !panel.isBeingDismissed { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertNotNil(host.presentedViewController?.viewIfLoaded?.window)
            XCTAssertEqual(review.sheet, .disk)
            XCTAssertEqual(review.page, .confirm)
            XCTAssertTrue(review.plan === plan)
        }
        review.sheet = nil
        review.back()
        XCTAssertEqual(review.page, .list)
        XCTAssertNil(review.plan)
    }

    @MainActor
    func testResourceSearchReturnsReceiptWithoutWaitingAndReopensBySeason() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
                                   session: URLSession(configuration: configuration), token: "personal")
        let session = CompanionSession(api: api)
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"TV:101","tmdbid":"101","title":"Show","type":"TV"}"#.utf8))
        let subject = ResourceSearchSubject(type: "TV", mediaID: "101", season: 2)
        let searches = session.resourceSearches
        var posts = 0
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/v1/mobile/companion/searches")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(from: request)) as? [String: Any])
            XCTAssertEqual(body["season"] as? Int, 2)
            XCTAssertEqual(body["id"] as? String, "101")
            XCTAssertEqual(body["type"] as? String, "TV")
            posts += 1
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(#"{"search_id":"show-2"}"#.utf8))
        }
        try await searches.submit(subject, film: film, backdrop: nil, api: api)
        try await searches.submit(subject, film: film, backdrop: nil, api: api)
        XCTAssertEqual(posts, 1)
        XCTAssertTrue(searches.submitting.isEmpty)
        XCTAssertNil(searches.entry(for: .init(type: "TV", mediaID: "101", season: 1)))
        XCTAssertTrue(CompanionSession(api: api).resourceSearches.submitted.isEmpty)
        let entry = try XCTUnwrap(searches.entry(for: subject))
        XCTAssertEqual(entry.searchID, "show-2")
        XCTAssertEqual(entry.season, 2)

        let reading = XCTestExpectation(description: "Read only when explicitly opened")
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/v1/mobile/companion/searches/show-2")
            XCTAssertEqual(request.httpMethod, "GET")
            reading.fulfill()
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(#"{"running":true,"items":[]}"#.utf8))
        }
        let viewing = Task { await VersionStore(session: session, entry: entry).load() }
        let result = await XCTWaiter.fulfillment(of: [reading], timeout: 2)
        XCTAssertEqual(result, .completed)
        viewing.cancel()
        await viewing.value
        XCTAssertEqual(searches.entry(for: subject)?.id, entry.id)
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/api/v1/mobile/companion/searches/show-2")
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(#"{"running":false,"items":[]}"#.utf8))
        }
        let finished = await searches.completed(api: api)
        XCTAssertEqual(finished.map(\.id), [entry.id])
        let reopened = VersionStore(session: session, entry: entry)
        await reopened.load()
        XCTAssertNil(reopened.failure)
        XCTAssertEqual(reopened.emptyTitle, "未找到资源")
        XCTAssertFalse(reopened.canRetryLoad)
        XCTAssertTrue(searches.submitted.isEmpty)
    }

    @MainActor
    func testResourceSearchOnlyOffersRetryForRecoverableFailures() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: configuration)
        defer {
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
                                   session: transport, token: "personal")
        let store = VersionStore(session: CompanionSession(api: api), entry: VersionEntry(title: "Film", searchID: "film"))
        for (flag, message, retry) in [
            ("failed", "搜索未完成", true),
            ("stopped", "搜索已停止。", false),
            ("expired", "搜索记录已失效，请重新搜索。", false)
        ] {
            MockURLProtocol.requestHandler = { request in
                try authReply(request, 200, #"{"running":false,"items":[],"\#(flag)":true}"#)
            }
            await store.load()
            XCTAssertEqual(store.failure, message)
            XCTAssertNil(store.emptyTitle)
            XCTAssertEqual(store.canRetryLoad, retry)
        }
        MockURLProtocol.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        await store.load()
        XCTAssertNotNil(store.failure)
        XCTAssertNil(store.emptyTitle)
        XCTAssertTrue(store.canRetryLoad)
        MockURLProtocol.requestHandler = { try authReply($0, 200, #"{"running":false,"items":[]}"#) }
        await store.load()
        XCTAssertNil(store.failure)
        XCTAssertEqual(store.emptyTitle, "未找到资源")
        XCTAssertFalse(store.canRetryLoad)
    }

    @MainActor
    func testSearchHistoryIncludesRemoteTasksAndKeepsLocalSeasonUntilHistoryRefresh() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
                                   session: URLSession(configuration: configuration), token: "personal")
        let searches = ResourceSearches()
        let subject = ResourceSearchSubject(type: "TV", mediaID: "9", season: 3)
        let local = VersionEntry(title: "Show", searchID: "local", subject: subject)
        searches.register(local)
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/api/v1/mobile/companion/search-tasks")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(#"{"items":[{"search_id":"web","title":"Remote"},{"search_id":"local","title":"Show 第3季"}]}"#.utf8))
        }
        for _ in 0..<2 {
            let finished = try await searches.synchronize(api: api)
            XCTAssertTrue(finished.isEmpty)
            XCTAssertEqual(searches.submitted.map(\.searchID), ["web", "local"])
            XCTAssertEqual(searches.entry(for: subject)?.id, local.id)
        }
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(#"{"items":[{"search_id":"local","title":"Show 第3季"}]}"#.utf8))
        }
        let finished = try await searches.synchronize(api: api)
        XCTAssertEqual(finished.map(\.searchID), ["web"])
        XCTAssertEqual(searches.submitted.count, 2)
        searches.finish(try XCTUnwrap(finished.first))
        XCTAssertEqual(searches.submitted.map(\.id), [local.id])
    }

    @MainActor
    func testResourceSearchRejectsInvalidReceiptAndProtectsNewerRepeat() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
                                   session: URLSession(configuration: configuration))
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"MOV:1","tmdbid":"1","title":"Film","type":"MOV"}"#.utf8))
        let searches = ResourceSearches()
        let subject = ResourceSearchSubject(type: "MOV", mediaID: "1", season: nil)
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(from: request)) as? [String: Any])
            XCTAssertNil(body["season"])
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    Data(#"{"search_id":"../invalid"}"#.utf8))
        }
        do {
            try await searches.submit(subject, film: film, backdrop: nil, api: api)
            XCTFail("Invalid search ID was accepted")
        } catch {
            XCTAssertEqual(error as? NastoolAPIError, .invalidResponse)
        }
        XCTAssertTrue(searches.submitting.isEmpty)
        XCTAssertTrue(searches.submitted.isEmpty)
        let old = VersionEntry(title: "Film", searchID: "existing")
        let repeatSearch = VersionEntry(title: "Film", searchID: "existing")
        searches.register(old)
        searches.register(repeatSearch)
        searches.finish(old)
        XCTAssertEqual(searches.submitted.map(\.id), [repeatSearch.id])
    }

    func testSearchKeywordWithCandidateSubmitsAsyncTaskAndPostsTMDBIdentity() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/search/keyword")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "async=1&media_type=%E7%94%B5%E5%BD%B1&search_word=Arrival&tmdbid=101"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "search_id": "search-123"
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.searchKeyword("Arrival", quickMode: false, tmdbID: "101", mediaType: "电影")

        XCTAssertTrue(response.isSuccess)
        XCTAssertEqual(response.searchID, "search-123")
    }

    func testSearchKeywordCanReuseExistingSearchID() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/search/keyword")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "async=1&media_type=MOV&search_id=search-1&search_word=Obsession%20%282026%29"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "msg": "搜索任务已提交",
              "search_id": "search-1"
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.searchKeyword(
            "Obsession (2026)",
            quickMode: false,
            tmdbID: nil,
            mediaType: "MOV",
            searchID: "search-1"
        )

        XCTAssertEqual(response.searchID, "search-1")
    }

    func testFetchSearchResultsPostsSearchIDWhenAvailable() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/search/result")
            XCTAssertEqual(String(data: try requestBodyData(from: request), encoding: .utf8), "ordered=1&search_id=search-123")

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "total": 0,
                "result": {}
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchSearchResults(searchID: "search-123")

        XCTAssertEqual(response.total, 0)
    }

    func testFetchSearchHistoryPostsHistoryEndpoint() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/search/history")
            XCTAssertEqual(String(data: try requestBodyData(from: request), encoding: .utf8), "")

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "total": 1,
                "result": [
                  {
                    "search_id": "search-123",
                    "title": "Arrival (2016)",
                    "media_count": 1,
                    "torrent_count": 12,
                    "site_count": 2,
                    "search_time": "2026-06-09 20:10:00",
                    "latest_id": 99,
                    "poster": "/arrival.jpg"
                  }
                ]
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchSearchHistory()

        XCTAssertEqual(response.result.first?.searchID, "search-123")
        XCTAssertEqual(response.result.first?.searchTime, "2026-06-09 20:10:00")
        XCTAssertEqual(response.result.first?.torrentCount, 12)
    }

    func testDeleteSearchHistoryPostsSearchID() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/search/history/delete")
            XCTAssertEqual(String(data: try requestBodyData(from: request), encoding: .utf8), "search_id=search-123")

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "deleted"
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.deleteSearchHistory(searchID: "search-123")

        XCTAssertTrue(response.isSuccess)
    }

    func testDownloadSearchResultPostsSearchIDWhenAvailable() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/download/search")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "id=202&search_id=search-123"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": ""
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.downloadSearchResult(id: "202", searchID: "search-123")

        XCTAssertTrue(response.isSuccess)
    }

    func testDownloadSearchResultAcceptsSuccessfulCommandBodyFromHTTP500() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/download/search")
            let data = Data("""
            {
              "retcode": 0,
              "retmsg": "添加下载成功"
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 500, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.downloadSearchResult(id: "202", searchID: "search-123")

        XCTAssertTrue(response.isSuccess)
        XCTAssertEqual(response.retmsg, "添加下载成功")
    }

    func testDownloadSearchResultStillThrowsWhenHTTP500BodyIsCommandFailure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/download/search")
            let data = Data("""
            {
              "retcode": 1,
              "retmsg": "添加下载失败"
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 500, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        do {
            _ = try await client.downloadSearchResult(id: "202", searchID: "search-123")
            XCTFail("Expected HTTP status error.")
        } catch let error as NastoolAPIError {
            XCTAssertEqual(error, .httpStatus(500))
        }
    }

    func testDownloadSearchResultDoesNotRetryFallbackTokenAfterCommandFailure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "api-key",
            fallbackToken: "stale-jwt-token"
        )

        var authorizations: [String?] = []
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/download/search")
            authorizations.append(request.value(forHTTPHeaderField: "Authorization"))
            let data = Data("""
            {
              "code": -1,
              "success": false,
              "message": "请检查下载任务是否已存在"
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        do {
            _ = try await client.downloadSearchResult(id: "202", searchID: "search-123")
            XCTFail("Expected downloader command failure.")
        } catch let error as NastoolAPIError {
            XCTAssertEqual(error, .serverMessage("请检查下载任务是否已存在"))
        }

        XCTAssertEqual(authorizations, ["api-key"])
    }

    func testFetchMobileSettingsPostsSettingsEndpointAndDecodesSections() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/settings")
            let body = String(decoding: try requestBodyData(from: request), as: UTF8.self)
            XCTAssertTrue(body.hasPrefix("device_id="))
            XCTAssertNotNil(UUID(uuidString: String(body.dropFirst("device_id=".count))))

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "service_status": [
                  {
                    "id": "downloader.qbittorrent",
                    "group": "downloaders",
                    "name": "Qbittorrent",
                    "subtitle": "127.0.0.1:8080",
                    "configured": true,
                    "test_command": "app.downloader.client.qbittorrent|Qbittorrent"
                  }
                ],
                "download_settings": [
                  {
                    "id": "1",
                    "name": "Movies",
                    "downloader": "Qbittorrent",
                    "category": "movie",
                    "is_default": true
                  }
                ],
                "notification_clients": [
                  {
                    "id": "7",
                    "name": "TG",
                    "type": "telegram",
                    "type_name": "Telegram",
                    "enabled": true,
                    "interactive": false,
                    "switch_count": 2
                  }
                ],
                "mobile_push": {
                  "enabled": true,
                  "push_available": true,
                  "bundle_id": "com.charm.row9",
                  "environment": "development",
                  "completion_notifications_enabled": false,
                  "live_activity_updates_enabled": true,
                  "poll_interval_seconds": 15
                },
                "external_services": [
                  {
                    "id": "trakt",
                    "name": "Trakt",
                    "configured": true,
                    "authorized": true
                  }
                ]
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchMobileSettings()

        XCTAssertEqual(response.settings.serviceStatus.map(\.name), ["Qbittorrent"])
        XCTAssertEqual(response.settings.downloadSettings.first?.isDefault, true)
        XCTAssertEqual(response.settings.notificationClients.first?.switchCount, 2)
        XCTAssertEqual(response.settings.mobilePush.completionNotificationsEnabled, false)
        XCTAssertEqual(response.settings.mobilePush.liveActivityUpdatesEnabled, true)
        XCTAssertEqual(response.settings.externalServices.first?.id, "trakt")
    }

    func testSettingsActionsPostExpectedForms() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )
        var requests: [String] = []

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let body = String(data: try requestBodyData(from: request), encoding: .utf8) ?? ""
            requests.append("\(path)|\(body)")
            let data = Data("""
            {"code": 0, "success": true, "message": "", "data": {}}
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        _ = try await client.testConfig(command: "app.indexer.client.jackett|Jackett")
        _ = try await client.setDefaultDownloadSetting(id: "2")
        _ = try await client.setMessageClientEnabled(id: "7", type: "telegram", enabled: true)
        _ = try await client.setMobilePushPreference(.completionNotifications, enabled: false)
        _ = try await client.setMobilePushPreference(.device, enabled: false)
        let deviceID = await MobilePushRegistrar.stableDeviceID()

        XCTAssertEqual(requests, [
            "/api/v1/config/test|command=app.indexer.client.jackett%7CJackett",
            "/api/v1/mobile/settings/default-download|id=2",
            "/api/v1/message/client/status|checked=1&cid=7&flag=enable&type=telegram",
            "/api/v1/mobile/settings/push|completion_notifications_enabled=0",
            "/api/v1/mobile/device/push|allowed=0&device_id=\(deviceID)"
        ])
    }

    func testFetchHomeFeedPostsFilterRegionAndPage() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/home")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "jwt-token")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "filter=streaming&group=popular&page=2&region=CN"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "group": "popular",
                "filter": "streaming",
                "region": "CN",
                "page": 2,
                "has_more": false,
                "items": []
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchHomeFeed(group: .popular, filter: .streaming, region: "CN", page: 2)

        XCTAssertEqual(response.data.group, .popular)
        XCTAssertEqual(response.data.filter, .streaming)
        XCTAssertEqual(response.data.page, 2)
    }

    func testFetchHomeFeedPostsRecommendTraktFilter() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/home")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "filter=trakt&group=recommend&page=1"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "group": "recommend",
                "filter": "trakt",
                "region": null,
                "page": 1,
                "has_more": false,
                "items": []
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchHomeFeed(group: .recommend, filter: .trakt, region: nil, page: 1)

        XCTAssertEqual(response.data.group, .recommend)
        XCTAssertEqual(response.data.filter, .trakt)
    }

    func testFetchLibraryFeaturedMoviePostsOffsetAndDecodesOriginalLanguageItem() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/home/featured")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "jwt-token")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "offset=2"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "personalized": true,
                "index": 2,
                "total": 20,
                "item": {
                  "id": "movie-1",
                  "tmdbid": 10404,
                  "imdbid": "tt0101640",
                  "title": "大红灯笼高高挂",
                  "original_title": "大红灯笼高高挂",
                  "year": 1991,
                  "overview": "改编自苏童小说《妻妾成群》。",
                  "genres": ["剧情"],
                  "runtime_minutes": 125,
                  "poster_proxy": "/tmdb/image?url=poster",
                  "backdrop_proxy": "/tmdb/image?url=backdrop",
                  "reason": "因为你常看剧情 · 高分未看",
                  "playback_position_ticks": 123456,
                  "ratings": [
                    {
                      "source": "tmdb",
                      "label": "TMDB",
                      "value": 7.9,
                      "max": 10,
                      "display": "7.9",
                      "url": "https://www.themoviedb.org/movie/10404"
                    }
                  ],
                  "tmdb_url": "https://www.themoviedb.org/movie/10404",
                  "media_server_url": "https://emby.example.com/web/index.html#!/item?id=movie-1&serverId=server-1"
                }
              }
            }
            """.utf8)
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                data
            )
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchLibraryFeaturedMovie(offset: 2)

        XCTAssertTrue(response.data.personalized)
        XCTAssertEqual(response.data.index, 2)
        XCTAssertEqual(response.data.total, 20)
        XCTAssertEqual(response.data.item.tmdbID, "10404")
        XCTAssertEqual(response.data.item.title, "大红灯笼高高挂")
        XCTAssertEqual(response.data.item.year, "1991")
        XCTAssertEqual(response.data.item.genres, ["剧情"])
        XCTAssertEqual(response.data.item.ratings.first?.url?.absoluteString,
                       "https://www.themoviedb.org/movie/10404")
        XCTAssertEqual(
            response.data.item.mediaServerURL?.absoluteString,
            "https://emby.example.com/web/index.html#!/item?id=movie-1&serverId=server-1"
        )
        XCTAssertEqual(response.data.item.playbackPositionTicks, 123456)
    }

    func testAddLibraryFeaturedMovieToContinuePostsItemID() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(
                request.url?.path,
                "/api/v1/mobile/home/featured/continue"
            )
            XCTAssertEqual(
                String(
                    data: try requestBodyData(from: request),
                    encoding: .utf8
                ),
                "item_id=movie-1"
            )
            let data = Data(
                """
                {"code":0,"added":true,"msg":"已加入继续播放"}
                """.utf8
            )
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                data
            )
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.addLibraryFeaturedMovieToContinue(
            itemID: "movie-1"
        )

        XCTAssertTrue(response.isSuccess)
    }

    func testFetchForYouPostsLimitAndDecodesSections() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/for-you")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Authorization"),
                "jwt-token"
            )
            XCTAssertEqual(
                String(
                    data: try requestBodyData(from: request),
                    encoding: .utf8
                ),
                "limit=6"
            )

            let data = Data(
                """
                {
                  "code": 0,
                  "success": true,
                  "message": "",
                  "data": {
                    "personalized": true,
                    "sections": [{
                      "id": "top_picks",
                      "title": "馆内精选",
                      "subtitle": "优先从你的媒体库中挑选",
                      "items": [{
                        "key": "local:movie-1",
                        "local": true,
                        "item_id": "movie-1",
                        "tmdbid": 10404,
                        "title": "大红灯笼高高挂",
                        "year": 1991,
                        "overview": "改编自苏童小说《妻妾成群》。",
                        "genres": ["Drama", "Romance"],
                        "runtime_minutes": 125,
                        "image": "/mediaserver/image?item_id=movie-1&image_type=Primary",
                        "backdrop": "",
                        "rating": {
                          "source": "vote",
                          "label": "媒体库",
                          "value": 8.2,
                          "max": 10,
                          "display": "8.2"
                        },
                        "reason": "因为你常看剧情",
                        "media_server": "emby",
                        "media_server_url": "https://emby.example.com/web/index.html#!/item?id=movie-1",
                        "progress_percent": 12.5,
                        "playback_position_ticks": 123456
                      }]
                    }]
                  }
                }
                """.utf8
            )
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                data
            )
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchForYou(limit: 6)

        XCTAssertTrue(response.data.personalized)
        XCTAssertEqual(response.data.sections.first?.id, "top_picks")
        XCTAssertEqual(
            response.data.sections.first?.items.first?.key,
            "local:movie-1"
        )
        XCTAssertEqual(
            response.data.sections.first?.items.first?.tmdbID,
            "10404"
        )
        XCTAssertEqual(
            response.data.sections.first?.items.first?.progressPercent,
            12.5
        )
        XCTAssertEqual(
            response.data.sections.first?.items.first?.genres,
            ["Drama", "Romance"]
        )
        XCTAssertEqual(
            response.data.sections.first?.items.first?.runtimeMinutes,
            125
        )
        XCTAssertEqual(
            response.data.sections.first?.items.first?.rating?.displayText,
            "8.2"
        )
    }

    func testHideForYouItemPostsSectionAndDecodesUndoToken() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/for-you/hide")
            XCTAssertEqual(
                String(
                    data: try requestBodyData(from: request),
                    encoding: .utf8
                ),
                "item_key=local%3Amovie-1&section=top_picks"
            )
            let data = Data(
                """
                {
                  "code": 0,
                  "success": true,
                  "message": "",
                  "data": {"undo_token": "undo-1"}
                }
                """.utf8
            )
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                data
            )
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.hideForYouItem(
            itemKey: "local:movie-1",
            section: "top_picks"
        )

        XCTAssertEqual(response.data.undoToken, "undo-1")
    }

    @MainActor
    func testCollapsedCreditsOnlyRequestTheFirstFourPortraits() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let transport = URLSession(configuration: config)
        let api = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://media.example")),
                                   session: transport, token: "personal")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            transport.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
        }
        let people = (1...6).map { index in
            ["id": String(index), "role": index == 1 ? "creator" : "actor", "name": "Person \(index)",
             "image": "https://image.tmdb.org/t/p/w185/\(index).jpg"]
        }
        let catalog = try JSONDecoder().decode(FilmCatalog.self, from: JSONSerialization.data(withJSONObject: ["people": people]))
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(#"{"key":"MOV:2","title":"Test","type":"MOV"}"#.utf8))
        let loaded = (1...4).map { expectation(description: "Person \($0)") }
        let pixels = try XCTUnwrap(UIImage(systemName: "person.fill")?.pngData())
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(url.path, "/tmdb/image")
            XCTAssertTrue(query.contains(URLQueryItem(name: "framing", value: "portrait")))
            let image = try XCTUnwrap(query.first { $0.name == "url" }?.value)
            let index = try XCTUnwrap(people.prefix(4).firstIndex { $0["image"] == image })
            loaded[index].fulfill()
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                headerFields: ["Content-Type": "image/png"])), pixels)
        }
        let view = FilmOverview(session: CompanionSession(api: api), film: film, catalog: catalog,
                                home: nil, detail: nil, additionalScores: [], onMovie: { _ in })
        let controller = UIHostingController(rootView: view)
        window.rootViewController = controller
        window.isHidden = false
        let result = await XCTWaiter.fulfillment(of: loaded, timeout: 4)
        XCTAssertEqual(result, .completed)
        for width: CGFloat in [320, 560] {
            let size = controller.sizeThatFits(in: CGSize(width: width, height: 900))
            XCTAssertGreaterThan(size.height, 100)
            XCTAssertLessThanOrEqual(size.width, width + 1)
        }
    }

    func testPortraitFramingOnlyOptsInAtTheAuthenticatedTMDBProxy() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let base = try XCTUnwrap(URL(string: "https://nas.example.com"))
        let client = NastoolAPIClient(baseURL: base, session: URLSession(configuration: configuration), token: "test")
        let url = try XCTUnwrap(HomeImageURLResolver.resolvedURL(
            path: "https://image.tmdb.org/t/p/w185/avatar.jpg", baseURL: base))
        MockURLProtocol.requestHandler = { request in
            let target = try XCTUnwrap(request.url)
            let items = try XCTUnwrap(URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(target.path, "/tmdb/image")
            XCTAssertEqual(items.filter { $0.name == "framing" }.map(\.value), ["portrait"])
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "test")
            return (try XCTUnwrap(HTTPURLResponse(url: target, statusCode: 200, httpVersion: nil, headerFields: [
                "Content-Type": "image/jpeg", "X-Row9-Frame": "[0.125,0.5,0.875,0.875]"
            ])), Data([1, 2]))
        }
        defer { MockURLProtocol.requestHandler = nil }
        let response = try await client.fetchFramedImage(from: url, portrait: true)
        XCTAssertEqual(response.region, CGRect(x: 0.125, y: 0.5, width: 0.75, height: 0.375))
        let other = try XCTUnwrap(URL(string: "https://other.example.com/tmdb/image?url=other"))
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url, other)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (try XCTUnwrap(HTTPURLResponse(url: other, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "image/jpeg"])), Data([3]))
        }
        let fallback = try await client.fetchFramedImage(from: other, portrait: true)
        XCTAssertNil(fallback.region)
        XCTAssertEqual(fallback.data, Data([3]))
    }

    func testFramedImageKeepsAuthAndReadsOnlyOptionalBounds() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let url = try XCTUnwrap(URL(string: "https://nas.example.com/mediaserver/image?item_id=m&image_type=Backdrop"))
        let client = NastoolAPIClient(baseURL: url, session: URLSession(configuration: configuration), token: "test")
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.query, "item_id=m&image_type=Backdrop&framing=1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "test")
            return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                "Content-Type": "image/jpeg", "X-Row9-Frame": "[0.25,0.125,0.75,0.5]",
                "X-Row9-Faces": "[0.375,0.25,0.625,0.5]"
            ])), Data([1, 2]))
        }
        defer { MockURLProtocol.requestHandler = nil }
        let still = try await client.fetchFramedImage(from: url)
        XCTAssertEqual(still.data, Data([1, 2]))
        XCTAssertEqual(still.region, CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.375))
        XCTAssertEqual(still.faces, CGRect(x: 0.375, y: 0.25, width: 0.25, height: 0.25))
    }

    func testFetchAuthenticatedImageUsesGetAndTokenForSameOrigin() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )
        let imageURL = try XCTUnwrap(
            URL(
                string:
                    "https://nas.example.com/mediaserver/image?item_id=movie-1&image_type=Primary"
            )
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url, imageURL)
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Authorization"),
                "jwt-token"
            )
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/jpeg"]
                )!,
                Data([0xFF, 0xD8, 0xFF])
            )
        }
        defer { MockURLProtocol.requestHandler = nil }

        let data = try await client.fetchAuthenticatedImage(from: imageURL)

        XCTAssertEqual(data, Data([0xFF, 0xD8, 0xFF]))
    }

    func testFetchAuthenticatedImageDoesNotLeakTokenToAnotherOrigin() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )
        let imageURL = try XCTUnwrap(
            URL(string: "https://images.example.com/poster.jpg")
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/jpeg"]
                )!,
                Data([0xFF, 0xD8, 0xFF])
            )
        }
        defer { MockURLProtocol.requestHandler = nil }

        _ = try await client.fetchAuthenticatedImage(from: imageURL)
    }

    func testFetchAuthenticatedImageRetriesFallbackForAuthEnvelope() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "expired-jwt",
            fallbackToken: "api-key"
        )
        let imageURL = try XCTUnwrap(
            URL(
                string:
                    "https://nas.example.com/mediaserver/image?item_id=movie-1&image_type=Primary"
            )
        )
        var authorizations: [String?] = []

        MockURLProtocol.requestHandler = { request in
            let authorization = request.value(
                forHTTPHeaderField: "Authorization"
            )
            authorizations.append(authorization)
            if authorization == "expired-jwt" {
                return (
                    HTTPURLResponse(
                        url: try XCTUnwrap(request.url),
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"]
                    )!,
                    Data(
                        """
                        {
                          "code": 403,
                          "success": false,
                          "message": "安全认证未通过，请检查Token"
                        }
                        """.utf8
                    )
                )
            }
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/jpeg"]
                )!,
                Data([0xFF, 0xD8, 0xFF])
            )
        }
        defer { MockURLProtocol.requestHandler = nil }

        let data = try await client.fetchAuthenticatedImage(from: imageURL)

        XCTAssertEqual(authorizations, ["expired-jwt", "api-key"])
        XCTAssertEqual(data, Data([0xFF, 0xD8, 0xFF]))
    }

    func testFetchHomeMediaDetailPostsMediaDetailEndpoint() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/detail")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "tmdbid=278&type=MOV"
            )

            let data = Data("""
            {
              "code": 0,
              "data": {
                "tmdbid": 278,
                "title": "The Shawshank Redemption",
                "vote": 8.7,
                "background": ["https://image.tmdb.org/t/p/original/backdrop.jpg"],
                "genres": ["Drama"],
                "runtime": "2h 22m",
                "actors": [
                  {"id": 1, "name": "Tim Robbins", "role": "Andy", "image": "/actor.jpg"}
                ],
                "ratings": [
                  {
                    "source": "imdb",
                    "label": "IMDb",
                    "value": 9.3,
                    "max": 10,
                    "display": "9.3",
                    "url": "https://www.imdb.com/title/tt0111161/"
                  }
                ]
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchHomeMediaDetail(tmdbID: "278", mediaType: "MOV")

        XCTAssertEqual(response.data?.tmdbID, "278")
        XCTAssertEqual(response.data?.ratings.first?.source, "imdb")
        XCTAssertEqual(response.data?.genres, ["Drama"])
        XCTAssertEqual(response.data?.runtime, "2h 22m")
        XCTAssertEqual(response.data?.actors.first?.name, "Tim Robbins")
    }

    func testRegisterDevicePostsMobileDeviceEndpoint() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/device/register")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "app_version=0.1&bundle_id=com.charm.row9&device_id=device-1&device_token=0aff&environment=development"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "data": {
                "device_registered": true,
                "push_available": false,
                "environment": "development",
                "bundle_id": "com.charm.row9"
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.registerDevice(
            deviceID: "device-1",
            deviceToken: "0aff",
            bundleID: "com.charm.row9",
            environment: "development",
            appVersion: "0.1"
        )

        XCTAssertTrue(response.data.deviceRegistered)
        XCTAssertFalse(response.data.pushAvailable)
    }

    func testRegisterLiveActivityPostsMobileActivityEndpoint() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/live-activity/register")
            XCTAssertEqual(
                String(data: try requestBodyData(from: request), encoding: .utf8),
                "activity_id=activity-1&device_id=device-1&download_id=hash-1&environment=development&progress=42.5&push_token=beef&speed=down%201MB/s&state=Downloading&title=Movie"
            )

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "data": {
                "activity_registered": true,
                "push_available": true,
                "environment": "development",
                "bundle_id": "com.charm.row9"
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.registerLiveActivity(
            deviceID: "device-1",
            downloadID: "hash-1",
            activityID: "activity-1",
            pushToken: "beef",
            environment: "development",
            title: "Movie",
            state: "Downloading",
            progress: 42.5,
            speed: "down 1MB/s"
        )

        XCTAssertTrue(response.data.activityRegistered)
        XCTAssertTrue(response.data.pushAvailable)
    }

    func testFetchCurrentPlaybackPostsPlaybackEndpointAndDecodesSessions() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/playback/now")
            XCTAssertEqual(String(data: try requestBodyData(from: request), encoding: .utf8), "")

            let data = Data("""
            {
              "code": 0,
              "result": [
                {
                  "server": "emby",
                  "session_id": "session-1",
                  "user": "Charm",
                  "device": "Apple TV",
                  "client": "Emby",
                  "title": "Movie",
                  "subtitle": "",
                  "state": "playing",
                  "position_seconds": 60,
                  "duration_seconds": 120,
                  "progress": 50,
                  "image": "poster-url",
                  "updated_at": "2026-06-10 12:00:00"
                }
              ]
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchCurrentPlayback()

        XCTAssertEqual(response.result.first?.sessionID, "session-1")
        XCTAssertEqual(response.result.first?.progress, 50)
        XCTAssertEqual(response.result.first?.positionSeconds, 60)
        XCTAssertEqual(response.result.first?.durationSeconds, 120)
    }

    func testFetchHomeFeedThrowsServerMessageForFailedEnvelopeWithoutData() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "jwt-token"
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/home")
            let data = Data("""
            {
              "code": 1,
              "success": false,
              "msg": "首页分组无效"
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        do {
            _ = try await client.fetchHomeFeed(group: .recommend, filter: .trakt, region: nil, page: 1)
            XCTFail("Expected server message error")
        } catch let error as NastoolAPIError {
            XCTAssertEqual(error, .serverMessage("首页分组无效"))
        }
    }

    @MainActor
    func testCompanionExpiresOnlyInvalidSessionsAndNeverRetriesAsSharedKey() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let url = try XCTUnwrap(URL(string: "https://nas.example.com"))
        var expired = 0
        let client = NastoolAPIClient(baseURL: url, session: URLSession(configuration: config),
                                      token: "user", fallbackToken: "shared", onSessionExpired: { expired += 1 })
        defer { MockURLProtocol.requestHandler = nil }
        for (status, json, expected) in [
            (403, #"{"msg":"没有访问权限"}"#, 0),
            (200, #"{"code":403,"message":"没有访问权限"}"#, 0),
            (503, #"{"msg":"服务暂不可用"}"#, 0),
            (200, #"{"code":403,"message":"安全认证未通过，请检查Token"}"#, 1),
            (200, #"{"code":403,"error":"invalid_session"}"#, 2),
            (401, #"{"msg":"请使用个人账号登录"}"#, 3)
        ] {
            MockURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "user")
                return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: status,
                                        httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }
            do {
                let _: NastoolCommandResponse = try await client.companion("capabilities")
                XCTFail("Expected a rejected request")
            } catch is NastoolAPIError { }
            XCTAssertEqual(expired, expected)
        }
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/system/logout")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "user")
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                    httpVersion: nil, headerFields: nil)!, Data(#"{"code":0,"success":true}"#.utf8))
        }
        try await client.revokeSession()
    }

    @MainActor
    func testSubscriptionCalendarUsesMediaIDAndSeparatesAirDatesFromDigitalReleases() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
                                      session: URLSession(configuration: config), token: "user")
        let data = Data(#"{"id":17,"name":"Show","tmdbid":42,"season":"S02"}"#.utf8)
        let item = try JSONDecoder().decode(SubscriptionItem.self, from: data)
        let tv = try XCTUnwrap(SubscriptionSource(item, kind: .tv))
        let movie = try XCTUnwrap(SubscriptionSource(item, kind: .movie))
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "user")
            let url = try XCTUnwrap(request.url)
            let body = String(decoding: try requestBodyData(from: request), as: UTF8.self)
            let json: String
            if url.path == "/api/v1/subscribe/tv/date" {
                XCTAssertEqual(Set(body.components(separatedBy: "&")), ["id=42", "season=2", "name=Show"])
                json = #"{"code":0,"data":{"events":[{"title":"Show 第2季第3集","start":"2026-12-16"},{"title":"Show 第2季第4集","start":null}]}}"#
            } else {
                XCTAssertEqual(url.path, "/api/v1/subscribe/movie/date")
                XCTAssertEqual(body, "id=42")
                json = #"{"code":0,"data":{"start":"2026-12-18","release_type":"数字发行"}}"#
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
        let episodes = try await client.fetchBroadcasts(for: tv, name: item.name)
        let releases = try await client.fetchBroadcasts(for: movie, name: item.name)
        XCTAssertEqual(episodes.map(\.label), ["S02E03"])
        XCTAssertEqual(episodes.first?.date, BroadcastDay.parse("2026-12-16"))
        XCTAssertEqual(releases.map(\.label), ["数字发行"])
        XCTAssertEqual(releases.first?.date, BroadcastDay.parse("2026-12-18"))
        MockURLProtocol.requestHandler = { request in
            let json = #"{"code":1,"success":false,"message":"数字发行日期不正确","data":{}}"#
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                    httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
        let unknown = try await client.fetchBroadcasts(for: movie, name: item.name)
        XCTAssertTrue(unknown.isEmpty)
    }

    func testPersonalEndpointsNeverRetryWithSharedKey() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: URLSession(configuration: configuration),
            token: "expired-jwt", fallbackToken: "shared-key"
        )
        var authorizations: [String?] = []
        MockURLProtocol.requestHandler = { request in
            authorizations.append(request.value(forHTTPHeaderField: "Authorization"))
            let data = Data(#"{"code":403,"success":false,"message":"安全认证未通过，请检查Token"}"#.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                    httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }
        let paths = ["mobile/viewing", "mobile/for-you", "mobile/for-you/hide",
                     "mobile/home/featured/continue", "mobile/playback/now", "search/history", "download/search",
                     "subscribe/movie/date", "subscribe/tv/date"]
        for path in paths {
            do {
                let _: NastoolCommandResponse = try await client.postForm(path: "/api/v1/" + path)
                XCTFail("Expected an authentication failure")
            } catch NastoolAPIError.authorizationFailure { }
        }
        XCTAssertEqual(authorizations, Array(repeating: "expired-jwt", count: paths.count))
    }

    func testFetchHomeFeedRetriesFallbackTokenAfterAuthorizationFailureEnvelope() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = NastoolAPIClient(
            baseURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            session: session,
            token: "api-key",
            fallbackToken: "jwt-token"
        )

        var authorizations: [String?] = []
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/mobile/home")
            authorizations.append(request.value(forHTTPHeaderField: "Authorization"))

            if authorizations.count == 1 {
                let data = Data("""
                {
                  "code": 403,
                  "success": false,
                  "message": "安全认证未通过，请检查Token"
                }
                """.utf8)
                return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            let data = Data("""
            {
              "code": 0,
              "success": true,
              "message": "",
              "data": {
                "group": "trending",
                "filter": "today",
                "region": null,
                "page": 1,
                "has_more": false,
                "items": []
              }
            }
            """.utf8)
            return (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let response = try await client.fetchHomeFeed(group: .trending, filter: .today, region: nil, page: 1)

        XCTAssertEqual(response.code, 0)
        XCTAssertEqual(response.data.group, .trending)
        XCTAssertEqual(authorizations, ["api-key", "jwt-token"])
    }
}

@MainActor @Observable
private final class SubscriptionPresentationState {
    var showing: SubscriptionRequest?
    var started = false
}

private struct SubscriptionPresentation: View {
    let request: SubscriptionRequest
    let session: CompanionSession
    @Bindable var state: SubscriptionPresentationState
    @Environment(\.horizontalSizeClass) private var widthClass

    var body: some View {
        Text("订阅").onAppear {
            guard !state.started else { return }
            state.started = true
            state.showing = request
        }
            .popover(item: $state.showing) { item in
                SubscriptionEditor(session: session, request: item, wide: widthClass == .regular) {
                    XCTFail("Unexpected submission")
                }
            }
    }
}

private final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let requestHandler = Self.requestHandler else {
            XCTFail("Missing request handler")
            return
        }

        do {
            let (response, data) = try requestHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func requestBodyData(from request: URLRequest) throws -> Data {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else {
        return Data()
    }

    stream.open()
    defer { stream.close() }

    var data = Data()
    let bufferSize = 1024
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }

    while stream.hasBytesAvailable {
        let count = stream.read(buffer, maxLength: bufferSize)
        if count < 0 {
            throw stream.streamError ?? NastoolAPIError.invalidResponse
        }
        if count == 0 {
            break
        }
        data.append(buffer, count: count)
    }
    return data
}

@MainActor
extension NastoolAPIClientTests {
    private func renewalClient(_ vault: CredentialStore) -> SessionStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return SessionStore(credentialStore: vault, session: URLSession(configuration: config))
    }

    private func savedDevice(expiry: Date = .distantPast) throws -> StoredCredentials {
        StoredCredentials(serverURL: try XCTUnwrap(URL(string: "https://media.example/row9")),
                          token: "original", apiKey: "", username: "me",
                          renewal: SessionRenewal(refreshToken: "secret", accessExpiresAt: expiry))
    }

    func testRememberedLoginRotatesOnceForAllClientsAndSurvivesKeychainRestore() async throws {
        let vault = KeychainStore(service: "row9.test." + UUID().uuidString)
        defer { try? vault.delete(); MockURLProtocol.requestHandler = nil }
        let url = try savedDevice().serverURL
        let login = renewalClient(vault)
        MockURLProtocol.requestHandler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.url?.path, "/row9/api/v1/user/login")
            XCTAssertEqual(String(decoding: try requestBodyData(from: request), as: UTF8.self),
                           "password=demo&remember=1&username=me")
            return try authReply(request, 200, """
            {"code":0,"success":true,"data":{"token":"original","refresh_token":"secret","expires_in":10,
            "apikey":"","userinfo":{"username":"me","userid":1}}}
            """)
        }
        await login.login(serverURL: url, username: "me", password: "demo", remember: true)
        let previous = try XCTUnwrap(vault.read().active?.renewal)
        let restored = renewalClient(vault)
        try restored.restore()
        let before = restored.workspaceID
        let first = try XCTUnwrap(restored.apiClient)
        let second = try XCTUnwrap(restored.apiClient)
        let rotated = expectation(description: "One rotation for the whole workspace")
        rotated.assertForOverFulfill = true
        MockURLProtocol.requestHandler = { request in
            if request.url?.path == "/row9/api/v1/user/refresh" {
                rotated.fulfill()
                XCTAssertFalse(request.httpShouldHandleCookies)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
                XCTAssertEqual(String(decoding: try requestBodyData(from: request), as: UTF8.self),
                               "request_id=" + previous.requestID)
                return try authReply(request, 200, renewedBody)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "next")
            return try authReply(request, 200, #"{"code":0,"success":true}"#)
        }
        async let a: NastoolCommandResponse = first.companion("capabilities")
        async let b: NastoolCommandResponse = second.postForm(path: "/api/v1/mobile/settings")
        _ = try await (a, b)
        let _: NastoolCommandResponse = try await first.companion("capabilities")
        await fulfillment(of: [rotated], timeout: 2)
        XCTAssertEqual(before, restored.workspaceID)
        let reopened = renewalClient(vault)
        try reopened.restore()
        XCTAssertEqual(reopened.credentials?.token, "next")
        XCTAssertEqual(reopened.credentials?.renewal?.refreshToken, "rotated")
        XCTAssertNotEqual(reopened.credentials?.renewal?.requestID, previous.requestID)
        let _: NastoolCommandResponse = try await XCTUnwrap(reopened.apiClient).companion("capabilities")
    }

    func testNoRememberNeverPersistsOrExchangesSecrets() async throws {
        let vault = VolatileCredentialStore()
        defer { MockURLProtocol.requestHandler = nil }
        let store = renewalClient(vault)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/row9/api/v1/user/login")
            XCTAssertEqual(String(decoding: try requestBodyData(from: request), as: UTF8.self),
                           "password=demo&remember=0&username=me")
            return try authReply(request, 200, """
            {"code":0,"success":true,"data":{"token":"short","refresh_token":"ignored","expires_in":10,
            "apikey":"","userinfo":{"username":"me","userid":1}}}
            """)
        }
        await store.login(serverURL: try savedDevice().serverURL, username: "me", password: "demo", remember: false)
        XCTAssertEqual(store.credentials?.token, "short")
        XCTAssertNil(store.credentials?.renewal)
        XCTAssertNil(try vault.load())
        XCTAssertFalse(try XCTUnwrap(vault.read().servers.first).remembered)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "short")
            return try authReply(request, 200, invalidSessionBody)
        }
        do {
            let _: NastoolCommandResponse = try await XCTUnwrap(store.apiClient).postForm(path: "/api/v1/mobile/viewing")
            XCTFail("Expected expiry")
        } catch NastoolAPIError.authorizationFailure { }
        XCTAssertFalse(store.isAuthenticated)
    }

    func testRenewalPreservesSecretsOnNetworkAndProxyErrorsUntilConfirmedRevocation() async throws {
        let vault = VolatileCredentialStore()
        let initial = try savedDevice()
        try vault.save(initial)
        defer { MockURLProtocol.requestHandler = nil }
        for (code, body) in [(0, ""), (503, invalidSessionBody), (401, "proxy"), (200, "{}"), (401, invalidSessionBody)] {
            let store = renewalClient(vault)
            try store.restore()
            MockURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.url?.path, "/row9/api/v1/user/refresh")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
                XCTAssertEqual(String(decoding: try requestBodyData(from: request), as: UTF8.self),
                               "request_id=" + (initial.renewal?.requestID ?? ""))
                if code == 0 { throw URLError(.notConnectedToInternet) }
                return try authReply(request, code, body)
            }
            do {
                let _: NastoolCommandResponse = try await XCTUnwrap(store.apiClient).companion("capabilities")
                XCTFail("Expected renewal to fail")
            } catch { }
            if code == 401 && body == invalidSessionBody {
                XCTAssertFalse(store.isAuthenticated)
                XCTAssertNil(try vault.load())
                XCTAssertEqual(store.loginHint?.username, "me")
            } else {
                XCTAssertEqual(try vault.load(), initial)
                XCTAssertEqual(store.credentials, initial)
            }
        }
    }

    func testOnlyExplicitSessionRejectionReplaysWriteOnceAndLogoutUsesRotatedGrant() async throws {
        let vault = VolatileCredentialStore()
        try vault.save(savedDevice(expiry: .distantFuture))
        let store = renewalClient(vault)
        try store.restore()
        let api = try XCTUnwrap(store.apiClient)
        defer { MockURLProtocol.requestHandler = nil }
        var paths = [String]()
        MockURLProtocol.requestHandler = { request in
            let path = try XCTUnwrap(request.url?.lastPathComponent)
            paths.append(path)
            switch path {
            case "refresh": return try authReply(request, 200, renewedBody)
            case "forbidden": return try authReply(request, 403, #"{"msg":"没有权限"}"#)
            case "submit": return try authReply(request, 503, invalidSessionBody)
            default: return try authReply(request, 200, invalidSessionBody)
            }
        }
        for path in ["forbidden", "downloads/confirm/submit", "write"] {
            do {
                let _: NastoolCommandResponse = try await api.companion(path, body: ["id": 1])
                XCTFail("Expected request rejection")
            } catch { }
        }
        XCTAssertEqual(paths, ["forbidden", "submit", "write", "refresh", "write"])
        XCTAssertEqual(store.credentials?.token, "next")
        let revoked = expectation(description: "Revocation uses refresh grant even after access timeout")
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/row9/api/v1/user/revoke")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer rotated")
            revoked.fulfill()
            return try authReply(request, 200, #"{"code":0,"success":true}"#)
        }
        try store.logout()
        XCTAssertNil(try vault.load())
        await fulfillment(of: [revoked], timeout: 2)
    }
}

private let renewedBody = #"{"code":0,"success":true,"data":{"token":"next","refresh_token":"rotated","expires_in":7200}}"#
private let invalidSessionBody = #"{"code":403,"success":false,"error":"invalid_session"}"#

private func authReply(_ request: URLRequest, _ code: Int, _ body: String) throws -> (HTTPURLResponse, Data) {
    let url = try XCTUnwrap(request.url)
    return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)), Data(body.utf8))
}
