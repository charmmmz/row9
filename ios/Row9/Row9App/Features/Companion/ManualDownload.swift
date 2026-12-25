import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class ManualDownloadStore {
    struct Choices: Decodable {
        let profiles: [DownloadPreview.Profile]
        let setting: String
        let disks: [DownloadPreview.Disk]
    }
    struct Review: Decodable {
        let title, ticket, client, disk: String
        let size: Int64?
        let paused: Bool
    }
    private struct Result: Decodable {
        let client: String
        let submitted: Bool
    }
    struct Torrent: Sendable {
        let name, base64: String

        static func read(_ url: URL) async throws -> Self {
            let invalid = NastoolAPIError.serverMessage("请选择不超过 3 MB 的 .torrent 文件")
            guard url.pathExtension.lowercased() == "torrent" else { throw invalid }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let limit = 3 * 1024 * 1024
            guard let data = try file.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
                throw invalid
            }
            return Self(name: url.lastPathComponent, base64: data.base64EncodedString())
        }
    }

    var magnet = ""
    var torrent: Torrent?
    var category = "MOV"
    var setting = ""
    var disk = ""
    var paused = false
    var error: String?
    private(set) var choices: Choices?
    private(set) var review: Review?
    private(set) var busy: String?
    private var confirmedFields: [String: any Sendable]?
    private var generation = 0

    var volume: DownloadPreview.Disk? { choices?.disks.first { $0.id == disk } }
    private var link: String { magnet.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool {
        guard busy == nil, choices?.setting == setting, let free = volume?.free, free >= 0 else { return false }
        guard torrent == nil else { return true }
        return link.hasPrefix("magnet:?") && link.count <= 8192
    }

    func load(_ session: CompanionSession) async {
        guard session.sharedDownloads else { return }
        generation += 1
        let version = generation
        let selected = setting
        let kind = category
        error = nil
        busy = "正在读取下载设置"
        defer { if version == generation { busy = nil } }
        var fields = ["category": kind]
        if !selected.isEmpty { fields["setting"] = selected }
        do {
            let options: Choices = try await session.api.companion("downloads/manager/choices", body: fields)
            guard version == generation, !Task.isCancelled, category == kind, setting == selected else { return }
            choices = options
            setting = options.setting
            if volume?.free == nil {
                disk = options.disks.first { $0.free != nil }?.id ?? options.disks.first?.id ?? ""
            }
        } catch {
            guard version == generation, !Task.isCancelled else { return }
            choices = nil
            self.error = error.displayMessage
        }
    }

    func selectFile(_ url: URL) async {
        guard busy == nil else { return }
        busy = "正在读取种子文件"
        error = nil
        defer { busy = nil }
        do { torrent = try await Torrent.read(url) }
        catch { self.error = "无法读取种子，请选择不超过 3 MB 的 .torrent 文件" }
    }

    func preview(_ session: CompanionSession) async {
        guard session.sharedDownloads, valid, review == nil else { return }
        busy = "正在核对任务"
        error = nil
        defer { busy = nil }
        var fields: [String: any Sendable] = ["setting": setting, "category": category, "paused": paused, "disk": disk]
        if let torrent { fields["torrent"] = torrent.base64 }
        else { fields["magnet"] = link }
        do {
            let result: Review = try await session.api.companion("downloads/manager/review-add", body: fields)
            guard !Task.isCancelled else { return }
            fields["ticket"] = result.ticket
            confirmedFields = fields
            review = result
        } catch { self.error = error.displayMessage }
    }

    func edit() {
        review = nil
        confirmedFields = nil
        error = nil
    }

    func submit(_ session: CompanionSession) async -> String? {
        guard session.sharedDownloads, busy == nil, let fields = confirmedFields else { return nil }
        confirmedFields = nil
        busy = "正在添加任务"
        defer { busy = nil }
        do {
            let result: Result = try await session.api.companion("downloads/manager/add", body: fields)
            guard result.submitted else { throw NastoolAPIError.serverMessage("下载器未确认操作") }
            session.changed()
            return result.client
        } catch {
            review = nil
            self.error = error.displayMessage + " 请先核对下载队列。"
            return nil
        }
    }
}

