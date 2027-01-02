import Foundation
import Observation

struct FilmString: Decodable {
    let value: String
    init(_ value: String) { self.value = value }

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let number = try? field.decode(Int.self) {
            value = String(number)
        } else {
            value = try field.decode(String.self)
        }
    }
}

func filmLine(_ fields: String?...) -> String {
    fields.compactMap { $0?.filmText }.joined(separator: " · ")
}

struct CompanionFilm: Decodable, Identifiable {
    let key: String
    let title: String
    let type: String
    let role: String?
    let original_title, image, backdrop, media_server_url, item_id, media_server: String?
    let resolution, effect: String?
    let sound, carrier, default_audio, best_audio: String?
    let enhanced: Bool?
    let spec_episode: Int?
    var version_count: Int?
    private let year, tmdbid, season: FilmString?
    let local: Bool?
    let subscriptions: [FilmSubscription]?
    let task: FilmJob?
    let pending: Bool?
    var calendarNote: String?
    var releaseSchedule: MovieReleaseSchedule?
    var weekday: String?
    var rating: HomeMediaRating?
    #if os(tvOS)
    var overview, premiere: String?
    #endif
    var favoriteKey: String? {
        if let mid = catalogID { return type + ":" + mid }
        if let id = item_id?.filmText { return "local:" + id }
        if key.wholeMatch(of: /(?:MOV|TV):BG:[1-9][0-9]{0,15}/) != nil { return key }
        return nil
    }
    var id: String { key }
    var isTV: Bool { type == "TV" }
    var kind: String { isTV ? "剧集" : "电影" }
    var released: String? { year?.value }
    var catalogID: String? {
        guard let id = tmdbid?.value, id.wholeMatch(of: /(?:DB:)?[1-9][0-9]{0,15}/) != nil else { return nil }
        return id
    }
    var mediaID: String? {
        guard let mid = tmdbid?.value, Int(mid).map({ $0 > 0 }) == true else { return nil }
        return mid
    }
    var isDouban: Bool { catalogID?.hasPrefix("DB:") == true }

    func detailPosters(library: String?, online: String?) -> (main: String?, fallback: String?) {
        if isDouban, library == nil, let poster = online?.filmText {
            return (poster, image?.filmText)
        }
        return (library ?? image?.filmText ?? online, online)
    }
    var seasonNumber: Int {
        let value = season.flatMap { Int($0.value) } ?? subscriptions?.first?.number ?? 1
        return (1...999).contains(value) ? value : 1
    }
    var specSeason: Int? {
        guard let season, let value = Int(season.value), (1...999).contains(value) else { return nil }
        return value
    }
    var art: String? {
        if media_server?.lowercased() == "jellyfin", let item_id,
           item_id.wholeMatch(of: /[a-zA-Z0-9-]{1,128}/) != nil {
            return "/mediaserver/image?item_id=\(item_id)&image_type=Backdrop"
        }
        if let path = backdrop?.filmText { return path }
        guard let item_id, ["jellyfin", "emby"].contains(media_server ?? ""),
            item_id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
        else { return nil }
        return "/mediaserver/image?item_id=\(item_id)&image_type=Backdrop"
    }
    var ownedSpec: String {
        guard local == true, !isTV, let resolution = resolution?.filmText else { return "" }
        return [resolution, effect?.filmText].compactMap { $0 }.joined(separator: " ")
    }
    var candidate: MediaCandidate {
        MediaCandidate(
            id: id, title: title, year: released, mediaType: type, vote: nil,
            posterPath: image, tmdbID: mediaID, overview: nil, link: nil)
    }
}

extension CompanionFilm {
    init(subscription: SubscriptionItem, source: SubscriptionSource, episode: Int? = nil) {
        let kind = source.isMovie ? "MOV" : "TV"
        self.init(
            key: "\(kind):\(source.mediaID):\(source.season)", title: subscription.name, type: kind, role: nil,
            original_title: nil, image: subscription.posterPath, backdrop: subscription.backdropPath, media_server_url: nil,
            item_id: nil, media_server: nil, resolution: nil, effect: nil, sound: nil, carrier: nil,
            default_audio: nil, best_audio: nil, enhanced: nil, spec_episode: episode,
            year: subscription.year.map(FilmString.init), tmdbid: FilmString(source.mediaID),
            season: source.isMovie ? nil : FilmString(String(source.season)), local: nil,
            subscriptions: nil, task: nil, pending: nil)
    }

    init(watchEntry entry: WatchEntry) {
        type = entry.type
        key = "local:" + entry.libraryID
        title = entry.title
        year = entry.year.map(FilmString.init)
        tmdbid = entry.tmdbid.map(FilmString.init)
        image = entry.image
        item_id = entry.libraryID
        media_server = "jellyfin"
        season = entry.season.map { FilmString(String($0)) }
        local = true
        role = nil
        original_title = nil
        backdrop = nil
        media_server_url = nil
        resolution = nil
        effect = nil
        sound = nil
        carrier = nil
        default_audio = nil
        best_audio = nil
        enhanced = nil
        spec_episode = nil
        subscriptions = nil
        task = nil
        pending = nil
    }

