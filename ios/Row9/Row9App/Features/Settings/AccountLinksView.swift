import SwiftUI

struct AccountLinks: Decodable, Sendable {
    struct Choice: Decodable, Sendable, Identifiable {
        let id, name: String
    }

    struct Media: Decodable, Sendable {
        let server, name, revision: String
        let enabled, bound: Bool
        let current: String?
        let choices: [Choice]?

        var title: String { server == "jellyfin" ? "Jellyfin" : "Emby" }
        var value: String { name.isEmpty ? (bound ? "账号不可用" : "未绑定") : name }

        func assignment(_ id: String) -> [String: any Sendable]? {
            guard let choices, let current, current != id, id.isEmpty || choices.contains(where: { $0.id == id })
            else { return nil }
            return ["action": "assign", "confirm": true, "revision": revision, "mediaUser": id]
        }
    }

    struct Trakt: Decodable, Sendable {
        let configured, connected, partial: Bool
        var value: String {
            if connected { return "已授权" }
            if partial { return "需重新授权" }
            return configured ? "未授权" : "未配置"
        }
    }

    struct Wish: Decodable, Sendable {
        let configured, enabled: Bool
        var value: String { configured ? (enabled ? "已开启" : "已关闭") : "未配置" }
    }

    struct Service: Decodable, Sendable {
        let configured: Bool
        let version: String
        let active: Bool?

        func replacement(for provider: Provider, value: String) -> [String: any Sendable]? {
            let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.count <= 4096, !key.contains(where: \.isWhitespace), !version.isEmpty else { return nil }
            return ["action": "credential", "confirm": true, "service": provider.rawValue, "version": version, "value": key]
        }
    }

    enum Provider: String, CaseIterable {
        case mdblist, tmdb, assrt

        var title: String {
            switch self {
            case .mdblist: "MDBList"
            case .tmdb: "TMDB"
            case .assrt: "Assrt"
            }
        }
        var detail: String {
            switch self {
            case .mdblist: "多平台评分"
            case .tmdb: "影视资料与海报"
            case .assrt: "中文字幕搜索"
            }
        }
        var help: String {
            switch self {
            case .mdblist: "在影片详情中显示 IMDb、烂番茄等平台的评分。"
            case .tmdb: "用于搜索影片、匹配片库和获取海报。更换后部分服务需重启才能生效。"
            case .assrt: "用于搜索和下载中文字幕。"
            }
        }
        var url: URL? {
            switch self {
            case .mdblist: URL(string: "https://mdblist.com/preferences/#api")
            case .tmdb: URL(string: "https://www.themoviedb.org/settings/api")
            case .assrt: URL(string: "https://assrt.net/usercp.php")
            }
        }
    }

    let media: Media?
    var trakt: Trakt?
    let wish: Wish?
    var services: [String: Service]?
}

struct AccountLinksView: View {
    let session: CompanionSession
    let canManageWishes: Bool
    let refreshStatus: () async -> Void
    @Environment(SessionStore.self) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var links: AccountLinks?
    @State private var busy = false
    @State private var error: String?
    @State private var warning: String?
    @State private var sheet: Sheet?
    @State private var confirmDisconnect = false
    @State private var userCode: String?
    @State private var doubanStatus = ""
    @State private var refreshOnDismiss = false

    private enum Sheet: Hashable, Identifiable {
        case media, douban, trakt, wish, service(AccountLinks.Provider)
        var id: Self { self }
    }

    private struct Reply: Decodable {
        let saved: Bool?
        let warning, userCode: String?
        let trakt: AccountLinks.Trakt?
        let services: [String: AccountLinks.Service]?
    }

