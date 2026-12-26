import Observation
import SwiftUI

struct ReviewFile: Identifiable, Decodable, Equatable {
    let id: Int
    let path: String
    let to: String?
    let syncMode: String?
    var filename: String { (path as NSString).lastPathComponent }

    enum CodingKeys: String, CodingKey {
        case id, path, to
        case syncMode = "sync_mode"
    }
}

struct ReviewResponse: Decodable {
    struct Payload: Decodable { let items: [ReviewFile] }
    let code: Int
    let message: String?
    let data: Payload?
}

protocol ReviewAPI: Sendable {
    func fetchPendingFiles(username: String) async throws -> ReviewResponse
}

extension NastoolAPIClient: ReviewAPI {
    func fetchPendingFiles(username: String) async throws -> ReviewResponse {
        struct UserInfo: Decodable { let data: NastoolUser? }
        let info: UserInfo = try await postForm(path: "/api/v1/user/info", fields: ["username": username])
        guard info.data?.permissions.contains("媒体整理") == true else {
            throw NastoolAPIError.authorizationFailure("当前账号没有媒体整理权限")
        }
        return try await postForm(path: "/api/v1/organization/unknown/list")
    }
}

@MainActor @Observable
final class ReviewInbox {
    private let api: any ReviewAPI
    private(set) var files: [ReviewFile] = []
    private(set) var loading = false
    private(set) var error: String?

    private let username: String
    init(api: any ReviewAPI, username: String) {
        self.api = api
        self.username = username
    }

    private var generation = 0

    func load(personal: NastoolAPIClient? = nil) async {
        generation += 1
        let request = generation
        loading = true
        defer { if generation == request { loading = false } }
        do {
            let data: ReviewResponse.Payload
            if let personal {
                data = try await personal.companion("activity/unmatched")
            } else {
                let response = try await api.fetchPendingFiles(username: username)
                guard response.code == 0, let result = response.data else {
                    throw NastoolAPIError.serverMessage(response.message ?? "未能读取待确认记录")
                }
                data = result
            }
            guard !Task.isCancelled, generation == request else { return }
            files = data.items
            error = nil
        } catch {
            if !Task.isCancelled, generation == request {
                self.error = error.localizedDescription
            }
        }
    }
}

#if os(iOS)
struct ReviewFileSheet: View {
    let file: ReviewFile
    let baseURL: URL?
    var embedded = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    SectionHeading(title: "核对文件", eyebrow: "待确认", detail: file.syncMode ?? "")
                    if !embedded { Button("完成") { dismiss() } }
                }
                ForEach([("来源", file.path), ("目标目录", file.to?.nilIfEmpty ?? "由整理规则决定")], id: \.0) { label, path in
                    Text(label).foregroundStyle(Cinema.quiet)
                    Text(path).font(.footnote.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).background(Cinema.wash, in: RoundedRectangle(cornerRadius: 11))
                }
                if let baseURL, let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) {
                    if let url = reviewURL(components) {
                        Link(destination: url) {
                            Label("在网页中核对", systemImage: "arrow.up.right")
                                .padding(14).foregroundStyle(Cinema.paper)
                                .background(Cinema.ink, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                Text("确认前请检查匹配的影片和整理方式。此页不会改动文件。")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
            }.padding(22)
        }
        .background(Cinema.paper)
    }

    private func reviewURL(_ base: URLComponents) -> URL? {
        var components = base
        if !components.path.hasSuffix("/") { components.path += "/" }
        components.queryItems = [URLQueryItem(name: "next", value: "unidentification?focus=\(file.id)")]
        return components.url
    }
}
#endif