    init(home: MediaDetailItem) {
        #if os(tvOS)
        overview = home.overview
        #endif
        let identified = home.tmdbID.wholeMatch(of: /(?:DB:)?[1-9][0-9]{0,15}/) != nil
        type = ["TV", "SHOW"].contains(home.mediaType.uppercased()) ? "TV" : "MOV"
        key = identified ? type + ":" + home.tmdbID : "home:" + home.id + ":" + home.title
        title = home.title
        role = nil
        year = home.year.map(FilmString.init)
        tmdbid = identified ? FilmString(home.tmdbID) : nil
        rating = home.ratings.first { HomeRatingLogo.normalizedSource(for: $0.source) == "douban" }
        image = home.posterPath
        backdrop = home.backdropPath
        original_title = nil
        media_server_url = home.libraryURL?.absoluteString
        item_id = home.libraryItemID
        media_server = home.libraryServer
        resolution = nil
        effect = nil
        sound = nil
        carrier = nil
        default_audio = nil
        best_audio = nil
        enhanced = nil
        #if os(tvOS)
        spec_episode = home.resumeEpisode
        season = home.resumeSeason.map { FilmString(String($0)) }
        local = home.libraryItemID?.filmText == nil ? nil : true
        #else
        spec_episode = nil
        season = nil
        local = nil
        #endif
        subscriptions = nil
        task = nil
        pending = nil
    }
}

struct FilmSubscription: Decodable, Identifiable {
    let id: Int
    let season: String?
    let total: Int?
    let missing: [Int]?
    let state, resolution: String?
    let upgrade: Bool?
    var number: Int? { season.flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "Ss"))) } }

    var summary: String {
        let status = switch state {
        case "D": "等待搜索"
        case "S": "正在搜索"
        case "P": "订阅已暂停"
        case "F": "已完成"
        default: "已订阅"
        }
        let quality = resolution?.filmText
        return filmLine(status, quality == "4k" || quality == "8k" ? quality?.uppercased() : quality,
                        upgrade == true ? "洗版" : nil)
    }
}

struct FilmJob: Decodable {
    let state: String
    let episode, resolution, effect: String?
    let progress: Double?
    var target: String {
        if let episode = episode?.filmText { return episode }
        let text = [resolution?.filmText, effect?.filmText].compactMap { $0 }.joined(separator: " ")
        return text.isEmpty ? InboxItem.label(state) : text
    }
    var summary: String {
        let status = InboxItem.label(state)
        return target == status ? status : filmLine(status, target)
    }
}

struct CompanionPage: Decodable {
    let items: [CompanionFilm]
    let pages: Int?
    let more: Bool?
    let unavailable: [String]?
    let fallback, partial: Bool?
    let total: Int?

    var notice: String? {
        if fallback == true { return "多语言搜索暂不可用，已使用本地搜索" }
        if partial == true { return "搜索结果不完整" }
        return unavailable?.isEmpty == false ? "部分状态暂时不可用" : nil
    }
}

struct FilmCatalog: Decodable {
    struct Credit: Decodable, Identifiable {
        let id, name, role: String
        let image, character: String?
        var identity: String { role + ":" + id }
        var personID: Int? {
            guard id.wholeMatch(of: /[1-9][0-9]{0,12}/) != nil else { return nil }
            return Int(id)
        }
    }
    private(set) var people: [Credit]?
    let related: [CompanionFilm]?
    private(set) var title, year, image, premiere, original_title, logo: String?
    private(set) var countries: [String]?
    let languages: [String]?
    private(set) var imdb_id: String?
    let tmdbRating: HomeMediaRating?
    let vote: Double?
    private(set) var runtime_minutes: Int?
    private(set) var directors, cast: [String]?
    struct Season: Decodable {
        let number: Int
        let total: Int?
    }
    let seasons: [Season]?
    struct Aired: Decodable {
        let season, episode: Int
    }
    let lastAired: Aired?
    private(set) var backdrop: String?
    private(set) var genres: [String]?
    private(set) var overview: String?
    private(set) var etag: String?
    private(set) var library_rating: Double?

    private enum CodingKeys: String, CodingKey {
        case title, year, image, logo, etag, library_rating
        case lastAired = "last_aired"
        case tmdbRating = "tmdb_rating"
        case people, related, premiere, original_title, countries, languages
        case imdb_id, vote, runtime_minutes, directors, cast, seasons, backdrop, genres, overview
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        people = try fields.decodeIfPresent([Credit].self, forKey: .people)
        title = try fields.decodeIfPresent(String.self, forKey: .title)
        year = try fields.decodeIfPresent(FilmString.self, forKey: .year)?.value
        image = try fields.decodeIfPresent(String.self, forKey: .image)
        logo = try? fields.decode(String.self, forKey: .logo)
        etag = try fields.decodeIfPresent(String.self, forKey: .etag)
        library_rating = try fields.decodeFlexibleDoubleIfPresent(forKey: .library_rating)
        related = try fields.decodeIfPresent([CompanionFilm].self, forKey: .related)
        premiere = try fields.decodeIfPresent(String.self, forKey: .premiere)
        original_title = try fields.decodeIfPresent(String.self, forKey: .original_title)
        countries = try fields.decodeIfPresent([String].self, forKey: .countries)
        languages = try fields.decodeIfPresent([String].self, forKey: .languages)
        imdb_id = try fields.decodeIfPresent(String.self, forKey: .imdb_id)
        tmdbRating = try? fields.decode(HomeMediaRating.self, forKey: .tmdbRating)
        vote = try fields.decodeFlexibleDoubleIfPresent(forKey: .vote)
        runtime_minutes = try fields.decodeFlexibleIntIfPresent(forKey: .runtime_minutes)
        directors = try fields.decodeIfPresent([String].self, forKey: .directors)
        cast = try fields.decodeIfPresent([String].self, forKey: .cast)
        seasons = try fields.decodeIfPresent([Season].self, forKey: .seasons)
        lastAired = try? fields.decode(Aired.self, forKey: .lastAired)
        backdrop = try fields.decodeIfPresent(String.self, forKey: .backdrop)
        genres = try fields.decodeIfPresent([String].self, forKey: .genres)
        overview = try fields.decodeIfPresent(String.self, forKey: .overview)
    }

