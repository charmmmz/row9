import Foundation
import Observation

enum InboxSection: String, CaseIterable {
    case recent = "最近", downloads = "下载", issues = "待处理"

    static func available(downloads: Bool) -> [Self] {
        downloads ? allCases : [.recent, .issues]
    }
}

enum RecentFilter: String, CaseIterable {
    case all, unread, active, watchable
    #if os(iOS)
    case watched
    #endif

    var title: String {
        switch self {
        case .all: "全部记录"
        case .unread: "仅看未读"
        case .active: "进行中"
        case .watchable: "可观看"
        #if os(iOS)
        case .watched: "已看完"
        #endif
        }
    }
}

enum InboxEntry: Identifiable {
    enum ID: Hashable {
        case record(Int), transfer(String), file(Int)
    }
    case record(InboxItem), transfer(QueueTransfer), file(ReviewFile)

    var id: ID {
        switch self {
        case .record(let item): .record(item.id)
        case .transfer(let task): .transfer(task.id)
        case .file(let file): .file(file.id)
        }
    }
}

enum TransferControl: String {
    case top = "priority-top", up = "priority-up", down = "priority-down", bottom = "priority-bottom"
    case force = "force-start", cancelForce = "cancel-force", startNow = "start-now"

    var label: (title: String, icon: String) {
        switch self {
        case .top: ("移到队首", "arrow.up.to.line")
        case .up: ("上移一位", "arrow.up")
        case .down: ("下移一位", "arrow.down")
        case .bottom: ("移到队尾", "arrow.down.to.line")
        case .force: ("强制开始", "bolt.fill")
        case .cancelForce: ("取消强制开始", "bolt.slash")
        case .startNow: ("立即开始（跳过排队）", "bolt.fill")
        }
    }
}

struct QueueFilter {
    enum Sort: String, CaseIterable {
        case original = "默认", position = "队列位置", progress = "下载进度", speed = "下载速度"
        case size = "任务大小", added = "添加时间"

        func value(_ row: QueueTransfer) -> Double? {
            switch self {
            case .original: nil
            case .position: row.info?.queuePosition.flatMap { $0 > 0 ? Double($0) : nil }
            case .progress: row.progress
            case .speed: row.info?.down.flatMap { $0 >= 0 ? Double($0) : nil }
            case .size: row.info?.size.flatMap { $0 > 0 ? Double($0) : nil }
            case .added: row.info?.added.flatMap { $0 > 0 ? Double($0) : nil }
            }
        }
    }

    var state = ""
    private(set) var sort = Sort.original
    private(set) var ascending = false

    var orderTitle: String? {
        sort == .original ? nil : sort.rawValue + (ascending ? "升序" : "降序")
    }

    mutating func order(by key: Sort) {
        ascending = key != .original && (sort == key ? !ascending : key == .position)
        sort = key
    }

    func apply(_ rows: [QueueTransfer], term: String, filmKeys: Set<String> = []) -> [QueueTransfer] {
        let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = rows.filter { (state.isEmpty || $0.stateText == state) && $0.matches(word, filmKeys: filmKeys) }
        guard sort != .original else { return matches }
        // Keep the downloader's order on ties. Missing values sort last in both directions.
        return matches.sorted { a, b in
            guard let left = sort.value(a) else { return false }
            guard let right = sort.value(b) else { return true }
            return ascending ? left < right : left > right
        }
    }
}

struct QueueTransfer: Decodable, Identifiable {
    struct Details: Decodable {
        let client, identity, episode, backdrop, resolution, failure, trackingID: String?
        let activity, eta, queuePosition: Int?
        let size, down, added, up, uploaded: Int64?
        let ratio: Double?
        let stage, date: String?
        let noprogress, retry, nomenu, issue, forced, complete: Bool?
        let controls: [String]?
        let site: String?
        let specs: ServerSpecs?
    }

    let task: DownloadTask
    let info: Details?
    private let hasProgress: Bool
    init(from decoder: Decoder) throws {
        task = try DownloadTask(from: decoder)
        info = try Details(from: decoder)
        let fields = try decoder.container(keyedBy: DownloadTask.CodingKeys.self)
        hasProgress = try fields.contains(.progress) && !fields.decodeNil(forKey: .progress)
    }
    init(legacy: DownloadTask) {
        task = legacy
        info = nil
        hasProgress = true
    }