    private var canConnect: Bool { links?.media?.bound == true && links?.media?.enabled == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let links {
                if links.media != nil || session.personalDouban {
                    DetailSection("个人账号") {
                        VStack(spacing: 0) {
                            if let media = links.media {
                                row("media", media.server, media.title,
                                    media.bound && !media.enabled ? "观看历史已关闭" : "观看记录与续播", media.value) {
                                    sheet = .media
                                }
                            }
                            if session.personalDouban {
                                row("douban", "douban", "豆瓣", "我的想看与评分", canConnect ? doubanStatus : "未连接") {
                                    sheet = .douban
                                    refreshOnDismiss = true
                                }
                            }
                        }
                    }
                }
                if let trakt = links.trakt {
                    sharedSection(links, trakt)
                }
            } else if busy {
                CinemaLoading("正在读取关联账号")
            }
            if let warning { Text(warning).font(.footnote).foregroundStyle(Cinema.quiet) }
            if let error, sheet == nil { ServerNotice(message: error) { await load() } }
        }
        .tint(Cinema.accent)
        .task { await load() }
        .sheet(item: $sheet, onDismiss: dismissed) { content in
            if content == .wish {
                DoubanWishView(api: session.api)
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            sheetContent(content)
                            if let error { Text(error).font(.footnote).foregroundStyle(Cinema.accent) }
                        }
                        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(busy)
                    }
                    .background(Cinema.paper)
                    .navigationTitle(title(content))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { sheet = nil }.disabled(busy)
                        }
                    }
                }
                .tint(Cinema.accent)
                .presentationDetents(content == .douban || typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .interactiveDismissDisabled(busy)
            }
        }
    }

    private func sharedSection(_ links: AccountLinks, _ trakt: AccountLinks.Trakt) -> some View {
        DetailSection("共享服务") {
            VStack(spacing: 0) {
                row("trakt", "trakt", "Trakt", "个性化推荐", trakt.value) {
                    if trakt.connected || trakt.partial { confirmDisconnect = true }
                    else { sheet = .trakt }
                }
                .confirmationDialog("解除 Trakt 授权？", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                    Button("确认解除", role: .destructive) { traktAction("disconnect") }
                    Button("取消", role: .cancel) {}
                } message: { Text("这台服务器将停止获取 Trakt 推荐，客户端配置会保留。") }
                if canManageWishes || links.wish != nil {
                    row("wish", "douban", "豆瓣追更", "按想看片单自动订阅", links.wish?.value ?? "") {
                        refreshOnDismiss = true
                        sheet = .wish
                    }
                }
                ForEach(AccountLinks.Provider.allCases, id: \.self) { provider in
                    if let service = links.services?[provider.rawValue] {
                        row(provider.rawValue, provider.rawValue, provider.title, provider.detail,
                            service.configured ? "已配置" : "未配置") {
                            sheet = .service(provider)
                        }
                    }
                }
            }
        }
    }

    private func row(_ id: String, _ icon: String, _ name: String, _ detail: String,
                     _ status: String, action: @escaping () -> Void) -> some View {
        Button {
            error = nil
            warning = nil
            action()
        } label: {
            HStack(spacing: 12) {
                Group {
                    if icon == "assrt" {
                        Image(systemName: "captions.bubble").font(.body)
                    } else {
                        let asset = icon == "jellyfin" ? "jellyfin-logo" : icon == "emby" ? "mark-emby" : "rating-" + icon
                        Image(asset).renderingMode(.template).resizable().scaledToFit()
                    }
                }
                .frame(width: 21, height: 21).frame(width: 38, height: 38)
                .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.body.weight(.medium))
                        Text(detail).font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(status).font(.subheadline).foregroundStyle(Cinema.quiet).lineLimit(2)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet).accessibilityHidden(true)
            }.foregroundStyle(Cinema.ink).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(busy).settingsRow(verticalPadding: 12)
        .accessibilityIdentifier("links." + id)
    }

    private func title(_ content: Sheet) -> String {
        switch content {
        case .media: links?.media?.title ?? "观看账号"
        case .trakt: "Trakt"
        case .douban: "豆瓣"
        case .wish: "豆瓣追更"
        case .service(let provider): provider.title
        }
    }

    @ViewBuilder private func sheetContent(_ content: Sheet) -> some View {
        switch content {
        case .media:
            if let media = links?.media {
                MediaSelection(media: media, busy: busy, session: session) { body in
                    Task { await submit(body) }
                }
            }
        case .douban:
            if canConnect {
                PersonalDoubanView(session: session)
            } else {
                Text(links?.media?.bound == true ? "开启观看历史后，就能连接豆瓣。" : "先绑定观看账号，再连接豆瓣。")
                if let media = links?.media {
                    Button("查看 \(media.title) 账号") { sheet = .media }
                }
            }
        case .trakt: connectTrakt
        case .service(let provider):
            if let service = links?.services?[provider.rawValue] {
                ServiceCredential(provider: provider, service: service, busy: busy) { body in
                    Task { await submit(body) }
                }
            }
        case .wish: EmptyView()
        }
    }

    @ViewBuilder private var connectTrakt: some View {
        if links?.trakt?.configured != true {
            Text("请先在 Web 端「管理与设置 → Trakt」填写 Client ID。")
        } else if let userCode {
            Text("在 Trakt 输入设备码并授权，再回到这里确认。")
            Text(userCode).font(.title.monospaced().bold()).textSelection(.enabled).privacySensitive()
            if let url = URL(string: "https://auth.trakt.tv/activate") {
                Link("打开 Trakt ↗", destination: url).frame(minHeight: 44)
            }
            Button(busy ? "处理中…" : "已完成授权") { traktAction("verify") }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            Button("重新获取") { traktAction("authorize") }
        } else {
            Text("获取设备码后，在 Trakt 上授权这台服务器读取推荐。")
            Button(busy ? "获取中…" : "获取设备码") { traktAction("authorize") }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }

    private func dismissed() {
        userCode = nil
        if refreshOnDismiss || error != nil {
            error = nil
            refreshOnDismiss = false
            Task { await load() }
        }
    }

    private func traktAction(_ action: String) {
        Task { await submit(["action": action, "confirm": true]) }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let snapshot: AccountLinks = try await session.api.companion("account-links")
            guard !Task.isCancelled else { return }
            links = snapshot
            if session.personalDouban && canConnect {
                let status: DoubanConnectionState? = try? await session.api.companion("activity/watched/douban")
                guard !Task.isCancelled else { return }
                switch status?.state {
                case "connected": doubanStatus = "已连接"
                case "disabled": doubanStatus = "未启用"
                case "disconnected": doubanStatus = "未连接"
                default: doubanStatus = "暂不可用"
                }
            }
        } catch { if !Task.isCancelled { self.error = error.displayMessage } }
    }

    private func submit(_ body: [String: any Sendable]) async {
        guard !busy else { return }
        busy = true
        error = nil
        let id = workspace.workspaceID
        defer { busy = false }
        do {
            let response: Reply = try await session.api.companion("account-links", body: body)
            guard workspace.workspaceID == id, !Task.isCancelled else { return }
            if response.saved == true {
                sheet = nil
                workspace.viewingWarning = response.warning
                workspace.refreshWorkspace()
            } else if let services = response.services {
                links?.services = services
                warning = response.warning
                sheet = nil
                await refreshStatus()
            } else if let trakt = response.trakt {
                links?.trakt = trakt
                userCode = response.userCode
                if userCode == nil {
                    sheet = nil
                    await refreshStatus()
                }
            }
        } catch { if workspace.workspaceID == id { self.error = error.displayMessage } }
    }
}