    // Keep provider-only data (seasons, ratings and related films) when filling library gaps.
    func supplementingLibrary(_ local: FilmCatalog) -> FilmCatalog {
        var result = self
        result.etag = local.etag
        result.library_rating = local.library_rating
        result.title = local.title ?? title
        result.original_title = local.original_title ?? original_title
        result.year = local.year ?? year
        result.image = local.image ?? image
        result.logo = local.logo?.filmText ?? logo
        result.backdrop = local.backdrop ?? backdrop
        result.overview = local.overview ?? overview
        result.premiere = local.premiere ?? premiere
        result.countries = local.countries ?? countries
        result.runtime_minutes = local.runtime_minutes ?? runtime_minutes
        result.genres = local.genres ?? genres
        result.imdb_id = local.imdb_id ?? imdb_id
        result.directors = local.directors ?? directors
        result.cast = local.cast ?? cast
        result.people = ["creator", "actor"].flatMap { role -> [Credit] in
            let remote = (people ?? []).filter { $0.role == role }
            let entries = (local.people ?? []).filter { $0.role == role }
            guard !entries.isEmpty else { return remote }
            return entries.map { entry in
                let matches = remote.filter {
                    entry.personID == nil ? $0.name.lowercased() == entry.name.lowercased() : $0.id == entry.id
                }
                guard matches.count == 1, let match = matches.first else { return entry }
                return Credit(id: match.id, name: entry.name, role: role, image: match.image,
                              character: entry.character ?? match.character)
            }
        }
        return result
    }

    static func titleLogo(local: String?, online: String?, baseURL: URL, failed: Set<URL>) -> URL? {
        if let local, local.hasPrefix("/mediaserver/image?"),
           URLComponents(string: local)?.queryItems?.contains(URLQueryItem(name: "image_type", value: "Logo")) == true,
           let url = HomeImageURLResolver.resolvedURL(path: local, baseURL: baseURL), !failed.contains(url) {
            return url
        }
        guard let online, online.hasPrefix("/tmdb/logo?"),
              let url = HomeImageURLResolver.resolvedURL(path: online, baseURL: baseURL), !failed.contains(url)
        else { return nil }
        return url
    }
}

/// The server verifies this exact version again at each step. Never send a path or a version index.
struct LibraryVersionTarget: Hashable, Identifiable {
    let kind, mid, item, key: String
    let season, episode: Int
    var id: Self { self }

    init?(film: CompanionFilm, file: FilmHoldings.Version, season: Int, episode: Int?) {
        guard let owner = file.item_id, owner.wholeMatch(of: /[a-zA-Z0-9-]{1,128}/) != nil,
              let key = file.file_key, key.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        switch film.type {
        case "TV":
            guard let episode, (1...999).contains(season), (1...9999).contains(episode) else { return nil }
            self.season = season
            self.episode = episode
        case "MOV":
            self.season = 0
            self.episode = 0
        default: return nil
        }
        kind = film.type
        mid = film.mediaID ?? "local"
        item = owner
        self.key = key
    }

    var fields: [String: any Sendable] {
        ["kind": kind, "mid": mid, "item": item, "season": season, "episode": episode, "key": key]
    }

    var episodeLabel: String? {
        kind == "TV" ? String(format: "S%02dE%02d", season, episode) : nil
    }

    func matches(_ file: FilmHoldings.Version) -> Bool {
        file.item_id == item && file.file_key == key
    }

    func accepts(_ candidate: ReleaseTarget) -> Bool {
        guard candidate.kind == kind, candidate.mediaID == mid, let lookup = candidate.lookup else { return false }
        if kind == "MOV" { return candidate.episode.isEmpty }
        return lookup.season == season && lookup.episode == episode
    }
}

struct FilmHoldings: Decodable {
    struct EpisodeDetail: Decodable {
        let title, still, overview: String?
        let runtime_minutes: Int?
    }

    // Optional on older servers and when the request did not ask for metadata.
    let episode_details: [String: EpisodeDetail]?

    struct Version: Decodable {
        struct Cut: Decodable {
            let name, label: String
            let matched: String?
        }
        let cut: Cut?
        let original_file: String?

