#if DEBUG && targetEnvironment(simulator)
import UIKit

/// Synthetic API only. The pairing UI test uses real local Bonjour with a synthetic ticket.
final class TVFixture: URLProtocol {
    static var enabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["ROW9_UI_TESTING"] == "1" && env["ROW9_TV_FIXTURE"] == "1"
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
        var submitted = false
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
            "903": CGRect(x: 785, y: 2, width: 731, height: 414)
        ]
        guard let rect = frames[id], let path = ProcessInfo.processInfo.environment["ROW9_TV_STILLS"],
              let frame = UIImage(contentsOfFile: path)?.cgImage?.cropping(to: rect) else { return nil }
        return UIImage(cgImage: frame).jpegData(compressionQuality: 0.96)
    }

    private func response(for path: String) -> String? {
        let films = """
        {"key":"MOV:901","type":"MOV","tmdbid":"901","title":"春日环线","original_title":"Spring Line","year":2025,"runtime_minutes":106,"genres":["剧情"],"resolution":"4K","effect":"DV","local":true,"item_id":"spring","backdrop":"/stills/901"},
        {"key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","original_title":"Night Letter","year":2026,"genres":["悬疑"],"season":2,"spec_episode":3,"local":true,"item_id":"letters","backdrop":"/stills/902"},
        {"key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","original_title":"The Last Meridian","year":2026,"runtime_minutes":134,"genres":["科幻"],"resolution":"1080p","local":true,"item_id":"night","backdrop":"/stills/903"}
        """
        let key = String(repeating: "a", count: 64)
        let uhd = #"{"file":"Spring.Line.2160p.mkv","item_id":"spring","file_key":"\#(key)","size":"34.8 GB","resolution":"4K","effect":"DV","source":"Blu-ray","best_audio":"TrueHD Atmos 7.1"}"#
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
        switch path.replacingOccurrences(of: "/api/v1/mobile/companion/", with: "") {
        case "capabilities":
            if ProcessInfo.processInfo.environment["ROW9_TV_LEGACY"] == "1" {
                return #"{"permissions":["下载管理"]}"#
            }
            if ProcessInfo.processInfo.environment["ROW9_TV_READ_ONLY"] == "1" {
                return #"{"permissions":["我的媒体库"],"subtitleManagement":true}"#
            }
            return #"{"permissions":["我的媒体库","下载管理","资源搜索","探索"],"calendarSnapshot":true,"activityTools":true,"resourceReview":true,"streamSpecs":true,"unifiedSearch":true,"subtitleManagement":true,"subtitleCenter":true}"#
        case "/api/v1/mobile/for-you":
            if ProcessInfo.processInfo.environment["ROW9_TV_EXTRA_SHELF"] == "1" {
                let saved = #"{"key":"MOV:904","type":"MOV","tmdbid":"904","title":"First Light","display_title":"破晓","year":2024,"local":false}"#
                return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"recent","title":"最近入库","items":[\#(films)]},{"id":"saved","title":"我的收藏","items":[\#(saved)]}]}}"#
            }
            return #"{"code":0,"data":{"personalized":true,"sections":[{"id":"recent","title":"最近入库","items":[\#(films)]}]}}"#
        case "/api/v1/search/films", "library":
            if ProcessInfo.processInfo.environment["ROW9_TV_LONG_LIST"] == "1" {
                let others = (904...922).map { id in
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
            return #"{"local":true,"complete":true,"versions":[\#(uhd),\#(hd)],"episodes":{}}"#
        case "films/MOV/903/library":
            return #"{"local":true,"complete":true,"versions":[{"file":"The.Last.Meridian.mkv","item_id":"night","file_key":"\#(key)","resolution":"1080p","size":"7.2 GB"}],"episodes":{}}"#
        case "films/TV/902/library":
            return #"{"local":true,"complete":true,"versions":[],"episodes":{"3":[{"file":"Last.Letter.S02E03.mkv","item_id":"letters","file_key":"\#(key)","resolution":"4K"}]}}"#
        case "films/TV/902/info":
            return #"{"seasons":[{"number":2,"total":4}],"vote":8.8,"overview":"深夜电车上，一封迟到了十年的信把她带回故乡。","backdrop":"/stills/902"}"#
        case "films/MOV/901/info":
            return #"{"vote":8.2,"overview":"最后一班山间慢车，驶向樱花盛开的无人车站。","backdrop":"/stills/901"}"#
        case "films/MOV/903/info":
            return #"{"vote":8.6,"overview":"太阳熄灭前的最后一班飞船，捎来一封来自明天的信。","backdrop":"/stills/903"}"#
        case "following/agenda":
            return #"{"today":"2026-12-26","pending":false,"partial":false,"searches":[],"history":[],"events":[{"date":"2026-12-26","key":"TV:902","type":"TV","tmdbid":"902","title":"末班来信","backdrop":"/stills/902","season":2,"spec_episode":3},{"date":"2026-12-27","key":"MOV:903","type":"MOV","tmdbid":"903","title":"长夜尽头","region":"US","name":"数字发行","backdrop":"/stills/903"}]}"#
        case "activity":
            return #"{"items":[{"id":12,"revision":2,"state":"ready","watchable":true,"title":"春日环线","tmdbid":"901","type":"MOV","unread":false,"events":[]}],"revision":2,"issues":0,"unread":0,"more":false}"#
        case "/api/v1/download/now":
            return #"{"code":0,"success":true,"result":[{"id":"legacy","title":"旧版下载任务","progress":48.2,"state":"Downloading","speed":"5 MB/s"}]}"#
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
            let tracks = Self.state.saved ? #"{"file":"Spring.zh.srt","source":"opensubtitles","label":"简体中文","external":true,"sync":{"state":"aligned"}}"# : ""
            return #"{"known":true,"reason":"","tracks":[\#(tracks)],"sources":["assrt","opensubtitles"]}"#
        case "library/subtitle-preferences": return #"{"language":"all","duplicate":"copy"}"#
        case "library/subtitles/search":
            return #"{"results":[{"candidate":"srt","name":"Spring.Line.2160p","source":"opensubtitles","language":"简体中文","format":"SRT","match":true,"rate":"23.976 fps","release":"UHD"},{"candidate":"ass","name":"Spring.Line","source":"assrt","language":"简体中文","format":"ASS","match":false,"rate":"25 fps","release":"WEB","rate_mismatch":true}]}"#
        case "library/subtitles/preview":
            return #"{"options":[{"file":"Spring.srt","copy":"Spring.zh.srt","ticket":"subtitle","can_replace":false,"can_sync":true}]}"#
        case "library/subtitles/save":
            Self.state.saved = true
            return #"{"file":"Spring.zh.srt","replaced":false,"sync":{"state":"aligned"}}"#
        default: return nil
        }
    }
}
#endif
