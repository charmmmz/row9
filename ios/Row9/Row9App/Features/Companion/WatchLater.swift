import Foundation
import Observation

// Jellyfin can return a UUID with separators in a library row and compact hex in
// the plugin. Compare those forms without rewriting the key used by the library.
private func sameItem(_ lhs: String, _ rhs: String) -> Bool {
    if lhs == rhs { return true }
    let id = lhs.replacingOccurrences(of: "-", with: "")
    return id.count == 32 && id.allSatisfy(\.isHexDigit)
        && id.lowercased() == rhs.replacingOccurrences(of: "-", with: "").lowercased()
}

enum WatchMode: String, Decodable, CaseIterable {
    case plugin, local

    var label: String { self == .plugin ? "跨端待播" : "仅在 Row 9" }
    var symbol: String { self == .plugin ? "tv.and.mediabox" : "list.bullet.rectangle" }
    var hint: String {
        self == .plugin ? "支持的播放器刷新后，会在 Jellyfin「继续观看」中显示。" : "只在当前账号的「我的待播」中显示。"
    }
}

struct WatchTarget: Hashable {
    let id: String
    let type: String

    init?(film: CompanionFilm, holdings: FilmHoldings?) {
        self.init(local: holdings?.local ?? film.local, itemID: holdings?.item_id ?? film.item_id,
                  server: holdings?.media_server?.filmText ?? film.media_server?.filmText ?? holdings?.server,
                  type: film.type)
    }

    init?(movie: ForYouItem) {
        self.init(local: movie.local, itemID: movie.itemID, server: movie.mediaServer, type: "MOV")
    }

    private init?(local: Bool?, itemID: String?, server: String?, type: String) {
        guard local == true, let item = itemID?.filmText, server?.lowercased() == "jellyfin",
              ["MOV", "TV"].contains(type) else { return nil }
        id = item
        self.type = type
    }
}

struct WatchEntry: Decodable, Identifiable, Equatable {
    let item_id, entry_id, title, type: String
    let mode: WatchMode
    let series_id, image, tmdbid, year: String?
    let season, episode: Int?
    var id: String { entry_id }
    var libraryID: String { series_id?.filmText ?? item_id }
    var label: String {
        if let season, let episode { return String(format: "S%02d E%02d", season, episode) }
        return type == "TV" ? "剧集" : "电影"
    }
}

struct WatchEpisode: Decodable, Identifiable {
    let item_id, title: String
    let season, episode: Int
    let played, in_progress: Bool
    var id: String { item_id }
    var canAdd: Bool { !played && !in_progress && !item_id.isEmpty }
}

struct WatchSnapshot: Decodable {
    let revision, name, reason: String
    let enabled, available: Bool
    let mode: WatchMode
    let items: [WatchEntry]

    func allows(_ choice: WatchMode) -> Bool {
        enabled && !revision.isEmpty && (choice == .local || available)
    }

    func entries(for target: WatchTarget) -> [WatchEntry] {
        guard enabled else { return [] }
        return items.filter { $0.type == target.type && sameItem($0.libraryID, target.id) }
    }

    func request(_ target: WatchTarget, once: WatchMode? = nil, moving entry: WatchEntry? = nil) -> WatchRequest? {
        let choice = once ?? mode
        guard allows(choice) else { return nil }
        if let entry {
            guard choice == .plugin, entry.mode == .local, entries(for: target).contains(entry) else { return nil }
        }
        return WatchRequest(revision: revision, target: target, mode: choice, moving: entry)
    }
}

struct WatchRequest: Identifiable {
    let revision: String
    let target: WatchTarget
    let mode: WatchMode
    let moving: WatchEntry?
    var id: String { target.id }
    var needsEpisode: Bool { target.type == "TV" && mode == .plugin }
}

// One store per signed-in workspace. A capability loss invalidates in-flight reads and
// writes, even if access is later restored. Never replay writes against a new binding.
@MainActor @Observable
final class WatchLaterStore {
    struct FailedPreference {
        let previous, requested: WatchMode
        let revision: String
    }

    private let api: NastoolAPIClient
    private var generation = 0
    private var granted = false
    private var writing = false
    private(set) var snapshot: WatchSnapshot?
    private(set) var failedPreference: FailedPreference?
    private(set) var error: String?
    private(set) var busy = false