        struct StreamField: Decodable, Identifiable, Equatable {
            let label: String
            let value: String
            let unit: String?
            var id: String { label }

            init(_ label: String, _ value: String, _ unit: String? = nil) {
                self.label = label
                self.value = value
                self.unit = unit
            }
        }
        struct StreamDetails: Decodable {
            let video: [StreamField]
            let audio: [String: [StreamField]]
        }
        struct Probe: Decodable, Equatable {
            let kind, item, key: String
            let season: Int
        }
        struct Inspection: Decodable {
            let key: String
            let details: StreamDetails?
        }
        let stream_details: StreamDetails?
        let stream_probe: Probe?
        struct Subtitle: Decodable {
            let label: String
            let external: Bool
            let indexed: Bool?
            let language, format: String?
            let file, source: String?
            let commentary, sdh, forced: Bool?
        }
        struct AudioTrack: Decodable, Identifiable {
            let id: Int
            let label: String
            let codec, spatial, language, layout, channel_label, title: String?
            let commentary: Bool?
            let channels, bitrate: Int?
            let lossless, is_default, is_best: Bool?
        }
        let sound, carrier, effect: String?
        let enhanced: Bool?
        let inferred: [String]?
        let audio: [String]?
        let audio_tracks: [AudioTrack]?
        let default_audio, best_audio, video_detail, inference_note, source: String?
        let specs: ServerSpecs?
        let lossless_surround: Bool?
        var chinese: Bool?
        var subtitles: [Subtitle]?
        let resolution, range, size, codec, file, folder, url, file_key, item_id: String?
        var displayPath: String? {
            guard let file = file?.filmText else { return nil }
            guard let folder = folder?.filmText else { return file }
            return (folder as NSString).appendingPathComponent(file)
        }
        var spec: String {
            [resolution?.filmText, range?.filmText].compactMap { $0 }.joined(separator: " ")
        }
    }
    var local: Bool
    let complete: Bool
    let can_delete_versions: Bool?
    let metadata: FilmCatalog?
    let item_id, media_server: String?
    let server: String?
    var url: String?
    var versions: [Version]
    var episodes: [String: [Version]]

    mutating func removeVersion(_ target: LibraryVersionTarget, season: Int) {
        if target.kind == "TV" {
            guard target.season == season else { return }
            let key = String(target.episode)
            episodes[key]?.removeAll(where: target.matches)
            if episodes[key]?.isEmpty == true { episodes[key] = nil }
        } else if versions.contains(where: target.matches) {
            versions.removeAll(where: target.matches)
            local = !versions.isEmpty
            url = versions.first?.url
        }
    }
    var storedEpisodes: [Int] {
        episodes.compactMap { key, files in files.isEmpty ? nil : Int(key) }.sorted()
    }

    func hasFiles(tv: Bool) -> Bool { tv ? !storedEpisodes.isEmpty : !versions.isEmpty }
    func offersFiles(tv: Bool) -> Bool { local && (!complete || hasFiles(tv: tv)) }

    func files(episode: Int?) -> [Version] {
        guard let episode else { return versions }
        return episodes[String(episode)] ?? []
    }

    func label(tv: Bool, season: Int, total: Int?) -> String {
        guard local else { return "" }
        if !tv { return versions.first(where: { !$0.spec.isEmpty })?.spec ?? "" }
        guard complete, !episodes.isEmpty else { return "" }
        let prefix = String(format: "S%02d · ", season)
        if let total, total > 0, episodes.keys.allSatisfy({ (1...total).contains(Int($0) ?? 0) }) {
            return prefix + "\(episodes.count)/\(total)"
        }
        return prefix + "\(episodes.count) 集"
    }
}

struct MovieTicket: Decodable, Equatable, Sendable {
    let stars, version: Int
    let note: String
    let sentStars, number, previousStars: Int?
    let sentAt, previous: TimeInterval?
    let logo: String?
    let personalStars: Int?
    let checkedAt: TimeInterval?
    let imported, pullEnabled: Bool?

    func needsRatingRead(now: TimeInterval) -> Bool {
        pullEnabled == true && now - (checkedAt ?? 0) >= 6 * 3600
    }

    func doubanRating(confirmed: Bool, connection: String?) -> [String: any Sendable]? {
        guard confirmed, let connection, !connection.isEmpty, (1...5).contains(stars), version > 0 else { return nil }
        return ["version": version, "stars": stars, "connection": connection]
    }
}

