import SwiftUI
import XCTest
@testable import Row9

private final class WatchProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, String))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let (status, body) = try XCTUnwrap(Self.handler)(request)
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: status,
                                                         httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

final class WatchLaterTests: XCTestCase {
    private let movie = #"{"type":"MOV","item_id":"m","entry_id":"new","mode":"plugin","title":"Film"}"#
    private let series = #"{"type":"TV","item_id":"series","entry_id":"local","mode":"local","title":"Series","tmdbid":"98","year":"2026"}"#
    private let episode = #"{"type":"TV","item_id":"three","series_id":"series","entry_id":"e","mode":"plugin","title":"Series","season":2,"episode":3}"#

    override func tearDown() {
        WatchProtocol.handler = nil
        super.tearDown()
    }

    @MainActor private func makeSession() throws -> CompanionSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WatchProtocol.self]
        return CompanionSession(api: NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://row.invalid")),
            session: URLSession(configuration: config), token: "personal", fallbackToken: "server-key"))
    }

    private func respond(_ json: String, path: String = "watch-later", body: [String: String]? = nil,
                         query: [String: String] = [:], status: Int = 200) {
        WatchProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/v1/mobile/companion/" + path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "personal")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertEqual(request.httpMethod, body == nil ? "GET" : "POST")
            let args = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: args.map { ($0.name, $0.value ?? "") }), query)
            if let body {
                var data = request.httpBody ?? Data()
                if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 1024)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buffer, maxLength: buffer.count)
                        guard n > 0 else { break }
                        data.append(contentsOf: buffer.prefix(n))
                    }
                }
                XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data), body)
            }
            return (status, json)
        }
    }

    private func snapshot(_ mode: String = "local", items: String = "", available: Bool = true,
                          added: Bool = false, revision: String = "rev") -> String {
        #"{"enabled":true,"name":"Viewer","mode":"\#(mode)","added":\#(added),"available":\#(available),"reason":"","revision":"\#(revision)","items":[\#(items)]}"#
    }

    private func target() throws -> WatchTarget {
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"MOV:42","tmdbid":"42","type":"MOV","title":"Film"}"#.utf8))
        let holdings = try JSONDecoder().decode(FilmHoldings.self, from: Data(
            #"{"versions":[],"episodes":{},"complete":true,"local":true,"item_id":"m","media_server":"jellyfin"}"#.utf8))
        XCTAssertNil(WatchTarget(film: film, holdings: nil))
        return try XCTUnwrap(WatchTarget(film: film, holdings: holdings))
    }

    @MainActor func testCapabilityRequiresBothPermissionsAndLosingAccessClearsData() async throws {
        let session = try makeSession()
        respond(#"{"permissions":["探索","我的媒体库"],"watchLater":true}"#, path: "capabilities")
        await session.connect()
        XCTAssertTrue(session.canWatchLater)
        let store = session.watchLater
        respond(snapshot(items: movie))
        await store.reload()
        XCTAssertEqual(store.snapshot?.items.count, 1)
        XCTAssertNil(try makeSession().watchLater.snapshot)
        let request = try XCTUnwrap(store.snapshot?.request(target()))
        for payload in [#"{"permissions":["探索","我的媒体库"]}"#, #"{"permissions":["探索"],"watchLater":true}"#,
                        #"{"permissions":["我的媒体库"],"watchLater":true}"#] {
            respond(payload, path: "capabilities")
            await session.connect()
            XCTAssertFalse(session.canWatchLater)
            WatchProtocol.handler = nil
            await store.reload()
            let blocked = await store.add(request)
            XCTAssertNil(blocked)
            XCTAssertNil(store.snapshot)
        }
    }

    @MainActor func testOpenDetailRechecksLibraryWhenPermissionsArriveLate() async throws {
        let session = try makeSession()
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data(
            #"{"key":"MOV:42","tmdbid":"42","type":"MOV","title":"Test"}"#.utf8))
        let opened = XCTestExpectation(description: "Detail opened before capabilities")
        let queue = XCTestExpectation(description: "Look up watch state after matching a local item")
        let response = snapshot()
        WatchProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            switch path {
            case "/api/v1/mobile/companion/films/MOV/42/info":
                opened.fulfill()
                return (200, "{}")
            case "/api/v1/mobile/companion/capabilities":
                return (200, #"{"permissions":["探索","我的媒体库"],"watchLater":true}"#)
            case "/api/v1/mobile/companion/films/MOV/42/library":
                return (200, #"{"versions":[],"episodes":{},"complete":true,"local":true,"item_id":"m","media_server":"jellyfin"}"#)
            case "/api/v1/mobile/companion/watch-later":
                queue.fulfill()
                return (200, response)
            default:
                XCTFail("Unexpected request \(path)")
                return (404, "{}")
            }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.rootViewController = UIHostingController(rootView:
            MovieSheet(session: session, film: film).environment(\.scenePhase, .active))
        window.isHidden = false
        let first = await XCTWaiter.fulfillment(of: [opened], timeout: 2)
        XCTAssertEqual(first, .completed)
        await session.connect()
        let second = await XCTWaiter.fulfillment(of: [queue], timeout: 2)
        XCTAssertEqual(second, .completed)
    }

    @MainActor func testOneOffAddKeepsDefaultAndDuplicateSelectsSameEntryForRemoval() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        respond(snapshot())
        await store.reload()
        let request = try XCTUnwrap(store.snapshot?.request(target(), once: .plugin))
        let add = ["revision": "rev", "action": "add", "mode": "plugin", "item_id": "m"]
        respond(snapshot(items: movie, added: true), body: add)
        let result = await store.add(request)
        let entry = try XCTUnwrap(result)
        XCTAssertEqual(store.snapshot?.mode, .local)
        respond(snapshot(items: movie), body: add)
        let duplicate = await store.add(request)
        XCTAssertEqual(duplicate, entry)
        XCTAssertEqual(store.snapshot?.items, [entry])
        respond(snapshot(), body: ["revision": "rev", "action": "remove", "mode": "plugin",
                                    "item_id": "m", "entry_id": "new"])
        let removed = await store.remove(entry, revision: "rev")
        XCTAssertTrue(removed)
        WatchProtocol.handler = nil
        let repeated = await store.remove(entry, revision: "rev")
        XCTAssertFalse(repeated)
    }

    @MainActor func testRemovingOneMovieEntryKeepsItsOtherDestinationAndRejectsStaleTaps() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        let local = movie.replacingOccurrences(of: "plugin", with: "local")
            .replacingOccurrences(of: "new", with: "personal")
        respond(snapshot(items: movie + "," + local))
        await store.reload()
        let state = try XCTUnwrap(store.snapshot)
        let title = try target()
        let selected = try XCTUnwrap(state.entries(for: title).first { $0.mode == .local })
        respond(snapshot(items: movie), body: ["action": "remove", "item_id": "m", "entry_id": "personal",
                                             "mode": "local", "revision": state.revision])
        let removed = await store.remove(selected, revision: state.revision)
        XCTAssertTrue(removed)
        XCTAssertEqual(store.snapshot?.entries(for: title).map(\.mode), [.plugin])
        WatchProtocol.handler = nil
        let stale = await store.remove(selected, revision: state.revision)
        XCTAssertFalse(stale)
        XCTAssertEqual(store.snapshot?.entries(for: title).map(\.mode), [.plugin])
    }

    @MainActor func testAddOnlyConfirmsTheRequestedItemAndMode() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        respond(snapshot())
        await store.reload()
        let request = try XCTUnwrap(store.snapshot?.request(target(), once: .plugin))
        let add = ["revision": "rev", "action": "add", "mode": "plugin", "item_id": "m"]
        for other in [series, movie.replacingOccurrences(of: "plugin", with: "local")] {
            respond(snapshot(items: other, added: true), body: add)
            let entry = await store.add(request)
            XCTAssertNil(entry)
            XCTAssertNotNil(store.error)
        }
    }

    @MainActor func testPreferenceDoesNotFallbackOnUnavailablePluginOrStaleRevision() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        respond(snapshot())
        await store.reload()
        let old = try XCTUnwrap(store.snapshot?.request(target()))
        respond(snapshot("plugin"), body: ["revision": "rev", "action": "preference", "mode": "plugin"])
        await store.save(.plugin, revision: "rev")
        XCTAssertEqual(store.snapshot?.mode, .plugin)
        respond(snapshot("plugin", available: false, revision: "new"))
        await store.reload()
        WatchProtocol.handler = nil
        XCTAssertNil(try store.snapshot?.request(target()))
        XCTAssertNotNil(try store.snapshot?.request(target(), once: .local))
        let stale = await store.add(old)
        XCTAssertNil(stale)
        await store.save(.local, revision: "rev")
        XCTAssertEqual(store.snapshot?.mode, .plugin)
        respond(#"{"msg":"绑定已变更"}"#, body: ["revision": "new", "action": "preference", "mode": "local"], status: 409)
        await store.save(.local, revision: "new")
        XCTAssertNil(store.snapshot)
        XCTAssertEqual(store.error, "绑定已变更")
    }

    @MainActor func testFailedPreferenceKeepsOnlyTheLastChoiceAndRechecksBeforeRetrying() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        let old = snapshot(items: movie)
        let saved = snapshot("plugin", items: movie)
        respond(old)
        await store.reload()
        let fields = ["revision": "rev", "action": "preference", "mode": "plugin"]
        respond(#"{"msg":"暂时不可用"}"#, body: fields, status: 503)
        await store.save(.plugin, revision: "rev")
        XCTAssertNil(store.snapshot)
        XCTAssertEqual(store.failedPreference?.previous, .local)
        XCTAssertEqual(store.failedPreference?.requested, .plugin)
        XCTAssertEqual(store.error, "暂时不可用")
        var calls: [String] = []
        WatchProtocol.handler = { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            return (200, request.httpMethod == "GET" ? old : saved)
        }
        await store.retryPreference()
        XCTAssertEqual(calls, ["GET", "POST"])
        XCTAssertEqual(store.snapshot?.mode, .plugin)
        XCTAssertNil(store.failedPreference)
        XCTAssertNil(store.error)
        WatchProtocol.handler = nil
        await store.save(.plugin, revision: "rev")
        await store.retryPreference()
    }

    @MainActor func testRetryDoesNotRewriteAppliedPreferencesOrCrossAccounts() async throws {
        for latest in [snapshot("plugin"), snapshot(revision: "new"), snapshot(available: false)] {
            let store = try makeSession().watchLater
            store.setAccess(true)
            respond(snapshot())
            await store.reload()
            WatchProtocol.handler = { _ in throw URLError(.timedOut) }
            await store.save(.plugin, revision: "rev")
            XCTAssertEqual(store.failedPreference?.previous, .local)
            await store.retryPreference()
            XCTAssertNotNil(store.failedPreference)
            respond(latest) // Only a read is allowed for these responses.
            await store.retryPreference()
            XCTAssertNil(store.failedPreference)
            XCTAssertNil(store.error)
            XCTAssertNotNil(store.snapshot)
        }
    }

    @MainActor func testLosingAccessClearsPendingPreference() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        respond(snapshot())
        await store.reload()
        WatchProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await store.save(.plugin, revision: "rev")
        store.setAccess(false)
        XCTAssertNil(store.failedPreference)
        XCTAssertNil(store.snapshot)
        XCTAssertNil(store.error)
        WatchProtocol.handler = nil
        store.setAccess(true)
        await store.retryPreference()
    }

    func testOneTimeChoicesOnlyIncludeAvailableDestinationsAndAllowAnotherEpisode() throws {
        func choices(_ body: String, _ target: WatchTarget) throws -> [WatchMode] {
            let state = try JSONDecoder().decode(WatchSnapshot.self, from: Data(body.utf8))
            return state.oneTimeModes(for: target)
        }
        let film = try target()
        XCTAssertEqual(try choices(snapshot(), film), [.plugin, .local])
        XCTAssertEqual(try choices(snapshot(available: false), film), [.local])
        XCTAssertEqual(try choices(snapshot(items: movie), film), [.local])
        let local = movie.replacingOccurrences(of: "plugin", with: "local")
        XCTAssertEqual(try choices(snapshot(items: movie + "," + local), film), [])
        let show = try JSONDecoder().decode(WatchEntry.self, from: Data(series.utf8))
        let seriesTarget = try XCTUnwrap(WatchTarget(film: CompanionFilm(watchEntry: show), holdings: nil))
        XCTAssertEqual(try choices(snapshot(items: series + "," + episode), seriesTarget), [.plugin])
    }

    @MainActor func testLocalQueueRemainsExplicitWhenPluginIsOffline() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        respond(snapshot("plugin", available: false))
        await store.reload()
        let local = try XCTUnwrap(store.snapshot?.request(target(), once: .local))
        let row = movie.replacingOccurrences(of: "plugin", with: "local")
        respond(snapshot("plugin", items: row, available: false, added: true),
                body: ["action": "add", "revision": "rev", "mode": "local", "item_id": "m"])
        let entry = await store.add(local)
        XCTAssertEqual(entry?.mode, .local)
        XCTAssertEqual(store.snapshot?.mode, .plugin)
        respond(snapshot("plugin", items: row.replacingOccurrences(of: "new", with: "replacement")))
        await store.reload()
        WatchProtocol.handler = nil
        let removed = await store.remove(try XCTUnwrap(entry), revision: "rev")
        XCTAssertFalse(removed)
        XCTAssertEqual(store.snapshot?.items.first?.entry_id, "replacement")
    }

    func testTargetAcceptsJellyfinUUIDVariantsButNotAmbiguousOrOtherServers() throws {
        let id = "EDAC23CB-F000-49C4-92EE-8588D7EADE00"
        let card = #"{"key":"local:1","title":"Sample","type":"MOV","media_server":"jellyfin","item_id":"\#(id)","local":true}"#
        let decoder = JSONDecoder()
        let film = try decoder.decode(CompanionFilm.self, from: Data(card.utf8))
        let target = try XCTUnwrap(WatchTarget(film: film, holdings: nil))
        let row = movie.replacingOccurrences(of: #""m""#, with: #""edac23cbf00049c492ee8588d7eade00""#)
        let response = try decoder.decode(WatchSnapshot.self, from: Data(snapshot(items: row).utf8))
        XCTAssertEqual(response.entries(for: target).count, 1)
        let emby = try decoder.decode(CompanionFilm.self, from: Data(card.replacingOccurrences(of: "jellyfin", with: "emby").utf8))
        XCTAssertNil(WatchTarget(film: emby, holdings: nil))
        let selection = try decoder.decode(FilmHoldings.self, from: Data(
            #"{"versions":[],"episodes":{},"complete":true,"local":true,"item_id":"","media_server":"jellyfin"}"#.utf8))
        XCTAssertNil(WatchTarget(film: film, holdings: selection))
    }

    @MainActor func testSeriesRequiresExplicitUnplayedEpisodeAndTransferID() async throws {
        let store = try makeSession().watchLater
        store.setAccess(true)
        respond(snapshot(items: series))
        await store.reload()
        let original = try XCTUnwrap(store.snapshot?.items.first)
        let film = CompanionFilm(watchEntry: original)
        XCTAssertEqual(film.mediaID, "98")
        let target = try XCTUnwrap(WatchTarget(film: film, holdings: nil))
        let request = try XCTUnwrap(store.snapshot?.request(target, once: .plugin, moving: original))
        XCTAssertTrue(request.needsEpisode)
        respond("""
            {"items":[{"item_id":"one","season":2,"episode":1,"played":true,"in_progress":false,"title":"1"},
                      {"item_id":"two","season":2,"episode":2,"played":false,"in_progress":true,"title":"2"},
                      {"item_id":"three","season":2,"episode":3,"played":false,"in_progress":false,"title":"3"}]}
            """, path: "watch-later/episodes", query: ["revision": "rev", "item_id": "series"])
        let episodes = try await store.episodes(request)
        WatchProtocol.handler = nil
        let noEpisode = await store.add(request)
        XCTAssertNil(noEpisode)
        for item in episodes.prefix(2) {
            let blocked = await store.add(request, episode: item)
            XCTAssertNil(blocked)
        }
        respond(snapshot(items: episode, added: true), body: ["revision": "rev", "action": "add", "mode": "plugin",
                                                             "item_id": "three", "move_entry_id": "local"])
        let moved = await store.add(request, episode: episodes.last)
        XCTAssertEqual(moved?.mode, .plugin)
        XCTAssertEqual(store.snapshot?.items, [try XCTUnwrap(moved)])
        XCTAssertEqual(store.snapshot?.entries(for: target).first?.item_id, "three")
        XCTAssertEqual(store.snapshot?.items.first.map { CompanionFilm(watchEntry: $0).item_id }, "series")
    }
}
