#if DEBUG && targetEnvironment(simulator)
import GameController
import UIKit

/// Synthetic API only. The pairing UI test uses real local Bonjour with a synthetic ticket.
final class TVFixture: URLProtocol {
    static var enabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["ROW9_UI_TESTING"] == "1" && env["ROW9_TV_FIXTURE"] == "1"
    }

    // XCUIRemote only sends button presses. Treat each press and its native
    // repeat events as one touch for the swipe regression test.
    static let simulateSwipe = enabled && ProcessInfo.processInfo.environment["ROW9_TV_SWIPE"] == "1"

    // XCUIRemote has no touch surface. Drive the real D-pad handler with a
    // writable GameController snapshot, one simulated contact per Play/Pause.
    @MainActor static let dialRemote: GCController? = {
        guard enabled, ProcessInfo.processInfo.environment["ROW9_TV_DIAL"] == "1" else { return nil }
        return GCController.withMicroGamepad()
    }()

    @MainActor private static var movements = ProcessInfo.processInfo.environment["ROW9_TV_TURNS"]?
        .split(separator: ",").compactMap { Int($0) } ?? [1, -1, 7, -7, 7, 1]
    @MainActor private static var replay: Task<Void, Never>?
    @MainActor static var replayDial: (() -> Void)? {
        guard dialRemote != nil else { return nil }
        return { turnDial() }
    }

    @MainActor private static func turnDial() {
        guard let pad = dialRemote?.microGamepad?.dpad, !movements.isEmpty else { return }
        let steps = movements.removeFirst()
        if steps == 0 {
            let touching = pad.xAxis.value != 0
            pad.setValueForXAxis(touching ? 0 : 0.63, yAxis: touching ? 0 : 0.39)
            return
        }
        let count = Int(ProcessInfo.processInfo.environment["ROW9_TV_DIVISIONS"] ?? "") ?? 7
        // A focus assertion can finish before a full turn reaches the end of its trace.
        // Never interleave two fingers on the same simulated D-pad.
        let previous = replay
        replay = Task {
            await previous?.value
            defer { pad.setValueForXAxis(0, yAxis: 0) }
            for i in 0...(abs(steps) * 8) {
                let angle = Double(i * steps.signum()) * .pi / (4 * Double(count))
                pad.setValueForXAxis(Float(sin(angle)), yAxis: Float(cos(angle)))
                do { try await Task.sleep(for: .milliseconds(18)) } catch { return }
            }
        }
    }

    static func invitation(first: Bool) -> TVPairInvitation {
        let short = enabled && first && ProcessInfo.processInfo.environment["ROW9_TV_SHORT_CODE"] == "1"
        return TVPairInvitation(now: Date().addingTimeInterval(short ? 8 - TVPairCode.lifetime : 0))
    }

    static func accountStore() -> VolatileCredentialStore {
        let store = VolatileCredentialStore()
        guard ProcessInfo.processInfo.environment["ROW9_TV_SAVED"] == "1" else { return store }
        let entries = ["客厅", "书房", "工作室", "家中影院"].enumerated().compactMap { index, name -> SavedServer? in
            guard let url = URL(string: "https://server-\(index).invalid") else { return nil }
            let credentials = StoredCredentials(serverURL: url, token: "", apiKey: "", username: "观众\(index)")
            return SavedServer(credentials: credentials, name: name, remember: false)
        }
        try? store.write(SessionArchive(servers: entries))
        return store
    }

    private static let state = State()
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var paused = false
        var saved = false
        var subtitleRefreshes = 0
        var retriedSync = false
        var favorite = false
        var loadedFavorites = false
        var removedFromCollection = false
        var submitted = false
        var submissions = 0
        var checks = 0
        var queued: [String: String] = [:]
        var secondPageAttempts = 0
        var libraryPageAttempts = 0
        var failedLibrarySearch = false
        var failedAgenda = false
        var failedChartPage = false
        var failedPersonPage = false
        var playerChecks = 0
        var allRead = false
        var seasonUnread: Set<Int> = [203, 202]
        var searchedIssues = false
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var delayedArtwork: DispatchWorkItem?
    private var slowArtwork: Bool { ProcessInfo.processInfo.environment["ROW9_TV_SLOW_ARTWORK"] == "1" }
    override func stopLoading() { delayedArtwork?.cancel() }
    override func startLoading() {
        guard let url = request.url, url.host == "row9.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let delayed = slowArtwork && (url.path == "/cold/901" || url.path == "/mediaserver/image")
        let still = url.path.hasPrefix("/stills/") || url.path == "/cold/901" ? self.still(url.lastPathComponent) : nil
        if let data = still ?? titleImage(url) {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": still == nil ? "image/png" : "image/jpeg"])!
            let send = DispatchWorkItem { [weak self] in
                guard let self else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
            if delayed {
                delayedArtwork = send
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1350), execute: send)
            } else {
                send.perform()
            }
            return
        }
        if downloadMode == "delayed", url.path.contains("/downloads/confirm/") {
            Thread.sleep(forTimeInterval: 2.4)
        }
        if url.path.hasSuffix("/following/agenda"),
           ProcessInfo.processInfo.environment["ROW9_TV_SLOW_CALENDAR"] == "1" {
            Thread.sleep(forTimeInterval: 1.6)
        }
        if url.path.hasSuffix("/watch-later"), request.httpMethod == "POST",
           ProcessInfo.processInfo.environment["ROW9_TV_WATCH_DELAY"] == "1" {
            Thread.sleep(forTimeInterval: 1.6)
        }
        if subtitleMode == "delayed", url.path.hasSuffix("/subtitles/preview") || url.path.hasSuffix("/subtitles/save") {
            Thread.sleep(forTimeInterval: 2)
        }
        if url.path.contains("/discover/people/"), query["kind"] == "TV",
           ProcessInfo.processInfo.environment["ROW9_TV_SLOW_FILMOGRAPHY"] == "1" {
            Thread.sleep(forTimeInterval: 2)
        }
        if url.path == "/api/v1/search/films", query["q"] == "Mixed" {
            let mode = ProcessInfo.processInfo.environment["ROW9_TV_SEARCH"]
            if mode == "retry" { Thread.sleep(forTimeInterval: query["scope"] == "online" ? 1.2 : 0.4) }
            if mode == "slow" && query["scope"] == "library" { Thread.sleep(forTimeInterval: 2.8) }
        }
        let invalidType = url.path == "/api/v1/search/films" && query["scope"] == "library" && libraryType == nil
        let body = invalidType ? #"{"msg":"请检查搜索条件或搜索配置"}"# : Self.state.lock.withLock { response(for: url.path) }
        let response = HTTPURLResponse(url: url, statusCode: invalidType ? 400 : body == nil ? 404 : 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private var titleMode: String? { ProcessInfo.processInfo.environment["ROW9_TV_TITLE"] }
    private var downloadMode: String? { ProcessInfo.processInfo.environment["ROW9_TV_DOWNLOAD"] }
    private var subtitleMode: String? { ProcessInfo.processInfo.environment["ROW9_TV_SUBTITLE"] }
    private var longSeason: Bool { ProcessInfo.processInfo.environment["ROW9_TV_LONG_SEASON"] == "1" }
    private var episodeMode: String? { ProcessInfo.processInfo.environment["ROW9_TV_EPISODE_DETAILS"] }

    private static let episodeTitles = ["寄错的信", "雨夜站台", "失物招领", "无人接听", "旧车票", "未寄出的回信", "重逢", "始发站"]

    private func episodeLibrary(withStills: Bool, key: String) -> String {
        var files: [String] = []
        var details: [String] = []
        for (index, title) in Self.episodeTitles.enumerated() {
            let n = index + 1
            let filename = String(format: "Last.Letter.S02E%02d.mkv", n)
            // film_detail.holdings puts the synchronized series ID on each version.
            files.append(#""\#(n)":[{"file":"\#(filename)","item_id":"letters","file_key":"\#(key)","resolution":"4K"}]"#)
            // One missing still in an otherwise illustrated season should not change the layout.
            let still = withStills && n != 6 ? #","still":"/stills/\#(901 + index % 6)""# : ""
            details.append(#""\#(n)":{"title":"\#(title)","overview":"第 \#(n) 集的来信。","runtime_minutes":\#(40 + n)\#(still)}"#)
        }
        return """
        {"local":true,"complete":true,"media_server":"jellyfin","item_id":"letters","versions":[],
         "episodes":{\(files.joined(separator: ","))},"episode_details":{\(details.joined(separator: ","))}}
        """
    }

    // Serve a transparent, non-square wordmark only to the authenticated image request.
    private func titleImage(_ url: URL) -> Data? {
        guard request.value(forHTTPHeaderField: "Authorization") == "test-session",
              (url.path == "/mediaserver/image" && (titleMode == "local" || titleMode == "preload")) ||
              (url.path == "/tmdb/logo" && titleMode == "online") else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 944, height: 244), format: format).pngData { context in
            context.cgContext.translateBy(x: 42, y: 2)
            context.cgContext.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.16, d: 1, tx: 0, ty: 0))
            for (offset, text) in ["春日", "环线"].enumerated() {
                (text as NSString).draw(at: CGPoint(x: offset * 448, y: 0), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 201, weight: .black), .kern: 16,
                    .foregroundColor: offset == 0 ? UIColor.white : UIColor(red: 1, green: 0.76, blue: 0.46, alpha: 1)
                ])
            }
        }
    }

    // The original synthetic contact sheet lives only in the test runner's bundle.
    private func still(_ id: String) -> Data? {
        let frames: [String: CGRect] = [
            "901": CGRect(x: 514, y: 425, width: 506, height: 278),
            "902": CGRect(x: 2, y: 425, width: 506, height: 278),
            "903": CGRect(x: 785, y: 2, width: 731, height: 414),
            "904": CGRect(x: 1027, y: 425, width: 506, height: 278),
            "905": CGRect(x: 3, y: 710, width: 506, height: 310),
            "906": CGRect(x: 1027, y: 710, width: 506, height: 310),
            "7001": CGRect(x: 1108, y: 740, width: 150, height: 150),
            "7002": CGRect(x: 115, y: 425, width: 250, height: 250)
        ]
        guard let rect = frames[id], let path = ProcessInfo.processInfo.environment["ROW9_TV_STILLS"],
              let frame = UIImage(contentsOfFile: path)?.cgImage?.cropping(to: rect) else { return nil }
        return UIImage(cgImage: frame).jpegData(compressionQuality: 0.96)
    }

    private var query: [String: String] {
        guard let url = request.url else { return [:] }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.reduce(into: [:]) { $0[$1.name] = $1.value }
    }

    private var watchEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["ROW9_TV_WATCH"] == "1" && env["ROW9_TV_READ_ONLY"] != "1" && env["ROW9_TV_LEGACY"] != "1"
    }

    // URLSession can deliver POST bodies through a stream to URLProtocol.
    private func postedFields() -> [String: Any]? {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 512)
            while data.count <= 4096 {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { return nil }
                if count == 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        guard data.count <= 4096 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func watchLater() -> String? {
        guard watchEnabled, request.url?.query == nil else { return nil }
        let mode = ProcessInfo.processInfo.environment["ROW9_TV_WATCH_MODE"] == "plugin" ? "plugin" : "local"
        switch request.httpMethod {
        case "POST":
            guard let body = postedFields() as? [String: String], let item = body["item_id"],
                  let choice = body["mode"] else { return nil }
            let entry = choice + "-" + item
            if body["action"] == "remove" {
                guard ProcessInfo.processInfo.environment["ROW9_TV_WATCH_REJECT_REMOVE"] != "1",
                      body == ["action": "remove", "revision": "watch1", "item_id": item,
                               "entry_id": entry, "mode": choice],
                      Self.state.queued.removeValue(forKey: entry) != nil else { return nil }
                break
            }
            guard body == ["action": "add", "revision": "watch1", "item_id": item, "mode": choice] else { return nil }
            switch (choice, item) {
            case ("local", "spring"), ("plugin", "spring"):
                Self.state.queued[entry] = #"{"type":"MOV","title":"春日环线","mode":"\#(choice)","item_id":"spring","entry_id":"\#(entry)"}"#
            case ("local", "letters"):
                Self.state.queued[entry] = #"{"type":"TV","title":"末班来信","mode":"local","item_id":"letters","entry_id":"\#(entry)"}"#
            case ("plugin", "e3"):
                Self.state.queued[entry] = #"{"type":"TV","title":"末班来信","mode":"plugin","item_id":"e3","series_id":"letters","season":2,"episode":3,"entry_id":"\#(entry)"}"#
            default: return nil
            }
        case "GET": break
        default: return nil
        }
        let items = Self.state.queued.values.sorted().joined(separator: ",")
        return #"{"enabled":true,"name":"试映厅","mode":"\#(mode)","available":true,"reason":"","revision":"watch1","items":[\#(items)]}"#
    }

    private func person(_ endpoint: String) -> String? {
        let fields = endpoint.split(separator: "/")
        guard request.httpMethod == "GET", fields.count == 3 || fields.count == 4,
              let id = Int(fields[2]), (7001...7006).contains(id),
              ProcessInfo.processInfo.environment["ROW9_TV_READ_ONLY"] != "1",
              ProcessInfo.processInfo.environment["ROW9_TV_LEGACY"] != "1" else { return nil }
        if fields.count == 4 {
            guard fields.last == "profile", query.isEmpty else { return nil }
            if ProcessInfo.processInfo.environment["ROW9_TV_NO_PROFILE"] == "1" { return nil }
            let bio = "从一座小站开始，记录沿线居民的日常。多年来，创作团队始终在同一条山间铁路上取景，从春天的末班车拍到初雪中的第一封信。每次出发前，他们都要在站台上等到天亮，听老站长讲完前一天的故事，再决定当天的拍摄计划。新作把视线移向海边，寻找那些曾经乘车离开小镇的旅人。"
            let text = String(repeating: bio, count: id == 7002 ? 9 : 1)
            let portrait = id == 7001 || id == 7002 ? #","image":"/stills/\#(id)""# : ""
            return #"{"id":"\#(id)","biography":"\#(text)"\#(portrait)}"#
        }
        switch (query["kind"], query["page"]) {
        case ("MOV", "1"):
            let role = id == 7001 ? "导演 / 编剧" : "领航员"
            return #"{"items":[{"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"role":"\#(role)","local":true,"item_id":"night","image":"/stills/903","backdrop":"/stills/903"}],"more":true}"#
        case ("MOV", "2"):
            if ProcessInfo.processInfo.environment["ROW9_TV_PERSON_PAGE_RETRY"] == "1", !Self.state.failedPersonPage {
                Self.state.failedPersonPage = true
                return nil
            }
            let role = id == 7001 ? "导演" : "小满"
            return #"{"items":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"role":"\#(role)","local":true,"item_id":"spring","image":"/stills/901","backdrop":"/stills/901"}],"more":false}"#
        case ("TV", "1"):
            let role = id == 7001 ? "创剧人" : "守信人"
            return #"{"items":[{"key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","year":2026,"role":"\#(role)","season":2,"spec_episode":3,"local":true,"item_id":"letters","image":"/stills/902","backdrop":"/stills/902"}],"more":false}"#
        default: return nil
        }
    }

    private var activitySample: Bool {
        ProcessInfo.processInfo.environment["ROW9_TV_ACTIVITY"] == "1"
    }

    private var seasonFeed: Bool {
        ProcessInfo.processInfo.environment["ROW9_TV_SEASON_FEED"] == "1"
    }

    // The cursor follows events, not episode numbers or task IDs. S02 continues on page two.
    private static let seasonRecords: [(id: Int, revision: Int, film: Int, title: String, original: String,
                                        episode: String?, state: String)] = [
        (203, 47, 902, "末班来信", "Night Letter", "S02E03", "ready"),
        (901, 46, 901, "春日环线", "Spring Line", nil, "ready"),
        (201, 45, 902, "末班来信", "Night Letter", "S02E01", "ready"),
        (202, 44, 902, "末班来信", "Night Letter", "S02E02", "paused"),
        (103, 43, 902, "末班来信", "Night Letter", "S01E03", "ready"),
        (209, 42, 902, "末班来信", "Night Letter", "S02E09", "ready"),
        (903, 41, 903, "长夜尽头", "The Last Meridian", nil, "ready")
    ]

    private func markSeasonRecord() -> String? {
        guard request.httpMethod == "POST", let body = postedFields(),
              let id = body["id"] as? Int, let revision = body["revision"] as? Int,
              Self.seasonRecords.contains(where: { $0.id == id && $0.revision == revision }) else { return nil }
        switch body["operation"] as? String {
        case "read": Self.state.seasonUnread.remove(id)
        case "unread": Self.state.seasonUnread.insert(id)
        default: return nil
        }
        return #"{"saved":true}"#
    }

    private func seasonPage() -> String? {
        let fields = query
        let unread = Self.state.seasonUnread
        if fields["count"] == "1" { return #"{"unread":\#(unread.count)}"# }
        let term = fields["q"] ?? ""
        let before = fields["before"].flatMap { Int($0) } ?? Int.max
        let matches = Self.seasonRecords.filter { row in
            guard row.revision < before else { return false }
            if let item = fields["item"], item != String(row.id) { return false }
            let type = row.episode == nil ? "MOV" : "TV"
            if let film = fields["film"], film != "\(type):\(row.film)" { return false }
            if !term.isEmpty && ![row.title, row.original, row.episode ?? ""].contains(where: {
                $0.localizedCaseInsensitiveContains(term)
            }) { return false }
            switch fields["tab"] ?? "all" {
            case "all": return true
            case "active": return row.state == "paused"
            case "completed", "watchable": return row.state == "ready"
            case "unread": return unread.contains(row.id)
            default: return false
            }
        }
        let shortPage = fields["film"] != nil && ProcessInfo.processInfo.environment["ROW9_TV_TASK_PAGES"] == "1"
        let items = matches.prefix(shortPage ? 4 : 5).map { row -> [String: Any] in
            let ready = row.state == "ready"
            let time = 1_798_353_600 - (47 - row.revision) * 300
            let detail = row.episode ?? row.title
            let events: [[String: Any]] = [
                ["kind": row.state, "time": time, "watchable": ready, "detail": detail],
                ["kind": ready ? "complete" : "running", "time": time - 60],
                ["kind": "queued", "time": time - 180]
            ]
            var item: [String: Any] = [
                "id": row.id, "revision": row.revision, "state": row.state, "unread": unread.contains(row.id),
                "title": row.title, "original_title": row.original, "type": row.episode == nil ? "MOV" : "TV",
                "tmdbid": String(row.film), "backdrop": "/stills/\(row.film)", "watchable": ready, "events": events
            ]
            item["episode"] = row.episode
            if !ready { item["live"] = ["progress": 42.5, "speed": 0] }
            return item
        }
        let result: [String: Any] = ["items": items, "unread": unread.count, "issues": 0,
                                     "revision": 47, "more": matches.count > items.count]
        guard let data = try? JSONSerialization.data(withJSONObject: result) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func activityPage() -> String? {
        if query["tab"] == "issues", query["q"] == "Rising" { Self.state.searchedIssues = true }
        let unread = !Self.state.allRead
        let alert = #"{"id":"MOV:905:0","date":"2026-12-28","film":{"type":"MOV","key":"MOV:905","title":"日落公路","tmdbid":"905","year":"2026","backdrop":"/stills/905"},"unread":\#(unread)}"#
        let ready = """
        {"id":12,"revision":41,"state":"ready","watchable":true,"title":"春日环线","tmdbid":"901","year":"2025","type":"MOV","unread":\(unread),
        "backdrop":"\(slowArtwork ? "/cold/901" : "/stills/901")","size":"24.3 GB","client":"qBittorrent","formats":{"resolution":"2160p","effect":"DV","sound":"TrueHD Atmos 7.1"},
        "files":["Spring.Line.2160p.mkv"],"events":[{"kind":"ready","time":1798353600,"watchable":true,"detail":"Jellyfin 已确认影片"},
        {"kind":"sorted","time":1798353300,"detail":"已硬链接到电影目录"},{"kind":"complete","time":1798353200},
        {"kind":"running","time":1798350100},{"kind":"submitted","time":1798350050}]}
        """
        let running = """
        {"id":88,"revision":36,"state":"running","title":"长夜尽头","tmdbid":"903","type":"MOV","year":"2026","unread":false,"backdrop":"/stills/903",
        "live":{"progress":62.7,"speed":13500000},"events":[{"kind":"running","time":1798353000,"detail":"已交给下载器"},{"kind":"queued","time":1798352100}]}
        """
        let other = #"{"id":15,"revision":29,"state":"paused","title":"末班来信","type":"TV","tmdbid":"902","episode":"S02E03","backdrop":"/stills/902","unread":false,"events":[{"kind":"paused","time":1798341200}]}"#
        let issue = #"{"id":18,"revision":28,"state":"transfer_error","title":"深蓝之下","type":"MOV","tmdbid":"904","year":"2024","backdrop":"/stills/904","unread":false,"events":[{"kind":"transfer_error","time":1798329100,"detail":"目标目录空间不足"}]}"#
        let older = #"{"id":11,"revision":19,"state":"complete","title":"柠檬树下","type":"MOV","tmdbid":"906","backdrop":"/stills/906","unread":false,"events":[{"kind":"complete","time":1798256200}]}"#
        if let item = query["item"] {
            let record = ["88": running, "12": ready, "15": other, "18": issue, "11": older][item] ?? ""
            return #"{"items":[\#(record)],"unread":0,"issues":1,"revision":41,"more":false}"#
        }
        guard query["alerts"] == "1" else { return nil }
        var tasks = [ready, running, other, issue]
        var releases = [alert]
        var more = false
        switch query["tab"] {
        case "completed", "watchable": tasks = [ready]; releases = []
        case "issues": tasks = [issue]; releases = []
        case "active": tasks = [running, other]; releases = []
        case "unread": tasks = unread ? [ready] : []; releases = unread ? [alert] : []
        case "all":
            if query["before"] == "28" { tasks = [older]; releases = [] }
            else { more = true }
        default: tasks = []; releases = []
        }
        if let term = query["q"], !term.isEmpty {
            tasks = tasks.filter { $0.contains(term) }
            releases = releases.filter { $0.contains(term) }
            more = false
        }
        return """
        {"items":[\(tasks.joined(separator: ","))],"releases":[\(releases.joined(separator: ","))],
        "releaseUnread":\(unread ? "[\"MOV:905:0\"]" : "[]"),"unread":\(unread ? 2 : 0),"issues":1,"revision":41,"more":\(more)}
        """
    }

    // Keep the wire contract independent of TVLibraryQuery so a bad request fails the UI test.
    private var libraryType: String? {
        ["all": "all", "movie": "MOV", "series": "TV"][query["type"] ?? "all"]
    }

    private func libraryPage(_ films: String) -> String? {
        let options = query
        guard let type = libraryType else { return nil }
        let term = options["q"] ?? ""
        let sort = options["sort"] ?? "relevance"
        guard let page = Int(options["page"] ?? "1"), page > 0,
              var rows = try? JSONSerialization.jsonObject(with: Data("[\(films)]".utf8)) as? [[String: Any]] else { return nil }
        rows = rows.filter { film in
            if type != "all", film["type"] as? String != type { return false }
            let titles = [film["title"], film["original_title"]].compactMap { $0 as? String }
            if !term.isEmpty, !titles.contains(where: { $0.localizedCaseInsensitiveContains(term) }) { return false }
            if let resolution = options["resolution"], film["resolution"] as? String != resolution { return false }
            if options["copies"] == "true", (film["version_count"] as? Int ?? 1) < 2 { return false }
            // Spring is the only surround title and gains a Chinese subtitle after a successful save.
            let spring = film["key"] as? String == "MOV:901"
            if options["lossless_surround"] == "true", !spring { return false }
            if options["subtitles"] == "no", !spring || Self.state.saved { return false }
            return true
        }
        switch sort {
        case "added", "relevance": break
        case "year": rows.sort { ($0["year"] as? Int ?? 0) > ($1["year"] as? Int ?? 0) }
        case "title": rows.sort { ($0["title"] as? String ?? "") < ($1["title"] as? String ?? "") }
        default: return nil
        }
        if ProcessInfo.processInfo.environment["ROW9_TV_LIBRARY_PAGES"] == "dial" {
            guard (1...4).contains(page) else { return nil }
            let partial = ((page - 1) * 4 ..< page * 4).map { i in
                #"{"key":"MOV:\#(901 + i)","type":"MOV","tmdbid":"\#(901 + i)","title":"片库电影 \#(901 + i)","year":\#(2026 - i),"local":true}"#
            }.joined(separator: ",")
            return #"{"total":16,"pages":4,"more":\#(page < 4),"items":[\#(partial)]}"#
        }
        var total = rows.count
        var more = false
        if let scenario = ProcessInfo.processInfo.environment["ROW9_TV_LIBRARY_PAGES"],
           term.isEmpty, type == "all", sort == "added", rows.count >= 3 {
            total = 3
            switch page {
            case 1:
                if scenario == "partial" {
                    Self.state.libraryPageAttempts += 1
                    if Self.state.libraryPageAttempts == 1 {
                        return #"{"items":[],"more":false,"partial":true}"#
                    }
                } else if scenario == "refresh" {
                    Self.state.libraryPageAttempts += 1
                    if Self.state.libraryPageAttempts == 2 { return nil }
                } else {
                    guard Self.state.libraryPageAttempts != 1 else { return nil }
                }
                rows = scenario == "empty" ? [] : Array(rows.prefix(2))
                more = true
            case 2:
                if scenario == "empty" { rows = Array(rows.prefix(3)) }
                else {
                    // A failed append must retry page two before refreshing the full shelf.
                    Self.state.libraryPageAttempts += 1
                    guard Self.state.libraryPageAttempts > 1 else { return nil }
                    rows = [rows[2]]
                }
            default: return nil
            }
        } else if page > 1 { rows = [] }
        let result: [String: Any] = ["items": rows, "more": more, "total": total]
        guard let data = try? JSONSerialization.data(withJSONObject: result) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func response(for path: String) -> String? {
        let films = """
        {"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","original_title":"Spring Line","version_count":2,"year":2025,"runtime_minutes":106,"genres":["剧情"],"resolution":"4K","effect":"DV","local":true,"item_id":"spring","backdrop":"/stills/901"},
        {"key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","original_title":"Night Letter","year":2026,"genres":["悬疑"],"season":2,"spec_episode":3,"local":true,"item_id":"letters","backdrop":"/stills/902"},
        {"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","original_title":"The Last Meridian","year":2026,"runtime_minutes":134,"genres":["科幻"],"resolution":"1080p","local":true,"item_id":"night","backdrop":"/stills/903"},
        {"key":"MOV:904","type":"MOV","tmdbid":"904","title":"深蓝之下","year":2024,"local":true,"item_id":"blue","backdrop":"/stills/904"},
        {"key":"MOV:905","type":"MOV","tmdbid":"905","title":"日落公路","year":2023,"local":true,"item_id":"sunset","backdrop":"/stills/905"},
        {"key":"MOV:906","type":"MOV","tmdbid":"906","title":"柠檬树下","year":2025,"local":true,"item_id":"lemon","backdrop":"/stills/906"}
        """
        let key = String(repeating: "a", count: 64)
        let mixedStreams = ProcessInfo.processInfo.environment["ROW9_TV_MIXED_STREAMS"] == "1"
        let monoTitle = mixedStreams ? "" : #""title":"Original Mono","#
        let external = mixedStreams ? #"{"label":"简中","language":"chi","format":"SRT","external":true,"file":"Spring.Line.2160p.zh.srt"},"# : ""
        let uhd = """
        {"file":"Spring.Line.2160p.mkv","item_id":"spring","file_key":"\(key)","size":"34.8 GB","resolution":"4K",
         "effect":"DV","source":"Blu-ray","codec":"HEVC","default_audio":"FLAC · 1.0","best_audio":"TrueHD · Dolby Atmos · 7.1",
         "stream_details":{"video":[{"label":"帧率","value":"23.976","unit":"fps"}],
                           "audio":{"1":[{"label":"码率","value":"4.85","unit":"Mbps"}]}},
         "audio_tracks":[
            {"id":0,"label":"英语","language":"eng",\(monoTitle)"codec":"FLAC","channels":1,"channel_label":"1.0","is_default":true,"lossless":true},
            {"id":1,"label":"英语","language":"eng","title":"Cinema mix","codec":"TrueHD","spatial":"Dolby Atmos","channels":8,"channel_label":"7.1","is_best":true,"lossless":true}],
         "subtitles":[\(external){"label":"英语","language":"eng","format":"PGS","external":false}]}
        """
        let hd = #"{"file":"Spring.Line.1080p.mkv","item_id":"spring","file_key":"\#(String(repeating:"b",count:64))","size":"7.6 GB","resolution":"1080p","source":"WEB-DL"}"#
        if path == "/api/v1/user/login" {
            let name = ProcessInfo.processInfo.environment["ROW9_TV_TEST_ACCOUNT"].flatMap(UUID.init(uuidString:))?.uuidString ?? "模拟器"
            return #"{"code":0,"success":true,"data":{"token":"test-session","apikey":"","userinfo":{"userid":1,"username":"\#(name)"}}}"#
        }
        let tvToken = "r9a." + String(repeating: "b", count: 32) + "." + key
        if path == "/api/v1/user/tv/redeem", request.httpMethod == "POST",
           request.value(forHTTPHeaderField: "Authorization") == nil {
            return #"{"code":0,"success":true,"data":{"token":"\#(tvToken)","expires_in":900,"apikey":"","userinfo":{"userid":1,"username":"星河"}}}"#
        }
        guard let auth = request.value(forHTTPHeaderField: "Authorization"),
              auth == "test-session" || auth == tvToken else { return nil }
        let endpoint = path.replacingOccurrences(of: "/api/v1/mobile/companion/", with: "")
        if endpoint.hasPrefix("discover/people/") { return person(endpoint) }
        // Global search uses the same endpoint without shelf filters or a sort order.
        let shelf = endpoint == "/api/v1/search/films" && query["scope"] == "library"
            && (query["sort"] != nil || query["type"] != nil)
        switch endpoint {
        case "discover/logos" where titleMode == "preload":
            return #"{"logos":["/mediaserver/image?image_type=Logo&item_id=spring&tag=demo"]}"#
        case "/api/v1/mobile/home" where ProcessInfo.processInfo.environment["ROW9_TV_CHARTS"] == "airing":
            return """
            {"code":0,"data":{"group":"trending","filter":"week","page":1,"has_more":false,"items":[
              {"id":"901","title":"春日环线","type":"MOV","overview":"穿过小镇的列车。"},
              {"id":"901","title":"春日环线","type":"MOV"},
              {"id":"902","title":"末班来信","type":"TV"}]}}
            """
        case "discover/browse" where ProcessInfo.processInfo.environment["ROW9_TV_CHARTS"] == "airing":
            guard query == ["source":"bangumi", "kind":"TV", "weekday":"0", "page":"1"] else { return nil }
            return #"{"items":[{"key":"TV:BG:24","type":"TV","tmdbid":"","title":"晚班电车","overview":"放送表上的简介","weekday":"周四"}],"more":false}"#
        case "discover/browse" where ProcessInfo.processInfo.environment["ROW9_TV_CHARTS"] == "1":
            guard request.httpMethod == "GET" else { return nil }
            if query == ["source": "week", "kind": "MOV", "page": "1"] {
                return """
                {"items":[
                  {"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"overview":"穿过小镇的列车。","local":true,"image":"/stills/901","backdrop":"/stills/901","rating":{"label":"TMDB","display":"8.4"}},
                  {"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"overview":"在夜色中寻找方向。","local":false,"image":"/stills/903","backdrop":"/stills/903"}],"more":true}
                """
            }
            if query == ["source": "week", "kind": "MOV", "page": "2"] {
                if !Self.state.failedChartPage {
                    Self.state.failedChartPage = true
                    return nil
                }
                return #"{"items":[{"key":"MOV:904","type":"MOV","tmdbid":"904","title":"深蓝之下","year":2024}],"more":false}"#
            }
            if query == ["source": "week", "kind": "TV", "page": "1"] {
                return #"{"items":[{"key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","backdrop":"/stills/902"}],"more":false}"#
            }
            return #"{"items":[],"more":false}"#
        case "capabilities":
            if ProcessInfo.processInfo.environment["ROW9_TV_CHARTS"] == "airing" {
                return #"{"permissions":["探索"],"charts":[{"id":"bangumi","title":"放送表","provider":"Bangumi","kinds":["TV"],"regional":false,"interleave":false}]}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_CHARTS"] == "1" {
                return """
                {"permissions":["我的媒体库","下载管理","资源搜索","探索"],"charts":[
                    {"id":"week","provider":"TMDB","title":"本周趋势","kinds":["all","MOV","TV"],"regional":false,"interleave":false},
                    {"id":"day","provider":"TMDB","title":"今日趋势","kinds":["all","MOV","TV"],"regional":false,"interleave":false},
                    {"id":"top250","provider":"豆瓣","title":"电影 Top 250","kinds":["MOV"],"regional":false,"interleave":false}]}
                """
            }
            if downloadMode == "conflict" || downloadMode == "occupied" {
                return #"{"permissions":["我的媒体库","下载管理","资源搜索","探索","媒体整理"],"activityTools":true,"resourceReview":true}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_BROWSE_RELEASES"] == "1" {
                return #"{"permissions":["我的媒体库","资源搜索","探索"],"resourceReview":true,"streamSpecs":true}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_SUBSCRIPTIONS_ONLY"] == "search" {
                return #"{"permissions":["订阅管理"],"activityTools":true,"unifiedSearch":true}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_SUBSCRIPTIONS_ONLY"] == "1" {
                return #"{"permissions":["订阅管理"],"activityTools":true}"#
            }
            if activitySample {
                return #"{"permissions":["我的媒体库","下载管理","资源搜索","探索","媒体整理","订阅管理"],"calendarSnapshot":true,"activityTools":true,"releaseAlerts":true,"subscriptionSettings":true,"sharedDownloads":true,"watchableActivity":true}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_LEGACY"] == "1" {
                return #"{"permissions":["下载管理"]}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_READ_ONLY"] == "1" {
                return #"{"permissions":["我的媒体库"],"subtitleManagement":true}"#
            }
            return #"{"permissions":["我的媒体库","下载管理","资源搜索","探索"],"favorites":true,"logoPreload":\#(titleMode == "preload"),"filmography":true,"personProfile":true,"movieReleases":true,"watchLater":\#(watchEnabled),"calendarSnapshot":true,"activityTools":true,"resourceReview":true,"streamSpecs":true,"unifiedSearch":true,"subtitleManagement":true,"subtitleCenter":true}"#
        case "watch-later": return watchLater()
        case "watch-later/episodes":
            guard watchEnabled, request.httpMethod == "GET",
                  query == ["item_id": "letters", "revision": "watch1"] else { return nil }
            return #"{"items":[{"item_id":"e3","season":2,"episode":3,"title":"山间邮局","played":false,"in_progress":false}]}"#
        case "favorites":
            if ProcessInfo.processInfo.environment["ROW9_TV_EXTRA_SHELF"] == "eleven" {
                if request.httpMethod == "POST" {
                    guard let body = postedFields(), body["action"] as? String == "unsave",
                          body["key"] as? String == "MOV:901" else { return nil }
                    Self.state.removedFromCollection = true
                }
                let others = (907...911).map { id in
                    #"{"key":"MOV:\#(id)","type":"MOV","tmdbid":"\#(id)","title":"收藏电影 \#(id)","year":2024}"#
                }
                let rows = films.split(separator: "\n").map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
                var saved = Array(rows.dropFirst()) + others
                if !Self.state.removedFromCollection { saved.append(rows[0]) }
                return #"{"revision":"test","saved":[\#(saved.joined(separator: ","))]}"#
            }
            if request.httpMethod == "POST" {
                guard let body = postedFields(), body["revision"] as? String == "test",
                      body["key"] as? String == "MOV:901", let action = body["action"] as? String,
                      action == (Self.state.favorite ? "unsave" : "save") else { return nil }
                Self.state.favorite.toggle()
            }
            if Self.state.favorite {
                return #"{"revision":"test","saved":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","item_id":"spring","backdrop":"/stills/901"}]}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_EXTRA_SHELF"] == "full" {
                return #"{"revision":"test","saved":[\#(films)]}"#
            }
            let extraShelf = ProcessInfo.processInfo.environment["ROW9_TV_EXTRA_SHELF"]
            defer { Self.state.loadedFavorites = true }
            if extraShelf == "1" || (extraShelf == "refresh" && Self.state.loadedFavorites) {
                return #"{"revision":"test","saved":[{"key":"MOV:924","type":"MOV","tmdbid":"924","title":"破晓","original_title":"First Light","year":2024,"local":false}]}"#
            }
            return #"{"revision":"test","saved":[]}"#
        case "/api/v1/mobile/for-you":
            if ProcessInfo.processInfo.environment["ROW9_TV_CHARTS"] == "1" {
                let extra = (907...911).map { n in
                    #"{"key":"MOV:\#(n)","type":"MOV","tmdbid":"\#(n)","title":"海上 \#(n)","local":true,"item_id":"sea\#(n)"}"#
                }.joined(separator: ",")
                if let mode = ProcessInfo.processInfo.environment["ROW9_TV_LONG_SHELVES"] {
                    var sections = ["top_picks", "recent", "trending", "high_rated"].map { id in
                        let title = id == "top_picks" ? "片库精选" : id
                        return #"{"id":"\#(id)","title":"\#(title)","items":[\#(films),\#(extra)]}"#
                    }
                    if mode == "festival" {
                        // Together with 903 these two films make a three-card festival.
                        sections.append(#"""
                        {"id":"because_watched","title":"同类影片","items":[
                          {"key":"MOV:928","type":"MOV","tmdbid":"928","title":"潮汐","local":true,"item_id":"928","genres":["科幻"],"backdrop":"/stills/904"},
                          {"key":"MOV:929","type":"MOV","tmdbid":"929","title":"追光","local":true,"item_id":"929","genres":["科幻"],"backdrop":"/stills/905"}]}
                        """#)
                        sections.insert(#"""
                        {"id":"continue","title":"继续观看","items":[
                          {"key":"local:925","type":"MOV","tmdbid":"925","title":"海边来信","local":true,"item_id":"925","backdrop":"/stills/902","progress_percent":39},
                          {"key":"local:926","type":"MOV","tmdbid":"926","title":"最后的航程","local":true,"item_id":"926","backdrop":"/stills/904"},
                          {"key":"local:927","type":"MOV","tmdbid":"927","title":"沿途风景","local":true,"item_id":"927","backdrop":"/stills/901","progress_percent":15}]}
                        """#, at: 1)
                    } else if mode == "single" {
                        sections.insert(#"""
                        {"id":"continue","title":"继续观看","items":[
                          {"key":"MOV:925","type":"MOV","tmdbid":"925","title":"海上 925","progress_percent":15}]}
                        """#, at: 1)
                    } else if mode == "resume" {
                        sections.insert(#"""
                        {"id":"continue","title":"继续观看","items":[
                          {"key":"MOV:925","type":"MOV","tmdbid":"925","title":"海上 925","progress_percent":15},
                          {"key":"MOV:926","type":"MOV","tmdbid":"926","title":"海上 926","progress_percent":29}]}
                        """#, at: 1)
                    }
                    return #"{"code":0,"data":{"personalized":true,"sections":[\#(sections.joined(separator: ","))]}}"#
                }
                return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"top_picks","title":"片库精选","items":[\#(films),\#(extra)]}]}}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_PICKS"] == "1" {
                return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"top_picks","title":"片库精选","items":[\#(films)]}]}}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_HOME_MISSING"] == "1" {
                let items = (901...910).map { id in
                    #"{"key":"MOV:\#(id)","type":"MOV","tmdbid":"\#(id)","title":"从春天出发穿过群山和海岸线抵达的第 \#(id) 站","year":\#(2026 - id % 6),"local":true,"item_id":"station\#(id)"}"#
                }.joined(separator: ",")
                return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"recent","title":"最近入库","items":[\#(items)]}]}}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_RESUME"] == "missing" {
                return """
                {"code":0,"data":{"personalized":true,"sections":[{"id":"continue","title":"继续观看","items":[
                  {"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","progress_percent":48.2},
                  {"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"local":true,"item_id":"night","progress_percent":21.8}]}]}}
                """
            }
            if let mode = ProcessInfo.processInfo.environment["ROW9_TV_RESUME"] {
                let episode = mode == "episode" ? #",{"key":"local:e3","type":"TV","tmdbid":"902","title":"末班来信","local":true,"season":2,"spec_episode":3,"item_id":"letters","media_server":"jellyfin","progress_percent":35}"# : ""
                let extra = mode == "two" ? #",{"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"local":true,"item_id":"night","backdrop":"/stills/903","progress_percent":21.8}"# : ""
                return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"continue","title":"继续观看","items":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","backdrop":"/stills/901","progress_percent":48.2}\#(extra)\#(episode)]},{"id":"recent","title":"最近入库","items":[\#(films)]}]}}"#
            }
            return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"recent","title":"最近入库","items":[\#(films)]}]}}"#
        case "/api/v1/search/films" where !shelf && query["q"] == "Mixed":
            guard query["page"] == "1", query["source"] == "tmdb" else { return nil }
            if ProcessInfo.processInfo.environment["ROW9_TV_SEARCH"] == "unavailable" { return nil }
            if ProcessInfo.processInfo.environment["ROW9_TV_SEARCH"] == "retry",
               query["scope"] == "library", !Self.state.failedLibrarySearch {
                Self.state.failedLibrarySearch = true
                return nil
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_SEARCH"] == "slow", query["scope"] == "online" {
                return #"{"items":[],"more":false}"#
            }
            let spring = #"{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","resolution":"4K","backdrop":"/stills/901"}"#
            switch query["scope"] {
            case "library":
                return """
                {"items":[\(spring),
                  {"key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","year":2026,"season":2,"spec_episode":3,
                   "local":true,"item_id":"letters","backdrop":"/stills/902"}],"more":false}
                """
            case "online":
                // The same movie is also an online hit. Only the combined view should deduplicate it.
                return """
                {"items":[\(spring),
                  {"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"local":false,
                   "overview":"太阳熄灭前的最后一班飞船，捎来一封来自明天的信。","backdrop":"/stills/903"}],"more":false}
                """
            default: return nil
            }
        case "/api/v1/search/films", "library":
            if !shelf, query["q"] == "Pages" {
                guard query["scope"] == "library" else { return #"{"items":[],"more":false}"# }
                if query["page"] == "2" {
                    Self.state.secondPageAttempts += 1
                    if Self.state.secondPageAttempts == 1 { return nil }
                    return #"{"items":[{"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"local":true,"item_id":"night","backdrop":"/stills/903"}],"more":false}"#
                }
                // Reject starting over at page one after the failed append.
                guard query["page"] == "1", Self.state.secondPageAttempts == 0 else { return nil }
                return #"{"items":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","backdrop":"/stills/901"}],"more":true}"#
            }
            var catalog = films
            if ProcessInfo.processInfo.environment["ROW9_TV_EDGE_FILMS"] == "1" {
                catalog = """
                {"key":"MOV:901","type":"MOV","title":"在世界尽头等待一列永远不会准时抵达的火车：穿越山谷与暴雨后回到故乡的最后一个夏天","year":2025,"version_count":12,"resolution":"4K","effect":"DV","local":true},
                {"key":"TV:902","type":"TV","title":"   ","original_title":"Rain Letters","season":125,"spec_episode":998,"version_count":12,"local":true},
                {"key":"MOV:903","type":"MOV","title":"","local":true},
                {"key":"MOV:904","type":"MOV","title":"在世界尽头等待一列永远不会准时抵达的火车：被冬天遗忘的车站","year":2026,"local":true}
                """
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_LONG_LIST"] == "1" {
                let others = (907...922).map { id in
                    #"{"key":"MOV:\#(id)","type":"MOV","tmdbid":"\#(id)","title":"无海报电影 \#(id)","year":\#(2025 - (id - 907) % 6),"local":true}"#
                }.joined(separator: ",")
                catalog += "," + others
                if !shelf { return #"{"items":[\#(catalog)],"more":false}"# }
            }
            if shelf { return libraryPage(catalog) }
            if URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "q" && $0.value == "Spring" }) == true {
                return #"{"items":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","backdrop":"/stills/901"}],"more":false}"#
            }
            return #"{"items":[\#(films)],"more":false}"#
        case "films/MOV/901/library":
            if let change = ProcessInfo.processInfo.environment["ROW9_TV_PLAYER_CHANGE"] {
                Self.state.playerChecks += 1
                let first = Self.state.playerChecks == 1
                let versions = first ? (change == "reorder" ? uhd + "," + hd : uhd) : hd + "," + uhd
                return #"{"local":true,"complete":true,"media_server":"jellyfin","item_id":"spring","versions":[\#(versions)],"episodes":{}}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_MANY_VERSIONS"] == "1" {
                let versions = (1...8).map { index in
                    let name = "Spring.Line.2025.Directors.Cut.2160p.UHD.BluRay.REMUX.DV.HDR10.HEVC.TrueHD.Atmos.7.1-Group0\(index).mkv"
                    return uhd.replacingOccurrences(of: "Spring.Line.2160p.mkv", with: name)
                        .replacingOccurrences(of: key, with: String(repeating: String(index), count: 64))
                        .replacingOccurrences(of: "34.8 GB", with: "\(30 + index).8 GB")
                }.joined(separator: ",")
                return #"{"local":true,"complete":true,"media_server":"jellyfin","item_id":"spring","versions":[\#(versions)],"episodes":{}}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_LEGACY_TRACKS"] == "1" {
                let tracks = (1...19).map { #""音轨 \#($0) · AAC 2.0""# }.joined(separator: ",")
                let file = #"{"file":"Spring.Line.mkv","item_id":"spring","file_key":"\#(key)","resolution":"1080p","audio":[\#(tracks)]}"#
                return #"{"local":true,"complete":true,"versions":[\#(file)],"episodes":{}}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_UNOWNED"] == "1" {
                return #"{"local":false,"complete":false,"versions":[],"episodes":{}}"#
            }
            let metadata = titleMode == nil ? "" :
                #""metadata":{"logo":"/mediaserver/image?image_type=Logo&item_id=spring&tag=demo"},"#
            let versions = ProcessInfo.processInfo.environment["ROW9_TV_HD_FIRST"] == "1" ? [hd, uhd] : [uhd, hd]
            return #"{\#(metadata)"local":true,"complete":true,"media_server":"jellyfin","item_id":"spring","versions":[\#(versions.joined(separator: ","))],"episodes":{}}"#
        case "films/MOV/903/library":
            return #"{"local":true,"complete":true,"versions":[{"file":"The.Last.Meridian.mkv","item_id":"night","file_key":"\#(key)","resolution":"1080p","size":"7.2 GB"}],"episodes":{}}"#
        case "films/TV/902/library" where longSeason:
            let files = (1...20).filter { $0 != 17 && $0 != 20 }.map { n in
                let second = n == 19 ? #",{"file":"Last.Letter.S02E19.1080p.mkv","item_id":"e19hd","resolution":"1080p"}"# : ""
                return #""\#(n)":[{"file":"Last.Letter.S02E\#(n).mkv","item_id":"e\#(n)","file_key":"\#(key)","resolution":"4K"}\#(second)]"#
            }.joined(separator: ",")
            return #"{"local":true,"complete":true,"media_server":"jellyfin","item_id":"letters","versions":[],"episodes":{\#(files)}}"#
        case "films/TV/902/library":
            if let episodeMode { return episodeLibrary(withStills: episodeMode == "stills", key: key) }
            return #"{"local":true,"complete":true,"media_server":"jellyfin","item_id":"letters","versions":[],"episodes":{"3":[{"file":"Last.Letter.S02E03.mkv","item_id":"e3","file_key":"\#(key)","resolution":"4K"}]}}"#
        case "films/TV/902/info" where longSeason:
            return #"{"seasons":[{"number":2,"total":24}],"last_aired":{"season":2,"episode":20},"vote":8.8,"backdrop":"/stills/902"}"#
        case "films/TV/902/info" where ProcessInfo.processInfo.environment["ROW9_TV_MULTI_SEASON"] == "1":
            return #"{"seasons":[{"number":1,"total":6},{"number":2,"total":4}],"backdrop":"/stills/902"}"#
        case "films/TV/902/info":
            let total = episodeMode == nil ? 4 : Self.episodeTitles.count
            return #"{"seasons":[{"number":2,"total":\#(total)}],"vote":8.8,"overview":"深夜电车上，一封迟到了十年的信把她带回故乡。","backdrop":"/stills/902"}"#
        case "films/MOV/901/info":
            let title = titleMode == "long" ? "春日环线：穿过山谷、樱花与海岸的最后一班慢车" : "春日环线"
            let longOverview = ProcessInfo.processInfo.environment["ROW9_TV_LONG_OVERVIEW"] == "1"
            let synopsis = String(repeating: "最后一班山间慢车，驶向樱花盛开的无人车站。", count: longOverview ? 55 : 1)
            let logo = titleMode == nil ? "" : #""logo":"/tmdb/logo?kind=MOV&id=901","#
            return """
            {\(logo)"title":"\(title)","original_title":"Spring Line","year":2025,"runtime_minutes":106,"genres":["剧情"],
             "vote":8.2,"imdb_id":"tt9900901","premiere":"2025-03-07","backdrop":"/stills/901",
             "overview":"\(synopsis)","directors":["林知夏"],
             "people":[
                {"id":"7001","name":"林知夏","role":"creator"},
                {"id":"7002","name":"沈禾","role":"actor","character":"小满","image":"/stills/missing"},
                {"id":"7003","name":"江远","role":"actor","character":"站长"},
                {"id":"7004","name":"陈川","role":"actor","character":"列车员"},
                {"id":"7005","name":"宋青","role":"actor","character":"邮差"},
                {"id":"7006","name":"顾雪","role":"actor","character":"小雨"}],
             "related":[{"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"local":true,"item_id":"night","backdrop":"/stills/903"}]}
            """
        case "films/MOV/ratings/tt9900901":
            if query["source"] == "douban" {
                return #"{"ratings":[{"source":"douban","label":"豆瓣","value":8.4,"max":10,"display":"8.4"}]}"#
            }
            if titleMode == "preload" || titleMode == "partial-ratings" {
                let trakt = titleMode == "preload" ? #",{"source":"trakt","label":"Trakt","display":"80%"}"# : ""
                return """
                {"ratings":[{"source":"imdb","label":"IMDb","display":"7.9"},
                {"source":"rotten_tomatoes","label":"Tomatometer","display":"94%"},
                {"source":"rotten_popcorn","label":"Popcornmeter","display":"100%"},
                {"source":"metacritic","label":"Metacritic","display":"78"},
                {"source":"letterboxd","label":"Letterboxd","display":"4.1"}\(trakt)]}
                """
            }
            return #"{"ratings":[{"source":"imdb","label":"IMDb","value":7.9,"max":10,"display":"7.9"}]}"#
        case "films/MOV/901/releases":
            return #"{"today":"2026-12-26","dates":{"US":{"影院上映":"2025-03-07","数字发行":"2025-05-09","实体发行":"2025-06-17"}}}"#
        case "films/MOV/903/info":
            return #"{"vote":8.6,"overview":"太阳熄灭前的最后一班飞船，捎来一封来自明天的信。","backdrop":"/stills/903"}"#
        case "following/agenda":
            let mode = ProcessInfo.processInfo.environment["ROW9_TV_CALENDAR"]
            if mode == "failed" { return nil }
            if mode == "recover", !Self.state.failedAgenda {
                Self.state.failedAgenda = true
                return nil
            }
            if mode == "pending" {
                return #"{"today":"2026-12-25","pending":true,"partial":false,"searches":[],"history":[],"events":[]}"#
            }
            if mode == "busy" {
                let films = (1...7).map { index in
                    #"{"date":"2026-12-26","key":"MOV:80\#(index)","type":"MOV","tmdbid":"80\#(index)","title":"Film \#(index)","region":"US","name":"数字发行"}"#
                }
                let last = #"{"date":"2026-12-26","key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","region":"US","name":"实体发行","local":true,"backdrop":"/stills/903"}"#
                let next = #"{"date":"2026-12-27","key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","season":2,"spec_episode":3}"#
                let entries = (films + [last, next]).joined(separator: ",")
                return #"{"today":"2026-12-26","pending":false,"partial":false,"searches":[],"history":[],"events":[\#(entries)]}"#
            }
            let today = mode == "partial" ? "2026-12-25" : "2026-12-26"
            return #"{"today":"\#(today)","pending":false,"partial":\#(mode == "partial"),"stale":\#(mode == "stale"),"searches":[],"history":[],"events":[{"date":"2026-12-26","key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","backdrop":"/stills/902","season":2,"spec_episode":3},{"date":"2026-12-27","key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","region":"US","name":"数字发行","backdrop":"/stills/903"}]}"#
        case "activity" where seasonFeed: return seasonPage()
        case "activity/read" where seasonFeed: return markSeasonRecord()
        case "downloads/manager" where seasonFeed && ProcessInfo.processInfo.environment["ROW9_TV_QUEUE_UNAVAILABLE"] == "1":
            return nil
        case "downloads/manager" where seasonFeed: return #"{"items":[],"read_only":true}"#
        case "activity/unmatched" where activitySample:
            if ProcessInfo.processInfo.environment["ROW9_TV_LATE_FILE"] == "1", !Self.state.searchedIssues {
                return #"{"items":[]}"#
            }
            return #"{"items":[{"id":77,"path":"/movies/Rising.Tide.2024.mkv","sync_mode":"硬链接"}]}"#
        case "activity/read" where activitySample:
            guard let fields = postedFields() else { return nil }
            let batch = String(repeating: "b", count: 32)
            if fields["operation"] as? String == "all", fields["revision"] as? Int == 41,
               fields["releases"] as? [String] == ["MOV:905:0"] {
                Self.state.allRead = true
                return #"{"batch":"\#(batch)"}"#
            }
            if fields["operation"] as? String == "undo", fields["batch"] as? String == batch {
                Self.state.allRead = false
                return "{}"
            }
            return nil
        case "activity" where query["q"] == "Mixed":
            return #"{"items":[],"revision":0,"issues":0,"unread":0,"more":false}"#
        case "activity" where activitySample: return activityPage()
        case "activity":
            let eventCount = Int(ProcessInfo.processInfo.environment["ROW9_TV_TASK_EVENTS"] ?? "") ?? 1
            let events = [
                #"{"kind":"ready","time":1798353600,"detail":"Spring.Line.2160p.mkv"}"#,
                #"{"kind":"sorted","time":1798353300,"detail":"已硬链接到电影目录"}"#,
                #"{"kind":"complete","time":1798353200}"#,
                #"{"kind":"running","time":1798350100}"#,
                #"{"kind":"submitted","time":1798350050,"detail":"已添加到下载器"}"#
            ].prefix(max(0, eventCount)).joined(separator: ",")
            let recent = #"{"id":12,"revision":2,"state":"ready","watchable":true,"title":"春日环线","tmdbid":"901","type":"MOV","unread":false,"events":[\#(events)]}"#
            let earlier = #"{"id":11,"revision":1,"state":"complete","delivery":"save","title":"春日环线","tmdbid":"901","type":"MOV","unread":false,"events":[{"kind":"submitted","time":1796735310,"detail":"Spring.Line.1080p.mkv"}]}"#
            if let film = query["film"] {
                if film == "TV:902" {
                    return """
                    {"items":[
                    {"id":15,"revision":3,"state":"paused","title":"末班来信","tmdbid":"902","type":"TV","episode":"S02E03","unread":false,"events":[{"kind":"paused","time":1798341200}]},
                    {"id":14,"revision":2,"state":"ready","title":"末班来信","tmdbid":"902","type":"TV","episode":"S01E03","unread":false,"events":[]},
                    {"id":13,"revision":1,"state":"ready","title":"末班来信","tmdbid":"902","type":"TV","episode":"S02E01-E04","unread":false,"events":[]}
                    ],"revision":3,"issues":0,"unread":0,"more":false}
                    """
                }
                guard film == "MOV:901" else {
                    return #"{"items":[],"history":[],"revision":0,"issues":0,"unread":0,"more":false}"#
                }
                if query["history"] == "1", query["before"] == nil {
                    return """
                    {"items":[\(recent)],"revision":2,"issues":0,"unread":0,"more":true,
                     "history":[{"kind":"indexed","time":1797548622,"detail":"Jellyfin · Spring.Line.2160p.mkv"},
                                {"kind":"sorted","time":1797548519,"detail":"硬链接 · Spring.Line.2160p.mkv"}]}
                    """
                }
                guard query["before"] == "2", query["history"] == nil else { return nil }
                return #"{"items":[\#(earlier)],"revision":2,"issues":0,"unread":0,"more":false}"#
            }
            let item = query["item"] == "11" ? earlier : recent
            return #"{"items":[\#(item)],"revision":2,"issues":0,"unread":0,"more":false}"#
        case "/api/v1/download/now":
            return #"{"code":0,"success":true,"result":[{"id":"legacy","title":"旧版下载任务","progress":48.2,"state":"Downloading","speed":"5 MB/s"}]}"#
        case "downloads/history" where activitySample:
            if query["scope"] == "tasks" {
                if query["before"] == "12" {
                    return #"{"items":[{"id":"older","title":"Earlier","activity":11,"stage":"sorted","date":"2026/10/20 16:25"}],"more":false}"#
                }
                return #"{"items":[{"id":"history","title":"任务记录示例","stage":"ready","client":"Qbittorrent","date":"2026/12/27 12:25","backdrop":"/stills/901","activity":12}],"more":true}"#
            }
            if query["page"] == "2" {
                return #"{"items":[{"id":"submission-2","title":"Evening","site":"Night","date":"2026-12-20 19:18:01"}],"more":false}"#
            }
            return #"{"items":[{"id":"submission","title":"提交记录示例","name":"Spring.Line.2160p.WEB-DL","site":"Sunrise","date":"2026-12-27 12:35:01","type":"MOV","tmdbid":"901"}],"more":true}"#
        case "downloads/manager" where activitySample && query["view"] == "seed":
            if query["page"] == "2" {
                return #"{"items":[{"id":"more","identity":"seed-2","client":"Qbittorrent","title":"Evening","state":"Seeding","complete":true,"up":0,"uploaded":0,"ratio":0}],"read_only":true}"#
            }
            return #"{"items":[{"id":"seed","identity":"seed-1","client":"Qbittorrent","title":"春日环线","state":"Seeding","backdrop":"/stills/901","complete":true,"up":3400000,"uploaded":1600000000,"ratio":1.3,"added":1798310220,"activity":12}],"read_only":true,"more":true}"#
        case "downloads/manager" where ProcessInfo.processInfo.environment["ROW9_TV_UNLINKED_QUEUE"] == "1":
            return #"{"items":[{"id":"shared","identity":"shared","client":"Qbittorrent","title":"共享下载","state":"Downloading","progress":42}],"read_only":false}"#
        case "downloads/manager":
            let status = Self.state.paused ? "Paused" : "Downloading"
            let name = Self.state.submitted ? "春日环线" : "长夜尽头"
            let film = Self.state.submitted ? 901 : 903
            let clients = ProcessInfo.processInfo.environment["ROW9_TV_QUEUE_CLIENTS"] == "1"
                ? #""client":"Qbittorrent","clients":[{"id":"Qbittorrent","label":"qBittorrent"},{"id":"Transmission","label":"Transmission"}],"# : ""
            return #"{\#(clients)"items":[{"id":"transfer","identity":"transfer-1","client":"Qbittorrent","activity":88,"state":"\#(status)","title":"\#(name)","backdrop":"/stills/\#(film)","progress":62.7,"size":67000000000,"down":13500000,"eta":1860,"respix":"2160p","tmdbid":"\#(film)","type":"MOV"}],"read_only":false}"#
        case "downloads/manager/pause", "downloads/manager/resume":
            Self.state.paused = path.hasSuffix("pause")
            return #"{"submitted":true}"#
        case "searches" where longSeason:
            guard let fields = postedFields(), fields["season"] as? Int == 2, fields["episode"] as? Int == 17 else { return nil }
            return #"{"search_id":"lookup"}"#
        case "searches": return #"{"search_id":"lookup"}"#
        case "searches/lookup" where downloadMode == "empty" || downloadMode == "failed":
            return #"{"running":false,"failed":\#(downloadMode == "failed"),"items":[]}"#
        case "searches/lookup" where longSeason:
            return #"{"running":false,"items":[{"id":4,"kind":"TV","tmdbid":"902","episode":"S02E17","torrent_name":"Night.Letter.2026.S02E17.2160p.WEB-DL","respix":"2160p","restype":"WEB-DL","size":5400000000,"seeders":19,"site":"光影社","available":true}]}"#
        case "resource-preferences" where ProcessInfo.processInfo.environment["ROW9_TV_MANY_RELEASES"] == "1":
            return #"{"weight":15,"profile":{"device":"Apple TV","player":"Infuse","dv":false,"truehd":false,"dtsx":false}}"#
        case "resource-preferences": return #"{"weight":15}"#
        case "searches/lookup" where ProcessInfo.processInfo.environment["ROW9_TV_MANY_RELEASES"] != nil:
            let last = ProcessInfo.processInfo.environment["ROW9_TV_MANY_RELEASES"] == "30" ? 33 : 13
            let rows = (4...last).map { id in
                let name = "Spring.Line.2025.Directors.Cut.2160p.UHD.BluRay.REMUX.DV.HDR10.HEVC.TrueHD.Atmos.7.1-Group\(id)"
                return #"{"id":\#(id),"kind":"MOV","tmdbid":"901","torrent_name":"\#(name)","respix":"2160p","restype":"UHD Blu-ray","reseffect":"DV","audio_tags":["TrueHD Atmos"],"size":67000000000,"seeders":\#(last + 17 - id),"site":"试映厅","available":true}"#
            }
            return #"{"running":false,"items":[\#(rows.joined(separator: ","))]}"#
        case "searches/lookup" where downloadMode == "long":
            let name = "Spring.Line.2025.Directors.Cut.2160p.UHD.BluRay.REMUX.DV.HDR10.HEVC.TrueHD.Atmos.7.1."
                + "Original.Theatrical.Mix.DTS.HD.Master.Audio.5.1.Audio.Description.Directors.Commentary."
                + "Isolated.Orchestral.Score.LPCM.2.0.Restored.Stereo.Soundtrack."
                + "Original.Mandarin.Cantonese.English.French.Japanese.Multi.Subtitles.Simplified.Chinese."
                + "Traditional.Chinese.English.French.German.Spanish.Portuguese.Italian.Korean.Japanese.Thai."
                + "Swedish.Danish.Norwegian.Finnish.Polish.Czech.Greek.Turkish.Arabic.Commentary.Special.Edition-Group4"
            return #"{"running":false,"items":[{"id":4,"kind":"MOV","tmdbid":"901","torrent_name":"\#(name)","respix":"2160p","restype":"UHD Blu-ray","reseffect":"DV","audio_tags":["TrueHD Atmos"],"size":67000000000,"seeders":21,"site":"试映厅","available":true}]}"#
        case "searches/lookup" where downloadMode == "episode":
            return #"{"running":false,"items":[{"id":4,"kind":"TV","tmdbid":"902","episode":"S02E03","torrent_name":"Night.Letter.2026.S02E03.2160p.WEB-DL.HDR10.DDP5.1","respix":"2160p","restype":"WEB-DL","reseffect":"HDR10","audio_tags":["DD+"],"size":5200000000,"seeders":21,"site":"试映厅","available":true}]}"#
        case "searches/lookup":
            return """
            {"running":false,"items":[
                {"id":4,"kind":"MOV","tmdbid":"901","torrent_name":"Spring.Line.2025.2160p.UHD.BluRay.DV","respix":"2160p","restype":"UHD Blu-ray","reseffect":"DV","audio_tags":["TrueHD Atmos"],"size":67000000000,"seeders":21,"site":"试映厅","available":true},
                {"id":5,"kind":"MOV","tmdbid":"901","torrent_name":"Spring.Line.2025.1080p.WEB-DL","respix":"1080p","restype":"WEB-DL","size":6300000000,"seeders":9,"site":"光影社","available":true}
            ]}
            """
        case "downloads/confirm/preview":
            if downloadMode == "existing" {
                return """
                {"reference":"ref","size":67000000000,"task":{"id":88,"revision":1,"state":"running",
                 "client":"qBittorrent","options":{"setting":"qb","disk":"A","method":"link","rename":false}}}
                """
            }
            let fields = postedFields()
            let method = fields?["method"] as? String == "save" ? "save" : "link"
            if downloadMode == "fixed" || downloadMode == "disks" {
                let disk = fields?["disk"] as? String ?? "A"
                let second = downloadMode == "disks" ? #",{"id":"B","label":"磁盘 B","free":240000000000}"# : ""
                return """
                {"reference":"ref","size":67000000000,"profiles":[{"id":"qb","label":"qBittorrent"}],
                 "disks":[{"id":"A","label":"磁盘 A","free":190000000000}\(second)],
                 "disk":"\(disk)","setting":"qb","method":"save","canOrganize":false,"rename":false,"ticket":"order"}
                """
            }
            if method == "link", downloadMode == "conflict" || downloadMode == "occupied" {
                let renamed = fields?["rename"] as? Bool == true
                let stem = "/Movies/Spring Line" + (renamed ? " - 2160p" : "")
                let result = renamed && downloadMode == "conflict" ? #""ticket":"renamed""# :
                    #""issue":"目标文件已存在，无法覆盖","conflict":"\#(stem).mkv""#
                return """
                {"reference":"ref","size":67000000000,"profiles":[{"id":"qb","label":"qBittorrent"}],
                 "disks":[{"id":"A","label":"磁盘 A","free":190000000000}],"disk":"A","setting":"qb",
                 "method":"link","canOrganize":true,"suffix":"2160p","rename":\(renamed),"destination":"\(stem)",\(result)}
                """
            }
            let size = downloadMode == "episode" ? 5_400_000_000 : fields?["id"] as? Int == 5 ? 6_300_000_000 : 67_000_000_000
            let free = downloadMode == "full" ? 1_000_000_000 : 190_000_000_000
            let facts = downloadMode == "episode" ? #""title":"末班来信","year":2026,"episode":"s02 e03","# : ""
            return #"{\#(facts)"reference":"ref","size":\#(size),"profiles":[{"id":"qb","label":"qBittorrent"}],"disks":[{"id":"A","label":"磁盘 A","free":\#(free)}],"disk":"A","setting":"qb","ticket":"order","method":"\#(method)","rename":false,"canOrganize":true}"#
        case "downloads/confirm/submit", "downloads/confirm/status":
            if downloadMode == "conflict" {
                if path.hasSuffix("/submit") {
                    let fields = postedFields()
                    guard fields?["ticket"] as? String == "renamed", fields?["method"] as? String == "link",
                          fields?["rename"] as? Bool == true, !Self.state.submitted else { return nil }
                    Self.state.submitted = true
                }
                guard Self.state.submitted else { return #"{"task":null}"# }
                return #"{"task":{"id":88,"revision":1,"state":"running","client":"qBittorrent","options":{"setting":"qb","disk":"A","method":"link","rename":true}}}"#
            }
            if downloadMode == "delayed" {
                if path.hasSuffix("/submit") {
                    guard postedFields()?["method"] as? String == "save" else { return nil }
                    Self.state.submissions += 1
                    return #"{"task":null}"#
                }
                guard Self.state.submissions == 1, postedFields()?["reference"] as? String == "ref" else { return nil }
                Self.state.checks += 1
                if Self.state.checks == 1 { return #"{"task":null}"# }
            }
            Self.state.submitted = true
            if path.hasSuffix("/submit"), ProcessInfo.processInfo.environment["ROW9_TV_PENDING"] == "1" {
                return #"{"task":null}"#
            }
            let method = downloadMode == "delayed" ? "save" : "link"
            let live = downloadMode == "live" ? #""live":{"progress":62.7,"speed":13500000},"# : ""
            return #"{"task":{\#(live)"id":88,"revision":1,"state":"running","client":"qBittorrent","options":{"setting":"qb","disk":"A","method":"\#(method)","rename":false}}}"#
        case "library/subtitles/list":
            guard let body = postedFields(), body["item"] as? String == "spring" else { return nil }
            if body["key"] as? String == String(repeating: "b", count: 64) {
                return #"{"known":true,"reason":"","tracks":[{"file":"Spring.Line.1080p.en.srt","label":"英语","external":true}],"sources":["assrt"]}"#
            }
            guard body["key"] as? String == key else { return nil }
            let embedded = #"{"label":"英语","language":"eng","format":"PGS","external":false}"#
            if Self.state.saved, subtitleMode == "archive" {
                return #"{"known":true,"reason":"","tracks":[\#(embedded),{"file":"Spring.en.1.vtt","label":"英语","external":true}]}"#
            }
            if Self.state.saved, subtitleMode == "renumbered" {
                return #"""
                {"known":true,"reason":"","tracks":[
                  {"file":"Spring.Line.2160p.zh.srt","label":"简体中文","format":"SRT","external":true},
                  \#(embedded),
                  {"file":"Spring.Line.2160p.zh.1.srt","label":"简体中文","format":"SRT","external":true},
                  {"file":"Spring.Line.2160p.zh.2.srt","label":"简体中文","format":"SRT","external":true,"indexed":false,"sync_ticket":"retry"}
                ]}
                """#
            }
            if Self.state.saved, subtitleMode == "delayed" || subtitleMode == "failed" {
                Self.state.subtitleRefreshes += 1
                let retry = #","sync_ticket":"retry""#
                let status: String
                if Self.state.retriedSync {
                    status = #","sync":{"state":"synced","offset_ms":1250,"output":"Spring.sync.zh.srt"}"#
                }
                else if subtitleMode == "failed" { status = retry }
                else if Self.state.subtitleRefreshes == 1 { status = #","sync":{"state":"running"}"# }
                else { status = #","sync":{"state":"failed"}"# + retry }
                let copy = Self.state.retriedSync ? #",{"file":"Spring.sync.zh.srt","label":"简体中文","external":true,"synced_copy":true}"# : ""
                return #"{"known":true,"reason":"","tracks":[\#(embedded),{"file":"Spring.zh.srt","label":"简体中文","external":true\#(status)}\#(copy)]}"#
            }
            let added = Self.state.saved ? #",{"file":"Spring.zh.srt","source":"opensubtitles","label":"简体中文","external":true,"sync":{"state":"aligned"}}"# : ""
            return #"{"known":true,"reason":"","tracks":[\#(embedded)\#(added)],"sources":["assrt","opensubtitles"]}"#
        case "library/subtitle-preferences":
            if subtitleMode == "filtered" { return #"{"language":"zh-CN","duplicate":"copy"}"# }
            return #"{"language":"all","duplicate":"copy"}"#
        case "library/subtitles/search":
            if subtitleMode == "empty" { return #"{"sources":["assrt"],"results":[]}"# }
            if subtitleMode == "filtered" {
                return #"""
                {"results":[
                  {"candidate":"srt","name":"Spring.Line.CHS.srt","source":"opensubtitles","language":"简","format":"SRT","match":true,"video_rate":"23.976 fps","rate":"23.976 fps","release":"UHD"},
                  {"candidate":"cht","name":"Spring.Line.CHT.srt","source":"assrt","language":"繁","format":"SRT","match":false,"video_rate":"23.976 fps","rate":"","release":"WEB"}
                ]}
                """#
            }
            let warnings = subtitleMode == "delayed" ? #""warnings":["Assrt 部分请求失败，结果可能不完整"],"# : ""
            let rate = subtitleMode == "delayed" ? #""rate":"""# : #""rate":"25 fps","rate_mismatch":true"#
            return #"{\#(warnings)"results":[{"candidate":"srt","name":"Spring.Line.2160p","source":"opensubtitles","language":"简体中文","format":"SRT","match":true,"video_rate":"23.976 fps","rate":"23.976 fps","release":"UHD"},{"candidate":"ass","name":"Spring.Line","source":"assrt","language":"简体中文","format":"ASS","match":false,"video_rate":"23.976 fps",\#(rate),"release":"WEB"}]}"#
        case "library/subtitles/preview":
            if subtitleMode == "renumbered" {
                return #"{"options":[{"file":"Spring.srt","copy":"Spring.Line.2160p.zh.1.srt","ticket":"subtitle","replace":"Spring.Line.2160p.zh.srt","can_replace":true,"can_sync":true}]}"#
            }
            if subtitleMode == "archive" {
                return #"{"options":[{"file":"Spring.ass","copy":"Spring.zh.1.ass","ticket":"first","can_replace":false,"replace":"Spring.zh.ass","can_sync":true},{"file":"Spring.en.vtt","copy":"Spring.en.1.vtt","ticket":"second","can_replace":false,"replace":"Spring.en.vtt"}]}"#
            }
            if subtitleMode == "delayed", postedFields()?["candidate"] as? String == "ass" { return #"{"options":[]}"# }
            return #"{"options":[{"file":"Spring.srt","copy":"Spring.zh.srt","ticket":"subtitle","can_replace":false,"can_sync":true}]}"#
        case "library/subtitles/save":
            guard let body = postedFields(), body["key"] as? String == key, body["item"] as? String == "spring",
                  body["mode"] as? String == "copy", body["confirmed"] as? Bool == false else { return nil }
            if subtitleMode == "renumbered" {
                guard body["ticket"] as? String == "subtitle", body["sync"] == nil else { return nil }
                Self.state.saved = true
                return #"{"file":"Spring.Line.2160p.zh.2.srt","replaced":false}"#
            }
            if subtitleMode == "archive" {
                guard body["ticket"] as? String == "second", body["sync"] == nil else { return nil }
                Self.state.saved = true
                return #"{"file":"Spring.en.1.vtt","replaced":false}"#
            }
            if subtitleMode == "delayed" || subtitleMode == "failed" {
                guard !Self.state.saved, body["sync"] as? Bool == true else { return nil }
                Self.state.saved = true
                let state = subtitleMode == "delayed" ? "queued" : "failed"
                return #"{"file":"Spring.zh.srt","replaced":false,"sync":{"state":"\#(state)"}}"#
            }
            Self.state.saved = true
            if subtitleMode == "uncertain" { return "{}" }
            return #"{"file":"Spring.zh.srt","replaced":false,"sync":{"state":"aligned"}}"#
        case "library/subtitles/sync":
            guard postedFields()?["ticket"] as? String == "retry", Self.state.saved else { return nil }
            Self.state.retriedSync = true
            return #"{"sync":{"state":"queued"}}"#
        default: return nil
        }
    }
}
#endif