struct InboxItem: Decodable, Identifiable {
    let ticket: MovieTicket?
    struct TorrentChoice: Decodable, Identifiable {
        let tmdbid, type, title, year: String
        var id: String { type + ":" + tmdbid }
    }
    var torrentChoices: [TorrentChoice]?
    let review: String?
    struct Formats: Decodable {
        let resolution, effect, sound, carrier: String?
        let enhanced: Bool?
    }
    let formats: Formats?
    var listFormats: FilmFormats? {
        // Old servers only know the release description, even for imported jobs.
        let advertised = formats == nil && state != "ready"
        let result = FilmFormats(
            resolution: advertised ? resolution : formats?.resolution,
            effect: advertised ? effect : formats?.effect,
            enhanced: formats?.enhanced,
            sound: state == "ready" ? formats?.sound : nil,
            carrier: state == "ready" ? formats?.carrier : nil)
        return result.isEmpty ? nil : result
    }
    struct Event: Decodable {
        let kind: String
        let time: Double
        let detail: String?
        let watchable: Bool?
        var title: String { kind == "ready" && watchable == true ? "可以观看" : InboxItem.label(kind) }
    }
    struct Live: Decodable {
        let progress: Double
        let speed: Double
        let at: TimeInterval?
    }
    struct Conflict: Decodable {
        let old, new: String
        let oldSize, newSize: Int64
    }
    let id, revision: Int
    let title, state: String
    let canHandleMissing: Bool?
    let watchable: Bool?
    let media_server, item_id: String?
    let runtime_minutes: Int?
    let delivery, watchUrl: String?
    var watchLink: URL? {
        guard state == "ready", watchable == true, let watchUrl, let url = URL(string: watchUrl),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }
    var statusTitle: String {
        if state == "ready", watchable == true { return "可以观看" }
        if state == "sorted" || (state == "complete" && delivery != "save") { return "正在入库" }
        return Self.label(state)
    }
    let type: String?
    fileprivate let tmdbid: FilmString?
    let unread: Bool
    let shared: Bool?
    let image, backdrop, episode, year, original_title, size, effect, resolution, client: String?
    let events: [Event]
    let files: [String]?
    let live: Live?
    let conflict: Conflict?
    var date: Date { Date(timeIntervalSince1970: events.first?.time ?? 0) }
    var subtitle: String { filmLine(episode?.filmText ?? year, size, runtime_minutes.map { "\($0) 分钟" }) }
    var progress: Double? { live.map { min(max(0, $0.progress), 100) } }
    var timeline: [Event] {
        let acknowledged = events.contains { ["running", "awaiting", "paused", "queued"].contains($0.kind) }
        return acknowledged ? events.filter { $0.kind != "submitted" } : events
    }
    static func label(_ state: String) -> String {
        switch state {
        case "match": "订阅命中"
        case "manual": "手动添加"
        case "submitted": "已提交下载"
        case "running": "下载中"
        case "queued": "排队中"
        case "paused": "已暂停"
        case "awaiting": "等待开始"
        case "complete": "下载完成"
        case "sorted": "整理完成"
        case "copying": "正在复制"
        case "skipped": "已跳过"
        case "removed": "已移除"
        case "ready", "indexed": "已入库"
        case "watched": "已看完"
        case "missing": "未找到任务"
        case "unlinked": "下载待核对"
        case "download_error": "下载失败"
        case "transfer_error": "整理失败"
        case "conflict": "文件重名"
        case "identify": "待确认片名"
        case "handled": "已处理"
        default: "状态待确认"
        }
    }
    var action: (code: String, name: String, permission: String)? {
        switch state {
        case "running", "queued": ("pause", "暂停", "下载管理")
        case "paused": ("resume", "继续", "下载管理")
        case "awaiting": ("resume", "开始下载", "下载管理")
        case "missing" where canHandleMissing == true: ("handle-missing", "标记为已处理", "下载管理")
        case "complete" where delivery == nil: ("organize", "立即整理", "媒体整理")
        case "sorted": ("sync", "同步片库", "我的媒体库")
        case "conflict" where conflict != nil: ("keep", "核对文件", "媒体整理")
        default: nil
        }
    }
}

extension CompanionFilm {
    init?(task: InboxItem) {
        guard let kind = task.type, kind == "MOV" || kind == "TV", task.title.filmText != nil
        else { return nil }
        let localID = task.state == "watched" && kind == "MOV" ? task.item_id?.filmText : nil
        let key = localID.map { "local:" + $0 } ?? "\(kind):\(task.tmdbid?.value ?? "")"
        let season = kind == "TV" ? task.episode?.uppercased().firstMatch(of: /^S([0-9]{1,3})(?:\s*E|$)/) : nil
        self.init(
            key: key, title: task.title, type: kind, role: nil,
            original_title: task.original_title, image: task.image, backdrop: task.backdrop,
            media_server_url: nil, item_id: localID, media_server: task.media_server, resolution: nil, effect: nil,
            sound: nil, carrier: nil, default_audio: nil, best_audio: nil, enhanced: nil, spec_episode: nil,
            year: task.year.map(FilmString.init), tmdbid: task.tmdbid, season: season.map { FilmString(String($0.1)) },
            local: localID == nil ? nil : true, subscriptions: nil, task: nil, pending: nil)
        guard catalogID != nil || localID != nil else { return nil }
    }
}

struct ReleaseAlert: Identifiable, Decodable {
    let id: String
    let date: String
    let film: CompanionFilm
    let unread: Bool

    var subtitle: String {
        let day = BroadcastDay.parse(date).map(BroadcastDay.label) ?? date
        let event = film.isTV ? "第 \(film.seasonNumber) 季开播" : "数字发行"
        return "\(day) · \(event)"
    }
}