    // A re-added torrent may have the same hash but is a different transfer.
    var id: String { info?.identity ?? task.id }
    var trackingID: String { info?.trackingID ?? task.id }
    var title: String { filmLine(task.displayTitle, info?.episode) }
    var releaseName: String? {
        guard let name = task.name?.filmText, name != task.title, name != task.id else { return nil }
        return name
    }

    func advertisedFormats(record: InboxItem?) -> FilmFormats {
        // A task may also have an imported version. Only use the release's own claims here.
        let specs = info?.specs?.basis == "release" ? info?.specs : nil
        let audio = specs?.audio?.filmText ?? task.audioCodec?.filmText
        return .release(
            resolution: specs?.res?.filmText ?? info?.resolution?.filmText ?? task.resolutionText ?? record?.resolution,
            range: specs?.hdr?.filmText ?? task.effectText?.filmText ?? record?.effect,
            audio: audio?.contains("/") == true ? nil : audio)
    }

    var queueLabel: String {
        let name = info?.client == "Qbittorrent" ? "qBittorrent" : info?.client
        return filmLine(name, info?.queuePosition.map { "第 \($0) 位" })
    }
    var detailStatus: String {
        info?.forced == true && task.state == "Downloading" ? "强制下载中" : stateText
    }
    var downloadSpeed: String? {
        guard !paused, !failed else { return nil }
        if info == nil { return task.speedText.filmText }
        guard task.state == "Downloading", let down = info?.down, down >= 0 else { return nil }
        return Self.speed(down)
    }
    var failed: Bool { task.state == "Error" }
    var seeding: Bool { info?.complete == true }
    var paused: Bool { !task.isDownloading }
    var manageable: Bool { info == nil || (info?.nomenu != true && info?.identity?.filmText != nil) }
    var controls: [TransferControl] {
        guard manageable, !failed, task.state != "Checking", info?.complete != true else { return [] }
        return info?.controls?.compactMap(TransferControl.init(rawValue:)) ?? []
    }
    var queueStatus: String {
        filmLine(info?.forced == true ? "强制开始" : nil, info?.queuePosition.map { "队列第 \($0) 位" })
    }
    var progress: Double? {
        guard hasProgress, info?.noprogress != true, task.progress.isFinite, task.progress >= 0 else { return nil }
        return min(100, task.progress)
    }
    var action: String? {
        guard manageable, task.state != "Checking" else { return nil }
        if failed { return info?.retry == true ? "retry" : nil }
        return paused ? "resume" : "pause"
    }
    var actionTitle: String {
        if failed { return "重试" }
        if seeding { return paused ? "继续做种" : "暂停做种" }
        return paused ? "继续下载" : "暂停下载"
    }
    @MainActor
    func canToggleInFilm(session: CompanionSession, queue: ActivityQueue) -> Bool {
        session.activityTools && session.can("下载管理") && session.can("资源搜索") &&
            !queue.readOnly && info?.client?.filmText != nil && info?.complete != true &&
            (action == "pause" || action == "resume")
    }
    var stateText: String {
        if paused { return "已暂停" }
        switch task.state {
        case "Error": return seeding ? "做种异常" : "下载异常"
        case "Seeding": return "做种中"
        case "Checking": return "正在校验"
        case "Queued": return "排队中"
        case "Metadata": return "正在获取元数据"
        default: return "下载中"
        }
    }
    static func bytes(_ n: Int64) -> String {
        n == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
    static func speed(_ n: Int64) -> String { bytes(n) + "/s" }
    var amount: String? {
        guard let size = info?.size, size > 0 else { return nil }
        if seeding { return Self.bytes(size) }
        guard let progress else { return Self.bytes(size) }
        let done = progress >= 100 ? size : Int64(Double(size) * (progress / 100))
        return "\(Self.bytes(done)) / \(Self.bytes(size))"
    }
    var remaining: String? {
        guard task.state == "Downloading", let seconds = info?.eta, (1..<8_640_000).contains(seconds) else { return nil }
        if seconds < 60 { return "不足 1 分钟" }
        let mins = (seconds + 59) / 60
        if mins < 60 { return "\(mins) 分钟" }
        return "\(mins / 60) 小时" + (mins % 60 == 0 ? "" : " \(mins % 60) 分")
    }
    var summary: String {
        if seeding {
            return filmLine(stateText, uploadSpeed, info?.ratio.map { "分享率 \($0)" })
        }
        if paused { return filmLine(stateText, amount) }
        if failed { return info?.failure?.filmText ?? stateText }
        if info == nil { return task.speedText.filmText ?? stateText }
        guard task.state == "Downloading", let speed = info?.down else { return stateText }
        return filmLine(Self.speed(speed), remaining.map { "剩余 " + $0 })
    }
    var uploadSpeed: String? {
        guard seeding, task.state == "Seeding", let up = info?.up, up >= 0 else { return nil }
        return "↑ " + Self.speed(up)
    }
    func matches(_ text: String, filmKeys: Set<String> = []) -> Bool {
        if text.isEmpty || filmLine(title, task.name, task.year, info?.resolution, stateText, info?.client, info?.site)
            .localizedCaseInsensitiveContains(text) { return true }
        guard let kind = task.mediaType, let id = task.tmdbID else { return false }
        return filmKeys.contains(kind + ":" + id)
    }
    var liveTask: DownloadTask {
        guard let info else { return task }
        let safeTitle = task.title?.filmText.map { filmLine($0, info.episode) }
        let specs = info.specs?.basis == "release" ? info.specs : nil
        return DownloadTask(id: trackingID, name: task.name, title: safeTitle, speedText: summary,
                            state: task.state, progress: progress ?? 0, imagePath: task.imagePath,
                            tmdbID: task.tmdbID, mediaType: task.mediaType, year: task.year,
                            resolutionText: specs?.res?.filmText ?? info.resolution ?? task.resolutionText,
                            effectText: specs?.hdr?.filmText ?? task.effectText,
                            audioCodec: specs?.audio?.filmText ?? task.audioCodec)
    }

    #if os(iOS)
    @MainActor func ticket(api: NastoolAPIClient, readOnly: Bool) -> DownloadTicket {
        let snapshot = liveTask
        let controllable = !readOnly && manageable && ["pause", "resume"].contains(action ?? "")
        return DownloadTicket(
            taskID: info?.activity, scope: api.notificationScope(deviceID: MobilePushRegistrar.stableDeviceID()),
            identity: info?.identity, client: info?.client,
            title: String((task.title?.filmText ?? "").prefix(90)),
            subtitle: info?.episode?.filmText ?? task.year ?? "", resolution: snapshot.resolutionText,
            range: snapshot.effectText, audio: snapshot.audioCodec?.contains("/") == true ? nil : snapshot.audioCodec,
            readOnly: !controllable)
    }
    #endif
}

@MainActor @Observable
final class ActivityQueue {
    struct Client: Decodable, Identifiable { let id, label: String }
    struct Snapshot: Decodable {
        let items: [QueueTransfer]
        let client: String?
        let clients: [Client]?
        let readOnly, more: Bool?

