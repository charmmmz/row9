import Foundation
import Testing

@testable import Row9

private let versionKey = String(repeating: "a", count: 64)

/// Each session has its own host so these fixtures can run concurrently.
private final class SubtitleProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try #require(request.url)
            let (status, body) = try reply(url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func reply(_ url: URL) throws -> (Int, String) {
        let host = url.host ?? ""
        guard request.value(forHTTPHeaderField: "Authorization") == "personal",
              !request.httpShouldHandleCookies, url.path.hasPrefix("/api/v1/mobile/companion/") else {
            throw URLError(.userAuthenticationRequired)
        }
        if url.lastPathComponent == "capabilities" {
            if host.hasPrefix("upgrade") {
                return (200, #"{"permissions":["我的媒体库","资源搜索","下载管理"],"resourceReview":true}"#)
            }
            if host == "center.invalid" {
                return (200, #"{"permissions":["我的媒体库","下载管理"],"subtitleManagement":true,"subtitleCenter":true}"#)
            }
            if host == "legacy.invalid" { return (200, #"{"permissions":["我的媒体库","下载管理"]}"#) }
            if host == "denied.invalid" { return (200, #"{"permissions":["下载管理"],"subtitleManagement":true}"#) }
            if host == "readonly.invalid" { return (200, #"{"permissions":["我的媒体库"],"subtitleManagement":true}"#) }
            return (200, #"{"permissions":["我的媒体库","下载管理","媒体整理"],"subtitleManagement":true}"#)
        }
        if host == "center.invalid", url.lastPathComponent == "subtitle-center" {
            let refresh = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "refresh" }?.value
            return (200, #"""
            {"items":[{"id":"series","film":{"key":"TV:42","type":"TV","title":"Demo","tmdbid":"42","item_id":"parent"},
              "entries":[{"id":"episode-a","season":2,"episode":4,"writable":true,"state":"missing","track":null,
                "version":{"item_id":"series","file_key":"\#(versionKey)","file":"S02E04.mkv"}}],"others":[]}],
              "issues":1,"scanning":\#(refresh == "1"),"updating":\#(refresh == "changes"),
              "indexed":true,"active":false,"engine":true,"counts":{"missing":1},"formats":["SRT"],
              "sources":[],"languages":[],"page":1,"pages":1,"total":1,"skipped":0,"warning":"","checked":1,"expected":1}
            """#)
        }
        if url.lastPathComponent == "subtitle-preferences" {
            let mode = host == "skip.invalid" ? "skip" : "ask"
            return (200, #"{"language":"zh-CN","duplicate":"\#(mode)"}"#)
        }
        if host.hasPrefix("upgrade") {
            if url.path.hasSuffix("/searches/compare") {
                return (200, """
                {"running":false,"items":[{"id":1,"tmdbid":"12","kind":"TV","episode":"S02"},
                 {"id":2,"tmdbid":"12","kind":"TV","episode":"S02E03","torrent_name":"Film.2160p"},
                 {"id":3,"tmdbid":"12","kind":"TV","episode":"S02E04"},
                 {"id":4,"tmdbid":"13","kind":"TV","episode":"S02E03"},
                 {"id":5,"tmdbid":"12","kind":"TV","episode":"S02E03","available":false}]}
                """)
            }
            guard url.path.hasSuffix("/films/TV/12/library"), url.query?.contains("item=series") == true,
                  url.query?.contains("season=2") == true else { throw URLError(.badURL) }
            let key = host == "upgrade.invalid" ? versionKey : String(repeating: "b", count: 64)
            return (200, #"""
            {"local":true,"complete":true,"server":"jellyfin","versions":[],"episodes":{"3":[
             {"file":"another.mkv","item_id":"other","file_key":"\#(versionKey)"},
             {"file":"target.mkv","item_id":"series","file_key":"\#(key)"}]}}
            """#)
        }
        guard request.httpMethod == "POST", url.path.hasPrefix("/api/v1/mobile/companion/library/subtitles/") ||
                url.path.hasPrefix("/api/v1/mobile/companion/library/versions/") else {
            throw URLError(.badURL)
        }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let args = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        guard args["item"] as? String == "series", args["mid"] as? String == "local",
              args["kind"] as? String == "TV", args["season"] as? Int == 2, args["episode"] as? Int == 3,
              args["key"] as? String == versionKey, args["path"] == nil else { throw URLError(.badURL) }
        if url.path.contains("/library/versions/") {
            guard args["server"] as? String == "jellyfin" else { throw URLError(.badURL) }
            if url.lastPathComponent == "preview", args.count == 7 {
                return (200, #"{"path":"/library/episode.mkv","size":7500000000,"links":2,"ticket":"check"}"#)
            }
            if url.lastPathComponent == "remove", args["ticket"] as? String == "full-ticket",
               args["scope"] as? String == "full", args["confirmed"] as? Bool == true, args.count == 10 {
                return (200, #"{"removed":true,"refreshed":true}"#)
            }
            guard url.lastPathComponent == "remove", args["ticket"] as? String == "check",
                  args["confirmed"] as? Bool == true, args.count == 9 else { throw URLError(.badURL) }
            return (200, #"{"removed":true,"refreshed":false}"#)
        }
        switch url.lastPathComponent {
        case "list":
            if ["manual.invalid", "readonly.invalid", "sync-expired.invalid"].contains(host) {
                return (200, """
                {"tracks":[{"file":"Film.zh.srt","external":true,"label":"简体中文","sync_ticket":"handle"},
                           {"label":"English","external":false,"sync_ticket":"embedded"}],
                 "known":true,"chinese":true,"reason":"请配置 Assrt"}
                """)
            }
            if host == "running.invalid" {
                return (200, #"{"tracks":[{"external":true,"label":"简中","sync":{"state":"running"}}],"known":true,"reason":""}"#)
            }
            if host == "pending.invalid" {
                return (200, #"{"tracks":[{"file":"c.ass","label":"Chinese","external":true,"indexed":false}],"chinese":true,"known":true,"reason":""}"#)
            }
            let reason = host == "unconfigured.invalid" ? "请配置 Assrt" : ""
            return (200, #"{"tracks":[{"label":"English","external":false,"format":"SRT"}],"known":true,"reason":"\#(reason)"}"#)
        case "sync":
            guard args["ticket"] as? String == "handle", args.count == 7 else { throw URLError(.badURL) }
            if host == "manual.invalid" { return (200, #"{"sync":{"state":"queued"}}"#) }
            return (409, #"{"msg":"请刷新字幕列表"}"#)
        case "search":
            if host == "noresults.invalid" { return (200, #"{"results":[]}"#) }
            if host == "sources.invalid" {
                return (200, """
                {"sources":["assrt","opensubtitles"],"results":[
                 {"candidate":"one","name":"Film.S02E03","language":"简体中文","format":"SRT","release":"2160p",
                  "source":"opensubtitles","filename_match":true,"match":false,"rate":""},
                 {"candidate":"two","name":"Film","language":"繁体中文","format":"ASS","release":"",
                  "source":"assrt","match":false,"rate":""}]}
                """)
            }
            if host == "multiple.invalid" {
                return (200, """
                {"results":[
                 {"candidate":"one","name":"Film.Chs","language":"简体中文","format":"SRT","release":"2160p",
                  "source":"opensubtitles","hash_match":true,"match":false,"rate":"23.976 fps"},
                 {"candidate":"two","name":"Film","language":"中文","format":"SRT","release":"2160p",
                  "source":"opensubtitles","match":false,"rate_mismatch":true,"rate":"24 fps","video_rate":"23.976 fps"}
                ],"warnings":["Assrt 搜索失败"]}
                """)
            }
            return (200, """
            {"results":[
             {"candidate":"one","name":"Title.S02E03","language":"简英双语","format":"ASS","release":"2160p","rate":"","match":true},
             {"candidate":"two","name":"Title.S02E03","language":"英语","format":"SRT","release":"","rate":"","match":false}
            ]}
            """)
        case "preview":
            guard args["candidate"] as? String == "one" else { throw URLError(.badURL) }
            if host == "expired.invalid" { return (409, #"{"msg":"请重新搜索字幕"}"#) }
            if host.hasPrefix("auto") {
                return (200, """
                {"options":[{"ticket":"third","file":"c.ass","copy":"c.ass","can_replace":false,"can_sync":true},
                            {"ticket":"english","file":"en.ass","copy":"en.ass","can_replace":false}]}
                """)
            }
            return (200, """
            {"options":[{"ticket":"first","file":"a.ass","copy":"a.1.ass","replace":"a.ass","can_replace":true},
                        {"ticket":"second","file":"b.ass","copy":"b.1.ass","replace":"b.ass","can_replace":false},
                        {"ticket":"third","file":"c.ass","copy":"c.ass","replace":null,"can_replace":false}]}
            """)
        case "save":
            if host == "auto.invalid" {
                guard args["sync"] as? Bool == true else { throw URLError(.badURL) }
                return (200, #"{"file":"c.ass","replaced":false,"sync":{"state":"failed"}}"#)
            }
            guard args["sync"] == nil else { throw URLError(.badURL) }
            if args["ticket"] as? String == "english" {
                return (200, #"{"file":"en.ass","replaced":false}"#)
            }
            if host == "changed.invalid" { return (409, #"{"msg":"文件已变化"}"#) }
            if host == "timeout.invalid" { throw URLError(.timedOut) }
            if args["ticket"] as? String == "first", args["mode"] as? String == "replace",
               args["confirmed"] as? Bool == true {
                return (200, #"{"file":"a.ass","replaced":true}"#)
            }
            if args["ticket"] as? String == "third", args["mode"] as? String == "copy",
               args["confirmed"] as? Bool == false {
                return (200, #"{"file":"c.ass","replaced":false}"#)
            }
            throw URLError(.badURL)
        default: throw URLError(.unsupportedURL)
        }
    }
}

@MainActor
struct SubtitleTests {
    @Test func removalUsesPersonalAccessAndUpdatesOnlyOneVersion() async throws {
        let session = try await connected("removal")
        let removal = VersionRemovalRequest(target: try target(), server: "jellyfin")
        let preview = try await removal.preview(using: session.api)
        #expect(preview.links == 2 && preview.size == 7_500_000_000)
        #expect(!preview.canDeleteBoth && preview.reclaimed(both: true) == 0)
        let full: VersionRemovalRequest.Preview = try decode(#"""
        {"ticket":"check","size":1200,"path":"/library/episode.mkv","links":2,
         "download":{"ticket":"full-ticket","path":"/download/episode.mkv","name":"Film.S02E03","client":"qBittorrent"}}
        """#)
        #expect(full.canDeleteBoth && full.reclaimed(both: false) == 0 && full.reclaimed(both: true) == 1200)
        let allRemoved = try await removal.remove(full, both: true, using: session.api)
        #expect(allRemoved)
        let refreshed = try await removal.remove(preview, using: session.api)
        #expect(!refreshed)
        var stock: FilmHoldings = try decode(#"""
        {"local":true,"complete":true,"can_delete_versions":true,"versions":[],"episodes":{
          "3":[{"item_id":"series","file_key":"\#(versionKey)"}],"4":[{"item_id":"series","file":"other"}]}}
        """#)
        stock.removeVersion(removal.target, season: 1)
        #expect(stock.storedEpisodes == [3, 4])
        stock.removeVersion(removal.target, season: 2)
        #expect(stock.storedEpisodes == [4] && stock.local)
    }

    @Test(arguments: ["upgrade", "upgrade-stale"])
    func upgradeFiltersPacksAndRequiresSelectedFile(_ host: String) async throws {
        let session = try await connected(host)
        let film: CompanionFilm = try decode(#"{"key":"TV:12","type":"TV","tmdbid":12,"title":"Film"}"#)
        let file: FilmHoldings.Version = try decode(#"{"item_id":"series","file_key":"\#(versionKey)"}"#)
        let target = try #require(LibraryVersionTarget(film: film, file: file, season: 2, episode: 3))
        let entry = VersionEntry(title: "Film", searchID: "compare", upgrade: target)
        let store = VersionStore(session: session, entry: entry)
        await store.load()
        #expect(store.page == .compare && store.releases.map(\.id) == [2])
        #expect(!store.baselineReady)
        await store.refreshLibrary()
        let candidate = try #require(store.current)
        store.confirm(candidate)
        if host == "upgrade" {
            #expect(store.file?.file == "target.mkv" && store.baselineReady)
            #expect(store.page == .confirm)
        } else {
            #expect(store.file == nil && !store.baselineReady && store.page == .compare)
        }
    }

    @Test func centerUsesPersonalAccessAndExactVersionAcrossPages() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SubtitleProtocol.self]
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://center.invalid")),
                                   session: URLSession(configuration: config), token: "personal", fallbackToken: "shared")
        let session = CompanionSession(api: api)
        await session.connect()
        #expect(session.subtitleCenter)
        let store = SubtitleCenterStore(session: session)
        await store.load()
        #expect(store.result?.refreshing == false)
        #expect(store.pollInterval == 30)
        await store.load(.changes)
        #expect(store.pollInterval == 2)
        #expect(store.result?.updating == true)
        #expect(store.result?.scanning == false)
        #expect(store.visible.count == 1)
        await store.load(.rebuild)
        #expect(store.result?.scanLabel == "正在核对片库 1 / 1")
        #expect(store.result?.scanning == true)
        await store.load()
        let first = try #require(store.visible.first)
        #expect(first.target.item == "series")
        #expect(first.target.episodeLabel == "S02E04")
        #expect(first.target.key == versionKey)
        #expect(first.target.mid == "42")
        store.changeBatch()
        store.toggle(store.visible)
        #expect(store.chosen(.fill).count == 1)
        #expect(store.chosen(.sync).isEmpty)
        let fields = first.fields(.fill, source: "assrt", auto: true)
        #expect(fields["selection"] as? String == "episode-a")
        #expect(fields["source"] as? String == "assrt")
        #expect(fields["episode"] as? Int == 4)
        #expect(fields["file"] == nil)
        let previous = store.query
        store.query.page = 2
        store.change(previous)
        #expect(store.picks.count == 1)
        store.query.language = "eng"
        store.change(previous)
        #expect(store.picks.isEmpty)
        #expect(store.query.page == 1)
    }

    @Test func earlierServersKeepSingleFileManagementWithoutCenter() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SubtitleProtocol.self]
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://readonly.invalid")),
                                   session: URLSession(configuration: config), token: "personal")
        let session = CompanionSession(api: api)
        await session.connect()
        #expect(session.subtitleManagement)
        #expect(!session.subtitleCenter)
    }
    private func decode<T: Decodable>(_ body: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(body.utf8))
    }

    private func target() throws -> SubtitleTarget {
        let series: CompanionFilm = try decode(#"{"key":"local:A","type":"TV","title":"Film","item_id":"other"}"#)
        let file: FilmHoldings.Version = try decode(#"{"item_id":"series","file_key":"\#(versionKey)"}"#)
        return try #require(SubtitleTarget(film: series, file: file, season: 2, episode: 3))
    }

    private func connected(_ host: String) async throws -> CompanionSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SubtitleProtocol.self]
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://\(host).invalid")),
                                   session: URLSession(configuration: config), token: "personal", fallbackToken: "shared")
        let session = CompanionSession(api: api)
        await session.connect()
        return session
    }

    private func manager(_ host: String) async throws -> SubtitleStore {
        try await SubtitleStore(session: connected(host), target: target())
    }

    @Test(arguments: ["legacy", "denied", "readonly", "unconfigured"])
    func readAccessAndServerCapabilityGateWrites(host: String) async throws {
        let store = try await manager(host)
        await store.refresh()
        #expect((store.listing != nil) == ["readonly", "unconfigured"].contains(host))
        #expect(!store.canSearch)
        await store.search()
        #expect(store.page == .library)
        #expect(store.results.isEmpty)
    }

    @Test func movieUsesTheFileOwnerRegardlessOfEntryPoint() throws {
        let copy: FilmHoldings.Version = try decode(#"{"item_id":"copy-b","file_key":"\#(versionKey)"}"#)
        for source in [#"{"type":"MOV","key":"MOV:12","tmdbid":12,"title":"Film"}"#,
                       #"{"type":"MOV","key":"m","tmdbid":"12","item_id":"copy-a","title":"Film"}"#] {
            let film: CompanionFilm = try decode(source)
            let t = try #require(SubtitleTarget(film: film, file: copy, season: 1, episode: nil))
            #expect(t.item == "copy-b")
            #expect(t.mid == "12" && t.season == 0 && t.episode == 0)
            let unknown: FilmHoldings.Version = try decode(#"{"file_key":"\#(versionKey)"}"#)
            #expect(SubtitleTarget(film: film, file: unknown, season: 1, episode: nil) == nil)
        }
    }

    @Test func providerFilterCombinesWithLanguageAndFormatAndSurvivesPreview() async throws {
        let store = try await manager("sources")
        await store.refresh()
        await store.search()
        #expect(store.sources == ["assrt", "opensubtitles"])
        store.resetFilters()
        store.sourceFilter = "opensubtitles"
        store.format = "ASS"
        #expect(store.visibleResults.isEmpty)
        store.format = "SRT"
        store.language = .simplified
        let item = try #require(store.visibleResults.first)
        #expect(item.matchLabel == "文件名匹配" && item.matched && item.provider == "OpenSubtitles")
        await store.preview(item)
        #expect(store.page == .review)
        store.back()
        #expect(store.sourceFilter == "opensubtitles")
        await store.search()
        #expect(store.visibleResults.map(\.id) == ["one"])
        store.resetFilters()
        #expect(store.visibleResults.map(\.id) == ["one", "two"])
        let legacy: SubtitleCandidate = try decode(#"{"candidate":"old","name":"Film","language":"中文","format":"SRT","release":"","match":false,"rate":""}"#)
        #expect(legacy.sourceID == "assrt" && !legacy.matched)
    }

    @Test func subtitleSourcesAndFrameRatesKeepUnknownScriptDistinct() async throws {
        let legacy: SubtitleListing = try decode(#"{"tracks":[],"known":true,"reason":""}"#)
        let plugin: SubtitleListing = try decode(#"{"tracks":[],"known":true,"reason":"","sources":["opensubtitles"]}"#)
        #expect(legacy.searchNote.contains("Assrt") && !legacy.searchNote.contains("OpenSubtitles"))
        #expect(plugin.searchNote.contains("OpenSubtitles") && !plugin.searchNote.contains("Assrt"))
        let store = try await manager("multiple")
        await store.refresh()
        await store.search()
        #expect(store.searchWarnings == ["Assrt 搜索失败"])
        store.language = .simplified
        #expect(store.visibleResults.count == 1)
        let exact = try #require(store.visibleResults.first)
        #expect(exact.matched && exact.matchLabel == "文件哈希匹配" && exact.provider == "OpenSubtitles")
        let drift = try #require(store.results.last)
        #expect(!drift.matched && drift.matchLabel == "帧率不同")
        #expect(drift.rateWarning?.contains("23.976 fps") == true)
    }

    @Test func syncIsBoundToTheSelectedExternalTrackAndDoesNotRequireAssrt() async throws {
        let store = try await manager("manual")
        await store.refresh()
        let listing = try #require(store.listing)
        let entry = listing.tracks[0]
        #expect(!store.canSearch && store.canSync(entry))
        #expect(!store.canSync(listing.tracks[1]))
        let other: SubtitleListing = try decode("""
            {"known":true,"reason":"","tracks":[{"label":"另一份","external":true,"sync_ticket":"other"}]}
            """)
        await store.sync(other.tracks[0])
        #expect(store.listing === listing)
        await store.sync(entry)
        #expect(store.error == nil && store.listing !== listing)
        let readOnly = try await manager("readonly")
        await readOnly.refresh()
        #expect(!readOnly.canSync(entry))
        let expired = try await manager("sync-expired")
        await expired.refresh()
        let stale = try #require(expired.listing?.tracks.first)
        await expired.sync(stale)
        #expect(expired.error == "请刷新字幕列表")
        let running = try await manager("running")
        await running.refresh()
        #expect(running.followingSync)
        #expect(!running.canSync(try #require(running.listing?.tracks.first)))
    }

    @Test(arguments: ["auto", "auto-off", "auto-english"])
    func onlyRequestSyncWhenOfferedAndEnabled(host: String) async throws {
        let store = try await manager(host)
        await store.refresh()
        await store.search()
        let result = try #require(store.visibleResults.first)
        await store.preview(result)
        #expect(store.selected?.can_sync == true && store.autoSync)
        if host == "auto-off" { store.autoSync = false }
        if host == "auto-english" { store.select("english") }
        await store.save()
        #expect(store.notice != nil && store.saveIssue == nil)
        #expect((store.notice?.contains("校准未启动") == true) == (host == "auto"))
    }

    @Test func timingReportsTheAppliedOffsetAndKeepsReviewDistinctFromSuccess() throws {
        let delayed: SubtitleSync = try decode(#"{"state":"synced","offset_ms":23946,"confidence":0.98}"#)
        let advanced: SubtitleSync = try decode(#"{"state":"synced","offset_ms":-500}"#)
        let review: SubtitleSync = try decode(#"{"state":"review"}"#)
        #expect(delayed.summary.contains("延后 23.946 秒"))
        #expect(advanced.summary.contains("提前 0.500 秒"))
        #expect(review.summary.contains("核对片源") && !review.active)
        #expect(delayed.adjustmentText == "整体延后 23.946 秒")
        #expect(advanced.adjustmentText == "整体提前 0.500 秒")
        #expect(review.adjustmentText == "未调整时间轴")
    }

    @Test func adjustmentShowsMeasuredSegmentsAboveConfidence() throws {
        let result: SubtitleSync = try decode("""
            {"state":"synced","confidence":0.755239,"adjustment":{
              "total":6,"changed":6,"resized":0,"min_ms":9573,"max_ms":10183,
              "segments":[{"first":1,"start_ms":640,"offset_ms":9573,"count":3},
                          {"first":4,"start_ms":5155650,"offset_ms":10183,"count":3}]}}
            """)
        #expect(result.adjustmentText == "分 2 段延后 9.573–10.183 秒 · 6 条")
        let segments = try #require(result.adjustment?.segments)
        #expect(segments.map(\.timestamp) == ["00:00:00.640", "01:25:55.650"])
        #expect(SubtitleSync.shiftText(segments[1].offset_ms) == "延后 10.183 秒")
        let mixed: SubtitleSync = try decode(#"{"state":"synced","adjustment":{"total":6,"changed":5,"resized":1,"min_ms":-348,"max_ms":120}}"#)
        #expect(mixed.adjustmentText == "起止时间提前 0.348 秒至延后 0.120 秒 · 5 / 6 条")
        let aligned: SubtitleSync = try decode(#"{"state":"aligned","offset_ms":40}"#)
        #expect(aligned.adjustmentText == "未调整时间轴")
        let old: SubtitleSync = try decode(#"{"state":"synced"}"#)
        #expect(old.adjustmentText == "无法核对调整量")
        let running: SubtitleSync = try decode(#"{"state":"running"}"#)
        #expect(running.adjustmentText == nil)
    }

    @Test func libraryFiltersApplyToOneFileAndNeverTreatUnknownAsMissing() throws {
        let film: CompanionFilm = try decode(#"{"key":"MOV:12","type":"MOV","tmdbid":12,"title":"Film","item_id":"uhd"}"#)
        let otherKey = String(repeating: "b", count: 64)
        var holdings: FilmHoldings = try decode("""
            {"local":true,"complete":true,"episodes":{},"versions":[
              {"item_id":"uhd","file_key":"\(versionKey)","resolution":"4K","effect":"vision","lossless_surround":true,"chinese":true},
              {"item_id":"hd","file_key":"\(otherKey)","resolution":"1080p","effect":"hdr","lossless_surround":false,"chinese":false},
              {"resolution":"4K","chinese":null},{}]}
            """)
        var filters = ShelfFilters()
        #expect(filters.parameters["subtitles"] == nil)
        filters.chinese = .present
        #expect(filters.parameters["subtitles"] == "yes")
        #expect(filters.selection(in: holdings, film: film, season: 1, episode: nil) == 0)
        filters.chinese = .missing
        #expect(filters.parameters["subtitles"] == "no")
        #expect(holdings.versions.filter(filters.matches).count == 1)
        let selected = try #require(filters.selection(in: holdings, film: film, season: 1, episode: nil))
        let target = try #require(SubtitleTarget(film: film, file: holdings.versions[selected], season: 1, episode: nil))
        #expect(target.item == "hd" && target.key == otherKey)
        for incompatible in [ShelfFilters(lossless: true, chinese: .missing),
                             ShelfFilters(resolution: .uhd, chinese: .missing),
                             ShelfFilters(chinese: .missing, effect: "vision")] {
            #expect(incompatible.selection(in: holdings, film: film, season: 1, episode: nil) == nil)
        }
        holdings.versions.swapAt(0, 1)
        #expect(filters.selection(in: holdings, film: film, season: 1, episode: nil, keeping: target) == 0)
        let incoming: SubtitleListing = try decode("""
            {"chinese":true,"known":true,"reason":"","tracks":[
              {"file":"Film.zh.ass","label":"简体中文","external":true,"indexed":false}]}
            """)
        holdings.updateSubtitles(incoming, for: target, season: 1)
        #expect(holdings.versions[0].chinese == true && holdings.versions[1].subtitles == nil)
        #expect(filters.selection(in: holdings, film: film, season: 1, episode: nil) == nil)
        #expect(filters.selection(in: holdings, film: film, season: 1, episode: nil, keeping: target) == 0)
    }

    @Test func shelfCopiesAreCountedWithinOneEpisodeBeforeMatchingResolution() throws {
        let film: CompanionFilm = try decode(#"{"key":"TV:9","type":"TV","title":"Film","season":1,"spec_episode":2}"#)
        let holdings: FilmHoldings = try decode("""
            {"local":true,"complete":true,"versions":[],"episodes":{
              "1":[{"resolution":"1080p","item_id":"first","file_key":"\(versionKey)"}],
              "2":[{"resolution":"4K"},{"resolution":"1080p","item_id":"second","file_key":"\(versionKey)"}]}}
            """)
        let filters = ShelfFilters(resolution: .fhd, copies: true)
        #expect(filters.parameters == ["copies": "true", "resolution": "1080p"])
        #expect(filters.selection(in: holdings, film: film, season: 1, episode: 1) == nil)
        #expect(filters.selection(in: holdings, film: film, season: 1, episode: 2) == 1)
        #expect(ShelfFilters().parameters.isEmpty)
    }

    @Test func ambiguousOrStaleEpisodeNeedsAnExplicitSelection() throws {
        let film: CompanionFilm = try decode(#"{"key":"TV:9","type":"TV","title":"Film","season":2,"spec_episode":3}"#)
        let copy = #"{"item_id":"series","file_key":"\#(versionKey)","resolution":"4K","chinese":false}"#
        let other = #"{"item_id":"other","file_key":"\#(versionKey)","resolution":"4K","chinese":false}"#
        var holdings: FilmHoldings = try decode("""
            {"local":true,"complete":true,"versions":[],"episodes":{
              "2":[\(other)],"3":[\(copy),\(other)],"4":[{"resolution":"4K","chinese":false}]}}
            """)
        let filters = ShelfFilters(resolution: .uhd, chinese: .missing)
        #expect(filters.initialEpisode(for: film, season: 2, in: holdings) == 3)
        #expect(filters.initialEpisode(for: film, season: 1, in: holdings) == nil)
        #expect(filters.listFormats(for: film, in: holdings) == nil)
        #expect(filters.selection(in: holdings, film: film, season: 2, episode: nil) == nil)
        #expect(filters.selection(in: holdings, film: film, season: 2, episode: 3) == nil)
        #expect(filters.selection(in: holdings, film: film, season: 2, episode: 4) == nil)
        let target = try target()
        #expect(filters.selection(in: holdings, film: film, season: 2, episode: 2, keeping: target) == nil)
        #expect(filters.selection(in: holdings, film: film, season: 2, episode: 2) == 0)
        holdings.episodes["3"]?.reverse()
        #expect(filters.selection(in: holdings, film: film, season: 2, episode: 3, keeping: target) == 1)
        holdings.episodes["3"]?.removeLast()
        #expect(filters.selection(in: holdings, film: film, season: 2, episode: 3, keeping: target) == nil)
        #expect(filters.listFormats(for: film, in: holdings)?.episode == "E03")
        holdings.episodes.removeValue(forKey: "3")
        #expect(filters.initialEpisode(for: film, season: 2, in: holdings) == nil)
        #expect(filters.listFormats(for: film, in: holdings) == nil)
        let noSeason: CompanionFilm = try decode(#"{"key":"TV:9","type":"TV","title":"Film","spec_episode":2}"#)
        #expect(filters.initialEpisode(for: noSeason, season: 1, in: holdings) == nil)
    }

    @Test func savedOnDiskIsNotYetAnIndexedTrack() async throws {
        let store = try await manager("pending")
        await store.refresh()
        let previous = try #require(store.listing)
        await store.search()
        let result = try #require(store.visibleResults.first)
        await store.preview(result)
        store.select("third")
        await store.save()
        #expect(store.listing !== previous)
        #expect(store.notice?.contains("已保存，等待媒体库更新") == true)
        #expect(store.listing?.waitingForIndex("c.ass") == true)
        #expect(store.listing?.waitingForIndex("other.ass") == false)
        let indexed: SubtitleListing = try decode("""
            {"known":true,"reason":"","chinese":true,"tracks":[
              {"file":"c.ass","label":"Chinese","external":true,"indexed":true}]}
            """)
        #expect(!indexed.waitingForIndex("c.ass"))
    }

    @Test func refreshChangesOnlyThisSeasonEpisodeAndFile() throws {
        let file = #"{"item_id":"series","file_key":"\#(versionKey)"}"#
        var holdings: FilmHoldings = try decode("""
            {"local":true,"complete":true,"versions":[],"episodes":{
                "2":[\(file)],"3":[{"item_id":"series","file_key":"other","subtitles":[]},\(file)]
            }}
            """)
        let target = try target()
        let incoming: SubtitleListing = try decode("""
            {"known":false,"reason":"","tracks":[{"label":"Film.zh-CN.assrt.srt","external":true,
              "language":"zh-CN","format":"SRT","file":"Film.zh-CN.assrt.srt","source":"assrt"}]}
            """)
        holdings.updateSubtitles(incoming, for: target, season: 3)
        #expect(holdings.episodes["3"]?[1].subtitles == nil)
        holdings.updateSubtitles(incoming, for: target, season: 2)
        let pending: SubtitleListing = try decode(#"{"known":false,"reason":"","tracks":[]}"#)
        holdings.updateSubtitles(pending, for: target, season: 2)
        #expect(holdings.episodes["3"]?[1].subtitles?.first?.name == "简中")
        #expect(holdings.episodes["3"]?[0].subtitles?.isEmpty == true)
        #expect(holdings.episodes["2"]?[0].subtitles == nil)
    }

    @Test(arguments: ["ask", "skip"])
    func replacementRequiresTheSameTicketAndASecondConfirmation(host: String) async throws {
        let store = try await manager(host)
        await store.refresh()
        #expect(store.canSearch)
        await store.search()
        #expect(store.visibleResults.map(\.id) == ["one"])
        store.language = .english
        #expect(store.visibleResults.count == 2)
        store.format = "ASS"
        let result = try #require(store.visibleResults.first)
        await store.preview(result)
        #expect(store.choice == (host == "skip" ? .skip : .ask))
        await store.save()
        #expect(store.page == .review)
        store.choose(.replace)
        await store.save()
        await store.save(replacing: "wrong")
        #expect(store.page == .review)
        store.select("second")
        store.choose(.replace)
        #expect(store.choice != .replace)
        await store.save(replacing: "first")
        #expect(store.page == .review)
        store.select("first")
        store.choose(.replace)
        await store.save(replacing: "first")
        #expect(store.notice?.contains("已替换") == true)
        #expect(store.addedFile == nil)
        #expect(store.page == .library)
        #expect(store.selected == nil && store.options.isEmpty && store.busy == nil)
    }

    @Test(arguments: ["copy", "changed", "timeout"])
    func noAutomaticReplayAfterSave(host: String) async throws {
        let store = try await manager(host)
        await store.refresh()
        await store.search()
        let result = try #require(store.visibleResults.first)
        await store.preview(result)
        store.select("third")
        #expect(store.choice == .copy)
        await store.save()
        #expect(store.page == .library && store.selected == nil)
        #expect(store.results.isEmpty && store.options.isEmpty && store.candidate == nil)
        #expect(store.addedFile == (host == "copy" ? "c.ass" : nil))
        if host == "copy" {
            #expect(store.notice?.contains("c.ass") == true)
            #expect(store.saveIssue == nil)
        } else if host == "changed" {
            #expect(store.saveIssue == "文件已变化")
            #expect(store.notice == nil)
        } else {
            #expect(store.saveIssue?.contains("请核对字幕列表") == true)
            #expect(store.notice == nil)
        }
    }

    @Test func expiredPreviewCanBeRefreshedWithoutChangingFileOrFilters() async throws {
        let store = try await manager("expired")
        await store.refresh()
        await store.search()
        let result = try #require(store.visibleResults.first)
        store.format = "ASS"
        await store.preview(result)
        #expect(store.page == .results && store.candidate?.id == result.id)
        #expect(store.error == "请重新搜索字幕" && store.selected == nil)
        await store.search()
        #expect(store.candidate == nil && store.error == nil)
        #expect(store.format == "ASS" && store.visibleResults.count == 1)
    }

    @Test func emptySearchCanBeDismissed() async throws {
        let store = try await manager("noresults")
        await store.refresh()
        await store.search()
        #expect(store.page == .results && store.results.isEmpty && store.error == nil && store.busy == nil)
        store.back()
        #expect(store.page == .library)
        #expect(store.listing?.tracks.count == 1)
    }
}