struct InboxPage: Decodable {
    let ticketCount: Int?
    let items: [InboxItem]
    let releases: [ReleaseAlert]?
    let releaseUnread: [String]?
    let history: [InboxItem.Event]?
    let revision, issues, unread: Int
    let more: Bool
    let queueKeys: Set<String>?
    let fallback, partial: Bool?

    var searchNotice: String? {
        if fallback == true { return "多语言搜索暂不可用，已按本地记录查找" }
        if partial == true { return "部分别名未能匹配" }
        return nil
    }
}

struct FilmTaskPages {
    private(set) var tasks: [InboxItem] = []
    private(set) var history: [InboxItem.Event] = []
    private(set) var before: Int?

    var hasRecords: Bool { !tasks.isEmpty || !history.isEmpty }

    mutating func receive(_ page: InboxPage, first: Bool) {
        if first {
            history = page.history ?? []
            tasks = []
        }
        var seen = Set(tasks.map(\.id))
        tasks.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
        before = page.more ? page.items.last?.revision : nil
    }
}

/// The overview and task tab share one first page. Pages are scoped to the exact title and account permissions.
@MainActor @Observable
final class FilmTaskStore {
    struct Scope: Equatable {
        let key: String
        let permissions: Set<String>
        let activityTools: Bool
        var client: String?

        var canReadQueue: Bool {
            activityTools && permissions.isSuperset(of: ["下载管理", "资源搜索"])
        }
    }

    private(set) var scope: Scope?
    private(set) var page = FilmTaskPages()
    private(set) var queue = ActivityQueue()
    var transfers: [QueueTransfer] {
        guard let scope, scope.canReadQueue else { return [] }
        return queue.entries.filter { row in
            guard let kind = row.task.mediaType, let mid = row.task.tmdbID else { return false }
            if let client = scope.client, row.info?.client != client { return false }
            return kind + ":" + mid == scope.key && row.info?.complete != true
        }
    }
    private(set) var queuePending = false
    private(set) var loading = false
    private(set) var appending = false
    private(set) var historyFailed = false
    var failed: Bool { historyFailed || queue.error != nil }
    private(set) var checked = false
    private var generation = 0

    func offersTasks(in scope: Scope?, subscribed: Bool, fromTask: Bool, selected: Bool) -> Bool {
        if subscribed { return true }
        guard let scope else { return false }
        let sameFilm = self.scope == scope
        if sameFilm && (page.hasRecords || !transfers.isEmpty || failed) { return true }
        return (selected || fromTask) && (!sameFilm || !checked || loading)
    }

    func load(_ scope: Scope, session: CompanionSession, more: Bool = false) async {
        if more && (self.scope != scope || loading || page.before == nil) { return }
        if self.scope != scope {
            self.scope = scope
            page = FilmTaskPages()
            queue = ActivityQueue(client: scope.canReadQueue ? scope.client ?? "" : "")
            checked = false
        }
        generation += 1
        let request = generation
        loading = true
        appending = more
        historyFailed = false
        if !more { queuePending = false }
        defer { if generation == request { loading = false } }
        var query = ["film": scope.key]
        if more, let before = page.before { query["before"] = String(before) }
        else { query["history"] = "1" }
        do {
            let response: InboxPage = try await session.api.companion("activity", query: query)
            guard !Task.isCancelled, request == generation else { return }
            page.receive(response, first: !more)
        } catch {
            guard !Task.isCancelled, request == generation else { return }
            historyFailed = true
        }
        // Existing history guarantees a tab. Defer the queue until tasks or episodes are visible.
        if !more, scope.canReadQueue {
            if page.hasRecords { queuePending = true }
            else { await loadQueue(scope, session: session) }
        }
        guard !Task.isCancelled, request == generation else { return }
        checked = true
    }

    func loadQueue(_ scope: Scope, session: CompanionSession) async {
        guard self.scope == scope, scope.canReadQueue, session.activityTools,
              session.can("下载管理"), session.can("资源搜索") else { return }
        let request = generation
        await queue.refresh(session)
        guard !Task.isCancelled, request == generation else { return }
        queuePending = false
    }
}

struct CompanionReply: Decodable {
    let batch: String?
    let saved, submitted, added: Bool?
    let removed: Int?
}

struct TMDBPreferences: Decodable, Equatable, Sendable {
    let region, language, serverLanguage: String
    var effectiveLanguage: String { language == "inherit" ? serverLanguage : language }

    enum Field: String, CaseIterable {
        case region, language
        var title: String { self == .region ? "地区" : "资料语言" }
        var symbol: String { self == .region ? "globe" : "character.bubble" }
        var choices: [(code: String, name: String)] {
            switch self {
            case .region:
                [("US", "美国"), ("CN", "中国大陆"), ("HK", "中国香港"),
                 ("TW", "中国台湾"), ("JP", "日本"), ("GB", "英国")]
            case .language:
                [("inherit", "跟随服务器"), ("zh-CN", "简体中文"), ("zh-TW", "繁體中文"),
                 ("en-US", "English"), ("ja-JP", "日本語")]
            }
        }
        func label(_ code: String) -> String { choices.first { $0.code == code }?.name ?? code }
    }
    subscript(field: Field) -> String { field == .region ? region : language }
    var summary: String { Field.region.label(region) + " · " + Field.language.label(effectiveLanguage) }
}

