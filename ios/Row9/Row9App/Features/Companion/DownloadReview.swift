import SwiftUI

struct DownloadChoice: Identifiable {
    let result: SearchMediaResult
    let torrent: SearchTorrent?
    var id: String { torrent?.id ?? result.id }
    var bytes: Double? { Self.parseBytes(torrent?.size) }

    static func parseBytes(_ value: String?) -> Double? {
        guard let value,
            let match = value.uppercased().wholeMatch(of: /\s*([0-9]+(?:\.[0-9]+)?)\s*([KMGT]?)(?:I?B)?\s*/),
            let amount = Double(match.1), amount > 0, amount.isFinite
        else { return nil }
        let units = ["", "K", "M", "G", "T"]
        guard let power = units.firstIndex(of: String(match.2)) else { return nil }
        return amount * pow(1024, Double(power))
    }
}

struct DownloadLocation: Decodable, Identifiable {
    let path: String
    let free: Int64?
    var id: String { path }
    var space: String {
        free.map { "可用 " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .binary) } ?? "剩余空间未知"
    }
    func fits(_ required: Double?) -> Bool {
        guard let free, let required else { return true }
        return required <= Double(free)
    }
}

#if os(iOS)
struct DownloadReview: View {
    let choice: DownloadChoice
    let client: NastoolAPIClient?
    let submit: (String?) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var locations: [DownloadLocation] = []
    @State private var path: String?
    @State private var failure: String?
    @State private var loading = true
    @State private var submitting = false

    private var selected: DownloadLocation? { locations.first(where: { $0.path == path }) }

    var body: some View {
        NavigationStack {
            Form {
                Section(choice.result.title) {
                    if let torrent = choice.torrent {
                        Text(torrent.torrentName).font(.subheadline).textSelection(.enabled)
                        let formats = FilmFormats.release(resolution: torrent.respix, range: torrent.reseffect, audio: nil)
                        if !formats.isEmpty { FilmListFormats(formats: formats) }
                        Text(filmLine(torrent.restype, torrent.videoEncode, torrent.site, torrent.size)).font(.caption)
                            .foregroundStyle(Cinema.quiet)
                    } else {
                        Text(filmLine(choice.result.year, choice.result.mediaType))
                    }
                    if choice.result.existsInLibrary {
                        Label("已有馆藏，请核对版本。整理时将按服务器规则处理。", systemImage: "books.vertical")
                            .font(.footnote)
                    }
                }
                Section("下载位置") {
                    if loading {
                        CinemaLoading("正在读取保存位置")
                    } else {
                        destination("使用服务器默认设置", detail: nil, value: nil)
                        ForEach(locations) { location in
                            destination(location.path, detail: location.space, value: location.path)
                        }
                    }
                    if selected?.fits(choice.bytes) == false {
                        Text("所选位置空间不足，请更换下载位置。").foregroundStyle(.red)
                    }
                }
                if let failure { Text(failure).foregroundStyle(Cinema.accent) }
                Button {
                    Task { await confirm() }
                } label: {
                    if submitting { CinemaLoading("正在提交下载", iconOnly: true) } else { Label("确认加入下载队列", systemImage: "arrow.down.circle") }
                }.disabled(submitting || loading || selected?.fits(choice.bytes) == false)
            }
            .navigationTitle("核对下载").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(submitting) }
            }
            .interactiveDismissDisabled(submitting)
            .task {
                locations = (try? await refresh()) ?? []
                loading = false
            }
        }
    }

    private func destination(_ title: String, detail: String?, value: String?) -> some View {
        Button {
            path = value
            failure = nil
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(Cinema.ink)
                    if let detail { Text(detail).foregroundStyle(Cinema.quiet).font(.footnote) }
                }
                Spacer()
                Image(systemName: path == value ? "checkmark.circle.fill" : "circle")
            }
        }.disabled(submitting)
    }

    private func refresh() async throws -> [DownloadLocation] {
        struct Response: Decodable { let locations: [DownloadLocation] }
        guard let client else { return [] }
        let result: Response = try await client.companion("locations")
        return result.locations
    }

    private func confirm() async {
        guard !submitting else { return }
        submitting = true
        defer { submitting = false }
        if path != nil {
            do { locations = try await refresh() } catch {
                failure = "暂时无法核对下载目录，请稍后重试。"
                return
            }
            guard let selected else {
                failure = "下载目录已变化，请重新选择。"
                path = nil
                return
            }
            guard selected.fits(choice.bytes) else { return }
        }
        failure = await submit(path)
        if failure == nil { dismiss() }
    }
}
#endif
