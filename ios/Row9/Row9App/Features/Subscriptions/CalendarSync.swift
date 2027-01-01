import SwiftUI

struct CalendarPreferences: Decodable {
    struct Choice: Decodable, Identifiable {
        let id, title, label: String
        let excluded: Bool
    }

    let active, movies, shows, `public`: Bool
    let domain: String
    let items: [Choice]
    let included: Set<String>
    var path: String?

    func address(base: URL, webcal: Bool) -> URL? {
        guard let path, path.wholeMatch(of: /\/calendar\/[a-f0-9]{32}\.[a-f0-9]{64}\.ics/) != nil,
              let server = domain.isEmpty ? base : URL(string: domain),
              var parts = URLComponents(url: server, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host != nil, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        if parts.path.hasSuffix("/") { parts.path.removeLast() }
        parts.path += path
        if webcal { parts.scheme = "webcal" }
        return parts.url
    }
}

@MainActor @Observable
final class CalendarSync {
    private(set) var settings: CalendarPreferences?
    private(set) var loading = false
    private(set) var saving = false
    private(set) var error: String?
    var feedback: String?
    var presented = false
    private var version = 0

    func open() {
        feedback = nil
        presented = true
    }

    func load(_ api: NastoolAPIClient) async {
        guard !saving else { return }
        version += 1
        let current = version
        loading = true
        error = nil
        defer { if version == current { loading = false } }
        do {
            let next: CalendarPreferences = try await api.companion("following/reminders")
            guard current == version, !Task.isCancelled else { return }
            settings = next
        } catch {
            guard current == version, !Task.isCancelled else { return }
            self.error = error.displayMessage
        }
    }

    @discardableResult
    func change(_ api: NastoolAPIClient, action: String, id: String? = nil, enabled: Bool? = nil,
                webcal: Bool = false) async -> URL? {
        guard !saving else { return nil }
        version += 1
        loading = false
        saving = true
        error = nil
        feedback = nil
        defer { saving = false }
        var body: [String: any Sendable] = ["action": action]
        body["id"] = id
        body["enabled"] = enabled
        do {
            var next: CalendarPreferences = try await api.companion("following/reminders", body: body)
            let url = next.address(base: api.baseURL, webcal: webcal)
            next.path = nil
            settings = next
            if action == "link", url == nil {
                error = "请使用 HTTPS 连接 Row 9，或设置服务器的 HTTPS 外网地址。"
            } else if action == "revoke" {
                feedback = "已撤销链接，保留个人提醒。"
            } else if action == "set", enabled == true, !next.active {
                feedback = "已保存提醒，请在系统日历中订阅一次。"
                presented = true
            }
            return url
        } catch {
            self.error = error.displayMessage
            return nil
        }
    }
}

struct CalendarSyncSheet: View {
    let sync: CalendarSync
    let session: CompanionSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                if let settings = sync.settings {
                    Section {
                        Button { subscribe() } label: { Label("订阅到 Apple 日历", systemImage: "calendar.badge.plus") }
                        Button { copyAddress() } label: { Label("复制链接", systemImage: "doc.on.doc") }
                    } header: {
                        Text("只需订阅一次。以后点「提醒我」即可同步，改档会随系统日历刷新。")
                    } footer: {
                        Text("要在前一天 18:00 收到提醒，请在订阅详细信息中关闭「移除提醒」。持有链接的人可查看日程，请勿分享。")
                    }
                    if sync.saving {
                        CinemaLoading("正在更新个人日历")
                    } else if let feedback = sync.feedback {
                        Text(feedback).font(.subheadline)
                    }
                    Section {
                        if session.can("订阅管理") {
                            scope("已订阅电影的数字发行", "movies", settings.movies)
                            scope("已订阅剧集的每集播出", "shows", settings.shows)
                        }
                        if session.can("探索") { scope("全部公开排期", "public", settings.public) }
                    } header: {
                        Text("自动加入")
                    } footer: {
                        if session.can("订阅管理") {
                            Text("影视订阅由多个账号共享。以上选择只影响你的日历。")
                        }
                    }
                    if !settings.items.isEmpty {
                        Section("个人提醒与例外") {
                            ForEach(settings.items) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title)
                                        Text(item.label + (item.excluded ? " · 已排除" : ""))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(item.excluded ? "恢复" : "移除") {
                                        Task { await sync.change(session.api, action: "remove", id: item.id) }
                                    }.buttonStyle(.borderless).frame(minHeight: 44)
                                        .accessibilityLabel((item.excluded ? "恢复" : "移除") + " · " + item.title + " · " + item.label)
                                }
                            }
                        }
                    }
                    if settings.active {
                        Section {
                            Button("撤销订阅链接", role: .destructive) { confirm = true }
                        }
                    }
                } else if sync.loading {
                    CinemaLoading("正在读取个人日历")
                }
                if let error = sync.error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重新读取") { Task { await sync.load(session.api) } }
                }
            }
            .disabled(sync.saving)
            .tint(Cinema.accent)
            .navigationTitle("同步到日历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(sync.saving) }
            }
            .alert("撤销私人订阅链接？", isPresented: $confirm) {
                Button("撤销链接", role: .destructive) { Task { await sync.change(session.api, action: "revoke") } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("使用此链接的所有设备都将停止更新。已保存的提醒会保留，重新开启后需再次订阅。")
            }
        }
        .interactiveDismissDisabled(sync.saving)
        .task { if !sync.loading { await sync.load(session.api) } }
    }

    private func scope(_ label: String, _ key: String, _ value: Bool) -> some View {
        Toggle(label, isOn: Binding(get: { value }, set: { newValue in
            Task { await sync.change(session.api, action: "scope", id: key, enabled: newValue) }
        }))
    }

    private func subscribe() {
        Task {
            guard let url = await sync.change(session.api, action: "link", webcal: true) else { return }
            openURL(url) { success in
                if !success { sync.feedback = "未能打开日历，请复制链接后手动订阅。" }
            }
        }
    }

    private func copyAddress() {
        Task {
            guard let url = await sync.change(session.api, action: "link") else { return }
            UIPasteboard.general.setItems([["public.utf8-plain-text": url.absoluteString]],
                                          options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(300)])
            sync.feedback = "已复制私人订阅链接，5 分钟后从剪贴板移除。"
        }
    }
}