@MainActor @Observable
final class CompanionSession {
    let api: NastoolAPIClient
    let watchLater: WatchLaterStore
    let playback: PlaybackStore
    var canViewPlayback: Bool { can("探索") && can("我的媒体库") }
    let covers = CoverArtwork()
    private(set) var filmLogos = FilmLogoCache()
    private(set) var tmdbPreferences: TMDBPreferences? {
        didSet {
            if oldValue?.effectiveLanguage != tmdbPreferences?.effectiveLanguage {
                filmLogos = FilmLogoCache()
                if oldValue != nil { changed() }
            }
        }
    }
    var tmdbRegion: String { tmdbPreferences?.region ?? "US" }
    private var preferencesRevision = 0
    private(set) var savingTMDB = false

    func saveTMDB(_ field: TMDBPreferences.Field, value: String) async throws {
        guard let prefs = tmdbPreferences, !savingTMDB, value != prefs[field] else { return }
        savingTMDB = true
        defer { savingTMDB = false }
        let next: TMDBPreferences = try await api.companion("tmdb-preferences", body: [field.rawValue: value])
        guard tmdbPreferences != nil else { return }
        preferencesRevision += 1
        tmdbPreferences = next
    }

    private(set) var canWatchLater = false
    let favorites = FilmFavorites()
    let homeLayout: HomeLayoutStore
    private(set) var canSyncHome = false
    private(set) var supportsFavorites = false
    var canFavorite: Bool { supportsFavorites && can("探索") }
    private var supportsFilmography = false
    var canBrowsePeople: Bool { supportsFilmography && can("探索") }
    private(set) var canReadPersonProfile = false
    let resourceSearches = ResourceSearches()
    private(set) var permissions: Set<String>?
    private(set) var legacy = false
    private(set) var resourceReview = false
    private(set) var searchTasks = false
    private(set) var unifiedSearch = false
    private(set) var streamSpecs = false
    private(set) var releaseCalendar = false
    private(set) var calendarSnapshot = false
    private(set) var movieReleases = false
    private(set) var releaseAlerts = false
    private(set) var subscriptionSettings = false
    private(set) var activityTools = false
    private(set) var sharedDownloads = false
    private(set) var watchableActivity = false
    private(set) var watchedActivity = false
    private(set) var movieTickets = false
    private(set) var personalDouban = false
    private(set) var accountLinks = false
    private(set) var libraryMetadata = false
    private(set) var logoPreload = false
    private(set) var charts: [DiscoveryChart] = []
    private(set) var subtitleManagement = false
    private(set) var subtitleCenter = false
    private var connectionFailure: Error?
    private(set) var isConnecting = false
    var connectionError: String? { connectionFailure?.displayMessage }
    var initialConnectionIssue: ServerConnectionIssue? {
        guard permissions == nil, !legacy, let connectionFailure else { return nil }
        return ServerConnectionIssue(connectionFailure)
    }
    private(set) var unread = 0
    private(set) var revision = 0
    private(set) var changes = 0
    var hasInbox: Bool { permissions?.isDisjoint(with: ["下载管理", "媒体整理", "订阅管理"]) == false }
    func can(_ operation: String) -> Bool { permissions?.contains(operation) == true }
    init(api: NastoolAPIClient) {
        self.api = api
        watchLater = WatchLaterStore(api: api)
        playback = PlaybackStore(api: api)
        homeLayout = HomeLayoutStore(api: api)
    }

