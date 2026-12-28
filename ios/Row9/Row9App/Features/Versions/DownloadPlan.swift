import Foundation
import Observation

struct DownloadReceipt: Decodable {
    struct Options: Decodable {
        let setting, disk, method: String
        let rename: Bool
        let episodePack: Bool?

        var methodTitle: String { DownloadPreview.methodTitle(method, episodePack: episodePack) }
    }
    let id, revision: Int
    let state, client: String
    let live: InboxItem.Live?
    let options: Options

    var monitoring: Bool { ["submitted", "running", "queued", "paused", "awaiting"].contains(state) }
    var control: String? {
        switch state {
        case "queued", "running": "pause"
        case "paused", "awaiting": "resume"
        default: nil
        }
    }
}

struct DownloadPreview: Decodable {
    struct Profile: Decodable, Identifiable {
        let id, label: String
    }
    struct Disk: Decodable, Identifiable {
        let id, label: String
        let free, used, total: Int64?

        // A volume may reserve space. Free and used need not add up to its capacity.
        var usage: (used: Int64, total: Int64, fraction: Double)? {
            guard let used, let total, total > 0, (0...total).contains(used) else { return nil }
            return (used, total, Double(used) / Double(total))
        }
    }
    let reference: String
    let task: DownloadReceipt?
    let title, episode, backdrop: String?
    private let year: FilmString?
    var released: String? { year?.value }
    let size: Int64
    let profiles: [Profile]?
    let disks: [Disk]?
    let setting, disk, method, ticket, issue, download, destination, suffix, conflict, linkUnavailable: String?
    let canOrganize, paused, rename: Bool?
    let episodePack: Bool?
    let libraryRoot: String?

    static func methodTitle(_ method: String?, episodePack: Bool?) -> String {
        guard method == "link" else { return "仅下载" }
        return episodePack == true ? "逐集硬链接到片库" : "硬链接到片库"
    }

    var methodTitle: String { Self.methodTitle(method, episodePack: episodePack) }
    var linksEpisodes: Bool { method == "link" && episodePack == true }

    var volume: Disk? { disks?.first { $0.id == disk } }
    var remaining: Int64? { volume?.free.map { $0 - size } }
    var downloader: String? { profiles?.first { $0.id == setting }?.label }
    var permitted: Bool {
        task == nil && ticket?.filmText != nil && issue?.filmText == nil && size > 0
            && remaining.map { $0 >= 0 } == true && downloader != nil && rename != nil
            && (method == "save" || (method == "link" && canOrganize == true))
    }

    func options(changing key: String? = nil, to value: (any Sendable)? = nil) -> [String: any Sendable] {
        var fields: [String: any Sendable] = [:]
        fields["setting"] = setting
        fields["method"] = method
        if key != "setting" { fields["disk"] = disk }
        fields["rename"] = key == nil ? rename : false
        if let key { fields[key] = value }
        return fields
    }
}

struct ReceiptResponse: Decodable { let task: DownloadReceipt? }

@Observable @MainActor
final class DownloadPlan {
    enum Step { case preview, pending, task }
    enum Operation { case review, submit, verify, control }
    let session: CompanionSession
    let searchID: String
    let option: ReleaseOption
    private(set) var preview: DownloadPreview?
    private(set) var receipt: DownloadReceipt?
    private(set) var uncertain = false
    private(set) var operation: Operation?
    var busy: Bool { operation != nil }
    private(set) var error: String?
    private var refreshing = false
    private var generation = 0

    init(session: CompanionSession, searchID: String, option: ReleaseOption) {
        self.session = session
        self.searchID = searchID
        self.option = option
    }

    var step: Step { uncertain ? .pending : receipt == nil ? .preview : .task }
    var canSubmit: Bool { !busy && step == .preview && preview?.permitted == true && error == nil }
    private var identity: [String: any Sendable] { ["search": searchID, "id": option.id] }

    func review(changing key: String? = nil, to value: (any Sendable)? = nil) async {
        guard step == .preview, !busy else { return }
        guard session.can("下载管理") else {
            error = "没有下载权限"
            return
        }
        operation = .review
        defer { operation = nil }
        error = nil
        let fields = identity.merging(preview?.options(changing: key, to: value) ?? [:]) { first, _ in first }
        do {
            let next: DownloadPreview = try await session.api.companion("downloads/confirm/preview", body: fields)
            try Task.checkCancellation()
            preview = next
            if let task = next.task { accept(task) }
        } catch {
            preview = nil
            self.error = error.localizedDescription
        }
    }

    func submit() async {
        guard canSubmit, let preview, let ticket = preview.ticket else { return }
        operation = .submit
        defer { operation = nil }
        var fields = identity.merging(preview.options()) { first, _ in first }
        fields["ticket"] = ticket
        do {
            let reply: ReceiptResponse = try await session.api.companion("downloads/confirm/submit", body: fields)
            guard let task = reply.task else {
                uncertain = true
                return
            }
            accept(task)
        } catch let failure as NastoolAPIError {
            switch failure {
            case .serverMessage, .authorizationFailure:
                self.preview = nil
                error = failure.localizedDescription
            default: uncertain = true
            }
        } catch {
            // The downloader may already have accepted this order. Never replay the POST.
            uncertain = true
        }
    }

    private func accept(_ task: DownloadReceipt) {
        if let current = receipt, current.id != task.id || task.revision < current.revision { return }
        let changed = receipt?.revision != task.revision
        receipt = task
        uncertain = task.state == "manual"
        error = nil
        if changed { Task { await session.syncBadge() } }
    }

    func verify(quiet: Bool = false) async {
        guard !busy, let reference = preview?.reference else { return }
        // A manual check can show progress for the monitor's in-flight request.
        if !quiet { operation = .verify }
        guard !refreshing else { return }
        refreshing = true
        let current = generation
        defer {
            refreshing = false
            if operation == .verify { operation = nil }
        }
        do {
            let reply: ReceiptResponse = try await session.api.companion(
                "downloads/confirm/status", body: ["reference": reference])
            guard current == generation, !Task.isCancelled else { return }
            if let task = reply.task {
                accept(task)
            } else {
                uncertain = true
                error = "暂未找到提交记录，请稍后再次核对。"
            }
        } catch {
            if generation == current && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func control() async {
        guard !busy, let receipt, let op = receipt.control, step == .task else { return }
        generation += 1
        operation = .control
        do {
            let _: CompanionReply = try await session.api.companion(
                "activity/action",
                body: [
                    "operation": op, "id": receipt.id, "revision": receipt.revision,
                ])
            operation = nil
            await verify()
        } catch {
            operation = nil
            self.error = error.localizedDescription
        }
    }

    func monitor() async {
        while !Task.isCancelled && step == .task && receipt?.monitoring == true {
            do { try await Task.sleep(for: .seconds(4.5)) } catch { return }
            await verify(quiet: true)
        }
    }
}

func diskSpace(_ bytes: Int64) -> String {
    let value = Double(bytes)
    if value >= 1_099_511_627_776 { return String(format: "%.2f TB", value / 1_099_511_627_776) }
    if value >= 1_073_741_824 { return String(format: "%.1f GB", value / 1_073_741_824) }
    return String(format: "%.0f MB", (value / 1_048_576).rounded(.up))
}