struct ManualDownload: View {
    let session: CompanionSession
    let added: (String) -> Void
    @State private var store = ManualDownloadStore()
    @State private var importing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let review = store.review {
                    confirmation(review)
                } else {
                    source
                    options
                }
                if let message = store.busy {
                    CinemaLoading(message)
                } else if let error = store.error {
                    Section {
                        Text(error).foregroundStyle(Cinema.accent)
                        if store.choices == nil {
                            Button("重试") {
                                store.setting = ""
                                Task { await store.load(session) }
                            }
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(store.review == nil ? "添加下载任务" : "确认添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.review == nil ? "取消" : "返回") {
                        if store.review == nil { dismiss() } else { store.edit() }
                    }.disabled(store.review != nil && store.busy != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.review == nil {
                        Button("预览") { Task { await store.preview(session) } }.disabled(!store.valid)
                    } else {
                        Button("确认添加") {
                            Task { if let client = await store.submit(session) { added(client) } }
                        }.disabled(store.busy != nil)
                    }
                }
            }
        }
        .tint(Cinema.accent)
        .interactiveDismissDisabled(store.review != nil && store.busy != nil)
        .task { await store.load(session) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "torrent") ?? .data]) { result in
            switch result {
            case .success(let url): Task { await store.selectFile(url) }
            case .failure: store.error = "无法打开种子文件"
            }
        }
    }

    private var source: some View {
        @Bindable var store = store
        return Section {
            if let torrent = store.torrent {
                Label(torrent.name, systemImage: "doc")
                Button("移除文件", role: .destructive) { store.torrent = nil }
            } else {
                TextField("粘贴磁力链接", text: $store.magnet, axis: .vertical)
                    .lineLimit(2...4).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
                Button("选择种子文件", systemImage: "doc.badge.plus") { importing = true }
            }
        } header: {
            Text("下载来源")
        } footer: {
            Text("支持 magnet:? 链接或不超过 3 MB 的 v1 种子文件。仅下载到所选目录。")
        }.disabled(store.busy != nil)
    }

    @ViewBuilder private var options: some View {
        @Bindable var store = store
        if let choices = store.choices {
            Section("下载设置") {
                Picker("类型", selection: $store.category) {
                    Text("电影").tag("MOV")
                    Text("剧集").tag("TV")
                }.onChange(of: store.category) { Task { await store.load(session) } }
                Picker("下载器", selection: $store.setting) {
                    ForEach(choices.profiles) { Text($0.label).tag($0.id) }
                }.onChange(of: store.setting) {
                    if store.setting != store.choices?.setting { Task { await store.load(session) } }
                }
                if choices.disks.isEmpty {
                    Text("当前设置没有可用的下载盘").foregroundStyle(Cinema.quiet)
                } else {
                    Picker("下载盘", selection: $store.disk) {
                        ForEach(choices.disks) { Text($0.label).tag($0.id) }
                    }
                    if let disk = store.volume {
                        DownloadDiskUsage(disk: disk)
                        Text(disk.free.map { "当前可用 " + diskSpace($0) } ?? "无法核对空间，请换盘")
                            .font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                }
                Toggle("添加后暂停", isOn: $store.paused)
            }.disabled(store.busy != nil)
        }
    }

    private func confirmation(_ preview: ManualDownloadStore.Review) -> some View {
        Section {
            Text(preview.title).font(.headline)
            LabeledContent("类型", value: store.category == "TV" ? "剧集" : "电影")
            LabeledContent("下载器", value: preview.client)
            LabeledContent("下载盘", value: preview.disk)
            LabeledContent("添加后", value: preview.paused ? "暂停" : "开始下载")
            LabeledContent("本次", value: preview.size.map(diskSpace) ?? "等待元数据")
            if let disk = store.volume, let free = disk.free {
                DownloadDiskUsage(disk: disk)
                LabeledContent("当前可用", value: diskSpace(free))
                if let size = preview.size, size <= free {
                    LabeledContent("下载后预计可用", value: diskSpace(free - size))
                }
            }
        } footer: {
            Text("仅下载，文件保留在下载目录。")
        }
    }
}