    func connect() async {
        isConnecting = true
        defer { isConnecting = false }
        let revision = preferencesRevision
        struct Access: Decodable {
            let tmdbPreferences: TMDBPreferences?
            let homeLayout: Bool?
            let favorites: Bool?
            let watchLater: Bool?
            let filmography: Bool?
            let personProfile: Bool?
            let permissions: Set<String>
            let resourceReview: Bool?
            let searchTasks: Bool?
            let unifiedSearch: Bool?
            let streamSpecs: Bool?
            let releaseCalendar: Bool?
            let calendarSnapshot: Bool?
            let movieReleases: Bool?
            let releaseAlerts: Bool?
            let subscriptionSettings: Bool?
            let activityTools: Bool?
            let sharedDownloads: Bool?
            let watchableActivity: Bool?
            let watchedActivity: Bool?
            let movieTickets: Bool?
            let personalDouban: Bool?
            let accountLinks: Bool?
            let libraryMetadata: Bool?
            let logoPreload: Bool?
            let charts: [DiscoveryChart]?
            let subtitleManagement: Bool?
            let subtitleCenter: Bool?
        }
        do {
            let access: Access = try await api.companion("capabilities")
            try Task.checkCancellation()
            if revision == preferencesRevision { tmdbPreferences = access.tmdbPreferences }
            permissions = access.permissions
            activityTools = access.activityTools == true
            sharedDownloads = activityTools && can("下载管理") && access.sharedDownloads == true
            watchableActivity = access.watchableActivity == true
            #if os(iOS)
            watchedActivity = access.watchedActivity == true && can("我的媒体库") && hasInbox
            movieTickets = watchedActivity && access.movieTickets == true
            personalDouban = movieTickets && access.personalDouban == true
            accountLinks = access.accountLinks == true
            #endif
            libraryMetadata = access.libraryMetadata == true && can("我的媒体库")
            logoPreload = access.logoPreload == true && can("探索")
            charts = can("探索") ? DiscoveryChart.available(access.charts ?? []) : []
            canSyncHome = can("探索") && access.homeLayout == true
            subtitleManagement = access.subtitleManagement == true && can("我的媒体库")
            subtitleCenter = subtitleManagement && access.subtitleCenter == true
            canWatchLater = access.watchLater == true && can("探索") && can("我的媒体库")
            watchLater.setAccess(canWatchLater)
            supportsFavorites = access.favorites == true
            supportsFilmography = access.filmography == true
            canReadPersonProfile = canBrowsePeople && access.personProfile == true
            resourceReview = access.resourceReview == true
            searchTasks = access.searchTasks == true
            unifiedSearch = access.unifiedSearch == true
            streamSpecs = access.streamSpecs == true
            releaseCalendar = access.releaseCalendar == true && can("订阅管理")
            movieReleases = access.movieReleases == true
            calendarSnapshot = access.calendarSnapshot == true && (can("订阅管理") || can("探索"))
            subscriptionSettings = access.subscriptionSettings == true && can("资源搜索") && can("订阅管理")
            releaseAlerts = access.releaseAlerts == true && subscriptionSettings && can("探索")
            legacy = false
            connectionFailure = nil
            if !hasInbox { unread = 0 }
        } catch NastoolAPIError.httpStatus(404), NastoolAPIError.httpStatus(405) {
            legacy = true
            tmdbPreferences = nil
            activityTools = false
            sharedDownloads = false
            watchableActivity = false
            watchedActivity = false
            movieTickets = false
            personalDouban = false
            accountLinks = false
            libraryMetadata = false
            logoPreload = false
            charts = []
            canSyncHome = false
            subtitleManagement = false
            subtitleCenter = false
            canWatchLater = false
            watchLater.setAccess(false)
            supportsFavorites = false
            supportsFilmography = false
            canReadPersonProfile = false
            resourceReview = false
            searchTasks = false
            unifiedSearch = false
            streamSpecs = false
            releaseCalendar = false
            calendarSnapshot = false
            movieReleases = false
            releaseAlerts = false
            subscriptionSettings = false
            permissions = nil
            unread = 0
            connectionFailure = nil
        } catch {
            guard !Task.isCancelled, !error.isRequestCancellation else { return }
            watchedActivity = false
            movieTickets = false
            personalDouban = false
            accountLinks = false
            canWatchLater = false
            subtitleManagement = false
            subtitleCenter = false
            releaseCalendar = false
            calendarSnapshot = false
            movieReleases = false
            releaseAlerts = false
            subscriptionSettings = false
            watchLater.setAccess(false)
            connectionFailure = error
            if case NastoolAPIError.authorizationFailure = error {
                permissions = nil
                tmdbPreferences = nil
                sharedDownloads = false
                charts = []
                canSyncHome = false
                legacy = false
                unread = 0
            }
        }
    }

    func activityQuery(_ fields: [String: String]) -> [String: String] {
        var query = fields
        if releaseAlerts { query["alerts"] = "1" }
        if watchedActivity { query["watched"] = "1" }
        return query
    }

    func syncBadge() async {
        struct Count: Decodable { let unread: Int }
        let version = revision
        guard hasInbox, let response: Count = try? await api.companion("activity", query: activityQuery(["count": "1"])),
            !Task.isCancelled, version == revision
        else { return }
        unread = response.unread
    }

    func observe(_ page: InboxPage) { unread = page.unread }
    func changed() { changes += 1 }

    func mark(_ operation: String, item: InboxItem? = nil, at: Int? = nil, batch: String? = nil,
              releases: [String]? = nil) async throws
        -> String?
    {
        var body: [String: any Sendable] = ["operation": operation]
        body["id"] = item?.id
        body["revision"] = item?.revision ?? at
        body["batch"] = batch
        body["releases"] = releases
        if watchedActivity { body["watched"] = true }
        let result: CompanionReply = try await api.companion("activity/read", body: body)
        revision += 1
        await syncBadge()
        return result.batch
    }
}

extension NastoolAPIClient {
    func streamDetails(_ probe: FilmHoldings.Version.Probe) async throws -> FilmHoldings.Version.Inspection {
        try await companion("films/\(probe.kind)/\(probe.item)/streams",
                            query: ["season": String(probe.season), "key": probe.key])
    }

    func holdings(_ film: CompanionFilm, season: Int, metadata: Bool = false) async throws -> FilmHoldings {
        var fields = ["season": String(season)]
        if metadata { fields["metadata"] = "1" }
        fields["item"] = film.item_id?.filmText
        return try await companion("films/\(film.type)/\(film.mediaID ?? "local")/library", query: fields)
    }

    func catalog(_ film: CompanionFilm) async throws -> FilmCatalog? {
        guard let id = film.catalogID else { return nil }
        return try await companion("films/\(film.type)/\(id)/info", query: ["portraits": "1"])
    }
}