    init(api: NastoolAPIClient) { self.api = api }

    func setAccess(_ allowed: Bool) {
        granted = allowed
        if !allowed {
            generation += 1
            busy = false
            writing = false
            snapshot = nil
            failedPreference = nil
            error = nil
        }
    }

    func reload() async {
        _ = await load()
    }

    private func load(_ body: [String: String]? = nil, preference: WatchMode? = nil) async -> WatchSnapshot? {
        guard granted, !writing, body == nil || !busy else { return nil }
        // A newly presented sheet can replace a cancelled read. Never interrupt a write.
        generation += 1
        writing = body != nil
        busy = true
        let ticket = generation
        defer {
            if generation == ticket {
                busy = false
                writing = false
            }
        }
        do {
            let response: WatchSnapshot = try await api.companion("watch-later", body: body)
            guard ticket == generation else { return nil }
            failedPreference = nil
            snapshot = response
            error = nil
            return response
        } catch {
            guard ticket == generation else { return nil }
            if Task.isCancelled && body == nil { return nil }
            if let preference, let snapshot {
                // Keep just the last confirmed setting. Stale entries must not remain usable.
                failedPreference = FailedPreference(previous: snapshot.mode, requested: preference, revision: snapshot.revision)
            }
            snapshot = nil
            if case NastoolAPIError.serverMessage(let message) = error {
                self.error = message
            } else {
                self.error = "无法确认待播状态，请刷新后重试。"
            }
            return nil
        }
    }

    func save(_ mode: WatchMode, revision: String) async {
        guard let snapshot, snapshot.revision == revision, snapshot.mode != mode, snapshot.allows(mode) else { return }
        _ = await load(["action": "preference", "revision": revision, "mode": mode.rawValue], preference: mode)
    }

    func retryPreference() async {
        // A lost reply may follow a successful save or an account change.
        guard !busy, let change = failedPreference, let fresh = await load(),
              fresh.revision == change.revision, fresh.mode == change.previous else { return }
        await save(change.requested, revision: fresh.revision)
    }

    func valid(_ request: WatchRequest) -> Bool {
        guard let snapshot, snapshot.revision == request.revision else { return false }
        return snapshot.request(request.target, once: request.mode, moving: request.moving) != nil
    }

    func episodes(_ request: WatchRequest) async throws -> [WatchEpisode] {
        struct Episodes: Decodable { let items: [WatchEpisode] }
        guard request.needsEpisode, valid(request) else { throw NastoolAPIError.serverMessage("请重新选择剧集。") }
        let ticket = generation
        let result: Episodes = try await api.companion(
            "watch-later/episodes", query: ["item_id": request.target.id, "revision": request.revision])
        guard ticket == generation, valid(request) else { throw NastoolAPIError.serverMessage("请重新选择剧集。") }
        return result.items
    }

    func add(_ request: WatchRequest, episode: WatchEpisode? = nil) async -> WatchEntry? {
        guard valid(request), request.needsEpisode == (episode != nil),
              episode?.canAdd != false, episode?.item_id != request.target.id else { return nil }
        let item = episode?.item_id ?? request.target.id
        var body = ["action": "add", "revision": request.revision, "mode": request.mode.rawValue, "item_id": item]
        body["move_entry_id"] = request.moving?.entry_id
        guard let response = await load(body) else { return nil }
        let entry = response.entries(for: request.target).first { $0.mode == request.mode && sameItem($0.item_id, item) }
        if entry == nil { error = response.reason.filmText ?? "无法确认待播状态，请刷新后重试。" }
        return entry
    }

    func remove(_ entry: WatchEntry, revision: String) async -> Bool {
        guard let snapshot, snapshot.revision == revision, snapshot.allows(entry.mode),
              snapshot.items.contains(entry), !entry.entry_id.isEmpty else { return false }
        let result = await load(["action": "remove", "revision": revision, "mode": entry.mode.rawValue,
                                 "item_id": entry.item_id, "entry_id": entry.entry_id])
        return result?.items.contains { $0.entry_id == entry.entry_id } == false
    }
}
