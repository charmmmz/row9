#if DEBUG && targetEnvironment(simulator)
import UIKit

/// Synthetic API only. The pairing UI test uses real local Bonjour with a synthetic ticket.
final class TVFixture: URLProtocol {
    static var enabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["ROW9_UI_TESTING"] == "1" && env["ROW9_TV_FIXTURE"] == "1"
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
        var favorite = false
        var submitted = false
        var queued: [String: String] = [:]
        var secondPageAttempts = 0
        var allRead = false
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "row9.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if url.path.hasPrefix("/stills/"), let still = still(url.lastPathComponent) {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/jpeg"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: still)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let body = Self.state.lock.withLock { response(for: url.path) }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    // The original synthetic contact sheet lives only in the test runner's bundle.
    private func still(_ id: String) -> Data? {
        let frames: [String: CGRect] = [
            "901": CGRect(x: 514, y: 425, width: 506, height: 278),
            "902": CGRect(x: 2, y: 425, width: 506, height: 278),
            "903": CGRect(x: 785, y: 2, width: 731, height: 414),
            "904": CGRect(x: 1027, y: 425, width: 506, height: 278),
            "905": CGRect(x: 3, y: 710, width: 506, height: 310),
            "906": CGRect(x: 1027, y: 710, width: 506, height: 310)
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
            guard let body = postedFields() as? [String: String], let item = body["item_id"], let choice = body["mode"],
                  body == ["action": "add", "revision": "watch1", "item_id": item, "mode": choice] else { return nil }
            let entry = choice + "-" + item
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
            return #"{"id":"\#(id)","biography":"从一座小站开始，记录沿线居民的日常。多年来，创作团队始终在同一条山间铁路上取景，从春天的末班车拍到初雪中的第一封信。每次出发前，他们都要在站台上等到天亮，听老站长讲完前一天的故事，再决定当天的拍摄计划。新作把视线移向海边，寻找那些曾经乘车离开小镇的旅人。"}"#
        }
        switch (query["kind"], query["page"]) {
        case ("MOV", "1"):
            return #"{"items":[{"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","year":2026,"local":true,"item_id":"night","backdrop":"/stills/903"}],"more":true}"#
        case ("MOV", "2"):
            return #"{"items":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","backdrop":"/stills/901"}],"more":false}"#
        case ("TV", "1"):
            return #"{"items":[{"key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","year":2026,"season":2,"spec_episode":3,"local":true,"item_id":"letters","backdrop":"/stills/902"}],"more":false}"#
        default: return nil
        }
    }

    private var activitySample: Bool {
        ProcessInfo.processInfo.environment["ROW9_TV_ACTIVITY"] == "1"
    }

    private func activityPage() -> String? {
        let unread = !Self.state.allRead
        let alert = #"{"id":"MOV:905:0","date":"2026-12-28","film":{"type":"MOV","key":"MOV:905","title":"日落公路","tmdbid":"905","year":"2026","backdrop":"/stills/905"},"unread":\#(unread)}"#
        let ready = """
        {"id":12,"revision":41,"state":"ready","watchable":true,"title":"春日环线","tmdbid":"901","year":"2025","type":"MOV","unread":\(unread),
        "backdrop":"/stills/901","size":"24.3 GB","client":"qBittorrent","formats":{"resolution":"2160p","effect":"DV","sound":"TrueHD Atmos 7.1"},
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

    private func response(for path: String) -> String? {
        let films = """
        {"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","original_title":"Spring Line","year":2025,"runtime_minutes":106,"genres":["剧情"],"resolution":"4K","effect":"DV","local":true,"item_id":"spring","backdrop":"/stills/901"},
        {"key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","original_title":"Night Letter","year":2026,"genres":["悬疑"],"season":2,"spec_episode":3,"local":true,"item_id":"letters","backdrop":"/stills/902"},
        {"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","original_title":"The Last Meridian","year":2026,"runtime_minutes":134,"genres":["科幻"],"resolution":"1080p","local":true,"item_id":"night","backdrop":"/stills/903"},
        {"key":"MOV:904","type":"MOV","tmdbid":"904","title":"深蓝之下","year":2024,"local":true,"item_id":"blue","backdrop":"/stills/904"},
        {"key":"MOV:905","type":"MOV","tmdbid":"905","title":"日落公路","year":2023,"local":true,"item_id":"sunset","backdrop":"/stills/905"},
        {"key":"MOV:906","type":"MOV","tmdbid":"906","title":"柠檬树下","year":2025,"local":true,"item_id":"lemon","backdrop":"/stills/906"}
        """
        let key = String(repeating: "a", count: 64)
        let uhd = """
        {"file":"Spring.Line.2160p.mkv","item_id":"spring","file_key":"\(key)","size":"34.8 GB","resolution":"4K",
         "effect":"DV","source":"Blu-ray","codec":"HEVC","default_audio":"FLAC · 1.0","best_audio":"TrueHD · Dolby Atmos · 7.1",
         "stream_details":{"video":[{"label":"帧率","value":"23.976","unit":"fps"}],
                           "audio":{"1":[{"label":"码率","value":"4.85","unit":"Mbps"}]}},
         "audio_tracks":[
            {"id":0,"label":"英语","language":"eng","title":"Original Mono","codec":"FLAC","channels":1,"channel_label":"1.0","is_default":true,"lossless":true},
            {"id":1,"label":"英语","language":"eng","title":"Cinema mix","codec":"TrueHD","spatial":"Dolby Atmos","channels":8,"channel_label":"7.1","is_best":true,"lossless":true}],
         "subtitles":[{"label":"英语","language":"eng","format":"PGS","external":false}]}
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
        switch endpoint {
        case "capabilities":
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
            return #"{"permissions":["我的媒体库","下载管理","资源搜索","探索"],"favorites":true,"filmography":true,"personProfile":true,"movieReleases":true,"watchLater":\#(watchEnabled),"calendarSnapshot":true,"activityTools":true,"resourceReview":true,"streamSpecs":true,"unifiedSearch":true,"subtitleManagement":true,"subtitleCenter":true}"#
        case "watch-later": return watchLater()
        case "watch-later/episodes":
            guard watchEnabled, request.httpMethod == "GET",
                  query == ["item_id": "letters", "revision": "watch1"] else { return nil }
            return #"{"items":[{"item_id":"e3","season":2,"episode":3,"title":"山间邮局","played":false,"in_progress":false}]}"#
        case "favorites":
            if request.httpMethod == "POST" {
                guard let body = postedFields(), body["revision"] as? String == "test",
                      body["key"] as? String == "MOV:901", let action = body["action"] as? String,
                      action == (Self.state.favorite ? "unsave" : "save") else { return nil }
                Self.state.favorite.toggle()
            }
            if Self.state.favorite {
                return #"{"revision":"test","saved":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","item_id":"spring","backdrop":"/stills/901"}]}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_EXTRA_SHELF"] == "1" {
                return #"{"revision":"test","saved":[{"key":"MOV:924","type":"MOV","tmdbid":"924","title":"破晓","original_title":"First Light","year":2024,"local":false}]}"#
            }
            return #"{"revision":"test","saved":[]}"#
        case "/api/v1/mobile/for-you":
            if ProcessInfo.processInfo.environment["ROW9_TV_PICKS"] == "1" {
                return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"top_picks","title":"片库精选","items":[\#(films)]}]}}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_RESUME"] == "1" {
                return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"continue","title":"继续观看","items":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","backdrop":"/stills/901","progress_percent":48.2}]},{"id":"recent","title":"最近入库","items":[\#(films)]}]}}"#
            }
            return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"recent","title":"最近入库","items":[\#(films)]}]}}"#
        case "/api/v1/search/films", "library":
            if query["q"] == "Pages" {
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
            if query["subtitles"] == "no" {
                let missing = Self.state.saved ? "" : #"{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","backdrop":"/stills/901"}"#
                return #"{"items":[\#(missing)],"more":false}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_LONG_LIST"] == "1" {
                let others = (907...922).map { id in
                    #"{"key":"MOV:\#(id)","type":"MOV","tmdbid":"\#(id)","title":"无海报电影 \#(id)","local":true}"#
                }.joined(separator: ",")
                return #"{"items":[\#(films),\#(others)],"more":false}"#
            }
            if URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "q" && $0.value == "Spring" }) == true {
                return #"{"items":[{"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","year":2025,"local":true,"item_id":"spring","backdrop":"/stills/901"}],"more":false}"#
            }
            return #"{"items":[\#(films)],"more":false}"#
        case "films/MOV/901/library":
            if ProcessInfo.processInfo.environment["ROW9_TV_UNOWNED"] == "1" {
                return #"{"local":false,"complete":false,"versions":[],"episodes":{}}"#
            }
            return #"{"local":true,"complete":true,"media_server":"jellyfin","item_id":"spring","versions":[\#(uhd),\#(hd)],"episodes":{}}"#
        case "films/MOV/903/library":
            return #"{"local":true,"complete":true,"versions":[{"file":"The.Last.Meridian.mkv","item_id":"night","file_key":"\#(key)","resolution":"1080p","size":"7.2 GB"}],"episodes":{}}"#
        case "films/TV/902/library":
            return #"{"local":true,"complete":true,"media_server":"jellyfin","item_id":"letters","versions":[],"episodes":{"3":[{"file":"Last.Letter.S02E03.mkv","item_id":"e3","file_key":"\#(key)","resolution":"4K"}]}}"#
        case "films/TV/902/info":
            return #"{"seasons":[{"number":2,"total":4}],"vote":8.8,"overview":"深夜电车上，一封迟到了十年的信把她带回故乡。","backdrop":"/stills/902"}"#
        case "films/MOV/901/info":
            return """
            {"title":"春日环线","original_title":"Spring Line","year":2025,"runtime_minutes":106,"genres":["剧情"],
             "vote":8.2,"imdb_id":"tt9900901","premiere":"2025-03-07","backdrop":"/stills/901",
             "overview":"最后一班山间慢车，驶向樱花盛开的无人车站。","directors":["林知夏"],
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
            return #"{"ratings":[{"source":"imdb","label":"IMDb","value":7.9,"max":10,"display":"7.9"}]}"#
        case "films/MOV/901/releases":
            return #"{"today":"2026-12-26","dates":{"US":{"影院上映":"2025-03-07","数字发行":"2025-05-09","实体发行":"2025-06-17"}}}"#
        case "films/MOV/903/info":
            return #"{"vote":8.6,"overview":"太阳熄灭前的最后一班飞船，捎来一封来自明天的信。","backdrop":"/stills/903"}"#
        case "following/agenda":
            return #"{"today":"2026-12-26","pending":false,"partial":false,"searches":[],"history":[],"events":[{"date":"2026-12-26","key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","backdrop":"/stills/902","season":2,"spec_episode":3},{"date":"2026-12-27","key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","region":"US","name":"数字发行","backdrop":"/stills/903"}]}"#
        case "activity/unmatched" where activitySample:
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
        case "activity" where activitySample: return activityPage()
        case "activity":
            let recent = #"{"id":12,"revision":2,"state":"ready","watchable":true,"title":"春日环线","tmdbid":"901","type":"MOV","unread":false,"events":[]}"#
            let earlier = #"{"id":11,"revision":1,"state":"complete","delivery":"save","title":"春日环线","tmdbid":"901","type":"MOV","unread":false,"events":[{"kind":"submitted","time":1796735310,"detail":"Spring.Line.1080p.mkv"}]}"#
            if let film = query["film"] {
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
            let label = query["scope"] == "tasks" ? "任务记录示例" : "提交记录示例"
            return #"{"items":[{"id":"history","title":"\#(label)","stage":"ready","state":"Seeding","backdrop":"/stills/901","activity":12}],"more":false}"#
        case "downloads/manager" where activitySample && query["view"] == "seed":
            return #"{"items":[{"id":"seed","identity":"seed-1","client":"Qbittorrent","title":"春日环线","state":"Seeding","backdrop":"/stills/901","complete":true,"up":3400000,"ratio":1.3}],"read_only":true}"#
        case "downloads/manager":
            let status = Self.state.paused ? "Paused" : "Downloading"
            let name = Self.state.submitted ? "春日环线" : "长夜尽头"
            let film = Self.state.submitted ? 901 : 903
            return #"{"items":[{"id":"transfer","identity":"transfer-1","client":"Qbittorrent","activity":88,"state":"\#(status)","title":"\#(name)","backdrop":"/stills/\#(film)","progress":62.7,"size":67000000000,"down":13500000,"eta":1860,"respix":"2160p","tmdbid":"\#(film)","type":"MOV"}],"read_only":false}"#
        case "downloads/manager/pause", "downloads/manager/resume":
            Self.state.paused = path.hasSuffix("pause")
            return #"{"submitted":true}"#
        case "searches": return #"{"search_id":"lookup"}"#
        case "resource-preferences": return #"{"weight":15}"#
        case "searches/lookup":
            return """
            {"running":false,"items":[
                {"id":4,"kind":"MOV","tmdbid":"901","torrent_name":"Spring.Line.2025.2160p.UHD.BluRay.DV","respix":"2160p","restype":"UHD Blu-ray","reseffect":"DV","audio_tags":["TrueHD Atmos"],"size":67000000000,"seeders":21,"site":"试映厅","available":true},
                {"id":5,"kind":"MOV","tmdbid":"901","torrent_name":"Spring.Line.2025.1080p.WEB-DL","respix":"1080p","restype":"WEB-DL","size":6300000000,"seeders":9,"site":"光影社","available":true}
            ]}
            """
        case "downloads/confirm/preview":
            return #"{"reference":"ref","size":67000000000,"profiles":[{"id":"qb","label":"qBittorrent"}],"disks":[{"id":"A","label":"磁盘 A","free":190000000000}],"disk":"A","setting":"qb","ticket":"order","method":"link","rename":false,"canOrganize":true}"#
        case "downloads/confirm/submit", "downloads/confirm/status":
            Self.state.submitted = true
            if path.hasSuffix("/submit"), ProcessInfo.processInfo.environment["ROW9_TV_PENDING"] == "1" {
                return #"{"task":null}"#
            }
            return #"{"task":{"id":88,"revision":1,"state":"running","client":"qBittorrent","options":{"setting":"qb","disk":"A","method":"link","rename":false}}}"#
        case "library/subtitles/list":
            guard let body = postedFields(), body["item"] as? String == "spring" else { return nil }
            if body["key"] as? String == String(repeating: "b", count: 64) {
                return #"{"known":true,"reason":"","tracks":[{"file":"Spring.Line.1080p.en.srt","label":"英语","external":true}],"sources":["assrt"]}"#
            }
            guard body["key"] as? String == key else { return nil }
            let tracks = Self.state.saved ? #"{"file":"Spring.zh.srt","source":"opensubtitles","label":"简体中文","external":true,"sync":{"state":"aligned"}}"# : ""
            return #"{"known":true,"reason":"","tracks":[\#(tracks)],"sources":["assrt","opensubtitles"]}"#
        case "library/subtitle-preferences": return #"{"language":"all","duplicate":"copy"}"#
        case "library/subtitles/search":
            return #"{"results":[{"candidate":"srt","name":"Spring.Line.2160p","source":"opensubtitles","language":"简体中文","format":"SRT","match":true,"rate":"23.976 fps","release":"UHD"},{"candidate":"ass","name":"Spring.Line","source":"assrt","language":"简体中文","format":"ASS","match":false,"rate":"25 fps","release":"WEB","rate_mismatch":true}]}"#
        case "library/subtitles/preview":
            return #"{"options":[{"file":"Spring.srt","copy":"Spring.zh.srt","ticket":"subtitle","can_replace":false,"can_sync":true}]}"#
        case "library/subtitles/save":
            guard let body = postedFields(), body["key"] as? String == key, body["item"] as? String == "spring",
                  body["mode"] as? String == "copy", body["confirmed"] as? Bool == false else { return nil }
            Self.state.saved = true
            return #"{"file":"Spring.zh.srt","replaced":false,"sync":{"state":"aligned"}}"#
        default: return nil
        }
    }
}
#endif