        enum CodingKeys: String, CodingKey {
            case items, client, clients, more
            case readOnly = "read_only"
        }
    }
    struct Receipt: Decodable { let ticket: String }

    private(set) var entries: [QueueTransfer] = []
    private(set) var clients: [Client] = []
    private(set) var client = ""
    private(set) var readOnly = false
    private(set) var loaded = false
    private(set) var fetching = false
    private(set) var pending: [String: String] = [:]
    var busy: Dictionary<String, String>.Keys { pending.keys }
    private(set) var error: String?
    private(set) var operationErrors: [String: String] = [:]
    private var generation = 0

    let seeding: Bool
    private(set) var page = 1
    private(set) var more = false

    init(client: String = "", seeding: Bool = false) {
        self.client = client
        self.seeding = seeding
    }

    var totalSpeed: Int64 {
        entries.reduce(0) { $0 + ($1.task.state == "Downloading" ? max(0, $1.info?.down ?? 0) : 0) }
    }
    var extraIssues: [QueueTransfer] { entries.filter { $0.failed && $0.info?.issue != true } }

    func clear() {
        generation += 1
        page = 1
        more = false
        entries = []
        client = ""
        clients = []
        readOnly = false
        loaded = false
        fetching = false
        error = nil
        operationErrors.removeAll()
    }