private struct ServiceCredential: View {
    let provider: AccountLinks.Provider
    let service: AccountLinks.Service
    let busy: Bool
    let submit: ([String: any Sendable]) -> Void
    @State private var key = ""

    var body: some View {
        Text(provider.help)
        if service.active == false {
            Text("当前使用其他字幕源。保存令牌不会切换字幕源。")
                .font(.footnote).foregroundStyle(Cinema.quiet)
        }
        let field = provider == .assrt ? "API Token" : "API Key"
        SecureField((service.configured ? "新的 " : "") + field, text: $key)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .privacySensitive().padding(12).background(Cinema.wash, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityIdentifier("links.credential")
        HStack {
            if let url = provider.url {
                Link(provider == .assrt ? "获取令牌 ↗" : "获取密钥 ↗", destination: url)
            }
            Spacer()
            Button(busy ? "保存中…" : service.configured ? "替换并保存" : "保存") {
                if let body = service.replacement(for: provider, value: key) {
                    key = ""
                    submit(body)
                }
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .disabled(service.replacement(for: provider, value: key) == nil)
            .accessibilityIdentifier("links.save")
        }
    }
}

private struct MediaSelection: View {
    let media: AccountLinks.Media
    let busy: Bool
    let session: CompanionSession
    let submit: ([String: any Sendable]) -> Void
    @State private var selection: String
    @State private var confirmHistory = false
    private let notice = "原来的票根不会转移，个人豆瓣将断开。媒体服务器上的观看记录会保留。"

    init(media: AccountLinks.Media, busy: Bool, session: CompanionSession, submit: @escaping ([String: any Sendable]) -> Void) {
        self.media = media
        self.busy = busy
        self.session = session
        self.submit = submit
        _selection = State(initialValue: media.current ?? "")
    }

    var body: some View {
        if let choices = media.choices {
            VStack(alignment: .leading, spacing: 0) {
                Text("观看账号").font(.headline)
                option("", "不绑定")
                if let id = media.current, !id.isEmpty, !choices.contains(where: { $0.id == id }) {
                    option(id, "原账号不可用").disabled(true)
                }
                ForEach(choices) { row in option(row.id, row.name) }
            }
            if choices.isEmpty {
                Text("没有可分配的账号，请检查服务器或用户分配。").foregroundStyle(Cinema.quiet)
            }
        } else {
            LabeledContent("观看账号", value: media.value)
        }
        if let body = media.assignment(selection) {
            Text(media.bound ? notice : "使用这个账号的观看记录、收藏和推荐。")
                .font(.footnote).foregroundStyle(Cinema.quiet)
            Button(busy ? "保存中…" : selection.isEmpty ? "解除绑定" : media.bound ? "确认更换" : "确认绑定") {
                submit(body)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .accessibilityIdentifier("links.assign")
        } else if media.bound {
            Toggle("使用观看历史", isOn: Binding(
                get: { media.enabled },
                set: { enabled in
                    if enabled { changeHistory() } else { confirmHistory = true }
                }
            ))
            .disabled(!media.enabled && media.name.isEmpty)
            .confirmationDialog("关闭观看历史？", isPresented: $confirmHistory, titleVisibility: .visible) {
                Button("确认关闭", role: .destructive) { changeHistory() }
                Button("取消", role: .cancel) {}
            } message: { Text("关闭后将无法查看原来的票根，个人豆瓣也会断开。\(media.title) 中的观看记录会保留。") }
            if media.name.isEmpty {
                Text("暂时无法读取当前账号，请检查媒体服务器。").font(.footnote).foregroundStyle(Cinema.quiet)
            }
            if media.enabled, media.server == "jellyfin", session.canWatchLater {
                WatchPreferences(store: session.watchLater)
            }
        } else if media.choices == nil {
            Text("请联系管理员分配观看账号。").foregroundStyle(Cinema.quiet)
        }
    }

    private func changeHistory() {
        submit(["action": "history", "confirm": true, "revision": media.revision, "enabled": !media.enabled])
    }

    private func option(_ id: String, _ name: String) -> some View {
        Button { selection = id } label: {
            HStack {
                Text(name)
                Spacer()
                if selection == id {
                    Image(systemName: "checkmark").foregroundStyle(Cinema.accent).accessibilityHidden(true)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).settingsRow()
        .accessibilityAddTraits(selection == id ? .isSelected : [])
    }
}
