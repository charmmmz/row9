import Foundation

struct PlaybackProfile: Codable, Equatable {
    var device = "Apple TV"
    var player = "Infuse"
    var dv = false
    var truehd = false
    var dtsx = false
}

struct ScorePreferences: Decodable, Equatable {
    var weight = 15
    var profile: PlaybackProfile?
}

struct ReleaseTarget: Hashable {
    let kind, mediaID, episode: String
    private let fallback: String

    init(kind: String, mediaID: String, episode: String, media: String) {
        self.kind = kind == "ANI" ? "TV" : kind
        self.mediaID = mediaID
        self.episode = episode.uppercased().filter { !$0.isWhitespace }
        fallback = mediaID.isEmpty ? media : ""
    }

    // Never compare a pack or a different season against a single library file.
    var lookup: (season: Int, episode: Int)? {
        guard mediaID.wholeMatch(of: /[1-9][0-9]{0,15}/) != nil else { return nil }
        if kind == "MOV" { return (1, 0) }
        guard kind == "TV", let match = episode.wholeMatch(of: /S([0-9]{1,3})E([0-9]{1,4})/),
            let season = Int(match.1), let number = Int(match.2), season > 0, number > 0
        else { return nil }
        return (season, number)
    }

    func versions(in library: FilmHoldings?) -> [FilmHoldings.Version] {
        guard let lookup, let library else { return [] }
        return kind == "MOV" ? library.versions : library.episodes[String(lookup.episode)] ?? []
    }
}

enum SpecField: String, Identifiable, CaseIterable {
    case audio = "音轨"
    case resolution = "分辨率"
    case range = "动态范围"
    case source = "片源"
    case codec = "视频编码"
    case subtitles = "字幕"
    case size = "大小"
    case site = "来源"
    case seeds = "做种"
    var id: Self { self }
}

// Shared by the live file inspector and the release list. Older servers supply
// individual fields only. Do not guess additional formats from the filename.
struct ServerSpecs: Decodable {
    let basis, res, hdr, source, codec, audio, subs: String?
}

struct VersionSpecs {
    let values: [SpecField: String]
    subscript(field: SpecField) -> String { values[field]?.filmText ?? "未知" }

    init(
        specs: ServerSpecs?, resolution: String?, range: String?, source: String?, codec: String?,
        audio: String?, subtitle: String?, size: String?, site: String?, seeds: Int?
    ) {
        values = [
            .audio: specs?.audio ?? audio ?? "", .resolution: specs?.res ?? resolution ?? "",
            .range: specs?.hdr ?? range ?? "", .source: specs?.source ?? source ?? "",
            .codec: specs?.codec ?? codec ?? "", .subtitles: specs?.subs ?? subtitle ?? "",
            .size: size ?? "", .site: site ?? "", .seeds: seeds.map { "\($0) 人" } ?? "",
        ]
    }

    init(_ file: FilmHoldings.Version, server: String?) {
        let tracks = file.subtitles?.map { $0.label + ($0.external ? " · 外挂" : "") }
        self.init(
            specs: file.specs, resolution: file.resolution, range: file.range, source: file.source,
            codec: file.codec, audio: file.audio?.joined(separator: " / "),
            subtitle: tracks.map { $0.isEmpty ? "无字幕" : $0.joined(separator: " / ") },
            size: file.size, site: server?.capitalized, seeds: nil)
    }
}

struct ReleaseOption: Decodable, Identifiable {
    struct Preference: Decodable {
        let tier: Int?
        let group: Int
    }

    let preference: Preference?
    let id: Int
    let available: Bool?
    let name, group, media: String
    let target: ReleaseTarget
    let specs: VersionSpecs
    let audio: [String]
    let seeds: Int?
    let bytes: Double?
    let promotion: String?

    var advertisedFormats: FilmFormats {
        .release(resolution: specs[.resolution], range: specs[.range], audio: specs[.audio])
    }

    var sourceLabel: String {
        specs[.source] == "未知" ? "" : specs[.source]
    }

    var title: String {
        let res = specs[.resolution] == "2160p" ? "4K" : specs[.resolution]
        let src = ["UHD Remux": "原盘封装", "UHD Blu-ray": "蓝光"][specs[.source]] ?? specs[.source]
        let label = [res, src].filter { $0 != "未知" }.joined(separator: " ")
        return label.filmText ?? name
    }