    func selectClient(_ id: String, session: CompanionSession) async {
        guard id != client, clients.contains(where: { $0.id == id }), busy.isEmpty else { return }
        page = 1
        more = false
        client = id
        readOnly = false
        entries = []
        operationErrors.removeAll()
        loaded = false
        error = nil
        await refresh(session)
    }

    func refresh(_ session: CompanionSession, page requested: Int? = nil) async {
        guard session.can("下载管理"), !seeding || session.sharedDownloads else { clear(); return }
        generation += 1
        let version = generation
        fetching = true
        defer { if version == generation { fetching = false } }
        do {
            let rows: [QueueTransfer]
            if session.activityTools {
                var query = client.isEmpty ? [:] : ["client": client]
                let target = max(1, requested ?? page)
                if seeding {
                    query["view"] = "seed"
                    query["page"] = String(target)
                }
                let result: Snapshot = try await session.api.companion("downloads/manager", query: query)
                guard !Task.isCancelled, generation == version, session.can("下载管理") else { return }
                page = target
                more = result.more == true
                clients = result.clients ?? []
                client = result.client ?? ""
                readOnly = result.readOnly == true
                rows = result.items.filter { $0.seeding == seeding }
            } else {
                clients = []
                client = ""
                readOnly = false
                let response = try await session.api.fetchDownloading()
                guard response.code == 0, response.success != false else {
                    throw NastoolAPIError.serverMessage(response.message ?? response.msg ?? "暂时无法读取队列")
                }
                rows = response.result.map(QueueTransfer.init(legacy:))
            }
            guard !Task.isCancelled, generation == version, session.can("下载管理") else { return }
            var seen = Set<String>()
            entries = rows.filter { seen.insert($0.id).inserted }
            operationErrors = operationErrors.filter { seen.contains($0.key) }
            loaded = true
            error = nil
        } catch {
            guard !Task.isCancelled, generation == version else { return }
            self.error = error.localizedDescription
        }
    }

    private func fields(_ job: QueueTransfer) throws -> [String: any Sendable] {
        guard let client = job.info?.client, let identity = job.info?.identity else {
            throw NastoolAPIError.serverMessage("任务已变化，请刷新队列")
        }
        return ["id": job.task.id, "client": client, "identity": identity]
    }

    func removalTicket(_ job: QueueTransfer, session: CompanionSession) async throws -> String {
        guard session.can("下载管理"), session.activityTools, !readOnly, job.manageable else {
            throw NastoolAPIError.serverMessage("当前无法移除任务")
        }
        var body = try fields(job)
        body["erase"] = false
        let receipt: Receipt = try await session.api.companion("downloads/manager/review-remove", body: body)
        return receipt.ticket
    }

    @discardableResult
    func perform(_ job: QueueTransfer, session: CompanionSession,
                 ticket: String? = nil, control: TransferControl? = nil) async -> Bool {
        guard session.can("下载管理"), !readOnly, let current = entries.first(where: { $0.id == job.id }),
              current.manageable, !busy.contains(job.id) else { return false }
        let operation: String
        if let control {
            guard ticket == nil, session.activityTools, error == nil,
                  job.controls.contains(control), current.controls.contains(control) else { return false }
            operation = control.rawValue
        } else if ticket != nil {
            operation = "remove"
        } else {
            guard let action = job.action, current.action == action else { return false }
            operation = action
        }
        pending[job.id] = operation
        operationErrors[job.id] = nil
        defer { pending[job.id] = nil }
        do {
            if session.activityTools {
                var body = try fields(current)
                if let ticket { body["ticket"] = ticket; body["erase"] = false }
                let response: CompanionReply = try await session.api.companion("downloads/manager/" + operation, body: body)
                guard response.submitted == true else { throw NastoolAPIError.serverMessage("下载器未确认操作") }
            } else {
                guard job.info == nil, ["pause", "resume"].contains(operation) else { return false }
                let response = try await (operation == "pause"
                    ? session.api.stopDownload(id: job.task.id) : session.api.startDownload(id: job.task.id))
                guard response.isSuccess else {
                    throw NastoolAPIError.serverMessage(response.message ?? response.msg ?? "下载器未确认操作")
                }
            }
            await refresh(session)
            session.changed()
            return true
        } catch {
            if !Task.isCancelled { operationErrors[job.id] = error.localizedDescription }
            return false
        }
    }
}