    enum CodingKeys: String, CodingKey {
        case id, site, releasegroup, torrent_name, respix, reseffect, restype, video_encode, audio_tags
        case size, seeders, kind, tmdbid, episode, media, downloadvalue, specs, available, preference
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ k: CodingKeys) -> String { (try? c.decodeFlexibleString(forKey: k)) ?? "" }
        id = try c.decode(Int.self, forKey: .id)
        preference = try c.decodeIfPresent(Preference.self, forKey: .preference)
        available = try? c.decode(Bool.self, forKey: .available)
        media = text(.media)
        target = ReleaseTarget(kind: text(.kind), mediaID: text(.tmdbid), episode: text(.episode), media: media)
        name = text(.torrent_name)
        group =
            text(.releasegroup).trimmingCharacters(in: .whitespacesAndNewlines).filmText ?? text(.site).filmText
            ?? "#\(id)"
        seeds = Int(text(.seeders)).flatMap { $0 < 0 ? nil : $0 }
        audio = (try c.decodeIfPresent([String].self, forKey: .audio_tags) ?? []).filter { !$0.isEmpty && $0 != "未标注" }
        let number = try? c.decode(Double.self, forKey: .size)
        bytes = number ?? DownloadChoice.parseBytes(text(.size))
        let size = bytes.map { String(format: "%.1f GB", $0 / 1_073_741_824) } ?? text(.size)
        promotion = (try? c.decode(Double.self, forKey: .downloadvalue)) == 0 ? "FREE" : nil
        specs = VersionSpecs(
            specs: try c.decodeIfPresent(ServerSpecs.self, forKey: .specs),
            resolution: text(.respix), range: text(.reseffect), source: text(.restype),
            codec: text(.video_encode), audio: audio.joined(separator: " / "), subtitle: nil,
            size: size, site: text(.site), seeds: seeds)
    }

    func recommendationOrder(weight: Int) -> (Int, Int, Int, Int) {
        (preference?.tier ?? 0, RecommendationScore(self, weight: weight).total,
         preference?.group ?? 0, seeds ?? -1)
    }

    func unsupported(by profile: PlaybackProfile?) -> [String] {
        guard let profile else { return [] }
        var issues = [String]()
        if specs[.range].hasPrefix("DV") && !profile.dv { issues.append("杜比视界") }
        if audio.contains(where: { $0.hasPrefix("TrueHD") }) && !profile.truehd { issues.append("TrueHD") }
        if audio.contains("DTS:X") && !profile.dtsx { issues.append("DTS:X") }
        return issues
    }
}

struct RecommendationScore {
    // Keep these ratios aligned with frontend/src/resourceScore.ts. Unknown components
    // represent missing evidence, so a partial score is a lower bound.
    private static let tracks = [
        "TrueHD Atmos": 40, "DTS:X": 40, "TrueHD": 36, "DTS-HD MA": 34, "PCM": 34,
        "FLAC": 34, "DTS-HD": 31, "DD+ Atmos": 30, "DTS": 25, "DD+": 23, "Dolby Digital": 20, "AAC": 18,
    ]
    private static let resolutions = [
        "4320p": 24, "2160p": 24, "1080p": 14, "1080i": 12, "720p": 9, "576p": 5, "480p": 4,
    ]
    private static let ranges = ["DV": 16, "HDR10+": 14, "HDR10": 13, "HDR": 11, "HLG": 11, "SDR": 7]
    private static let sources = [
        "UHD Remux": 15, "Remux": 13, "UHD Blu-ray": 12, "Blu-ray": 11,
        "WEB-DL": 9, "WEB": 8, "BDRip": 8, "WEBRip": 7, "HDTV": 5, "DVD": 4,
    ]
    static let fields: [SpecField] = [.audio, .resolution, .range, .seeds, .source]
    let points: [SpecField: Int]
    let limits: [SpecField: Int]
    var total: Int { points.values.reduce(0, +) }
    var label: String { points.isEmpty ? "—" : String(total) + (points.count == limits.count ? "" : "+") }

    init(_ option: ReleaseOption, weight: Int) {
        let w = [5, 10, 15, 20].contains(weight) ? weight : 15
        let src = 25 - w
        limits = [.audio: 35, .resolution: 25, .range: 15, .seeds: w, .source: src]
        let s = option.specs
        func scale(_ v: Int?, _ max: Int, _ amount: Int) -> Int? {
            v.map { Int((Double($0 * amount) / Double(max)).rounded()) }
        }
        var values: [SpecField: Int] = [:]
        values[.audio] = scale(option.audio.compactMap { Self.tracks[$0] }.max(), 40, 35)
        values[.resolution] = scale(Self.resolutions[s[.resolution]], 24, 25)
        values[.range] = scale(Self.ranges[s[.range].hasPrefix("DV") ? "DV" : s[.range]], 16, 15)
        values[.source] = scale(Self.sources[s[.source]], 15, src)
        if let n = option.seeds {
            values[.seeds] = scale(n >= 50 ? 5 : n >= 20 ? 4 : n >= 5 ? 2 : n > 0 ? 1 : 0, 5, w)
        }
        points = values
    }
}
