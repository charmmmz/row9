import SwiftUI

protocol SettingsAPI: Sendable {
    func fetchMobileSettings() async throws -> MobileSettingsResponse
    func testConfig(command: String) async throws -> NastoolCommandResponse
    func setDefaultDownloadSetting(id: String) async throws -> NastoolCommandResponse
    func setMessageClientEnabled(id: String, type: String, enabled: Bool) async throws -> NastoolCommandResponse
    func setMobilePushPreference(_ preference: MobilePushPreference, enabled: Bool) async throws -> NastoolCommandResponse
}

extension NastoolAPIClient: SettingsAPI {}

@MainActor
@Observable
final class SettingsStore {
    private let api: any SettingsAPI

    var settings: MobileSettings?
    var isLoading = false
    var errorMessage: String?
    var testResults: [String: Bool] = [:]
    var testingServiceIDs: Set<String> = []

    init(api: any SettingsAPI) {
        self.api = api
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let response = try await api.fetchMobileSettings()
            if response.success != false && response.code == 0 {
                settings = response.settings
            } else {
                errorMessage = response.message ?? "无法读取设置，请重试。"
            }
        } catch {
            errorMessage = error.displayMessage
        }
        isLoading = false
    }

    func test(_ service: MobileServiceStatus) async {
        guard !service.testCommand.isEmpty else { return }
        testingServiceIDs.insert(service.id)
        do {
            let response = try await api.testConfig(command: service.testCommand)
            testResults[service.id] = response.isSuccess
        } catch {
            errorMessage = error.displayMessage
            testResults[service.id] = false
        }
        testingServiceIDs.remove(service.id)
    }

    func setDefaultDownloadSetting(_ id: String) async {
        do {
            let result = try await api.setDefaultDownloadSetting(id: id)
            if result.isSuccess { await load() }
            else { errorMessage = result.message ?? "未能更改默认下载设置。" }
        } catch {
            errorMessage = error.displayMessage
        }
    }

    func setNotification(_ client: MobileNotificationClient, enabled: Bool) async {
        do {
            let result = try await api.setMessageClientEnabled(id: client.id, type: client.type, enabled: enabled)
            if result.isSuccess { await load() }
            else { errorMessage = result.message ?? "未能更改通知渠道。" }
        } catch {
            errorMessage = error.displayMessage
        }
    }

    private(set) var pendingPush: MobilePushPreference?
    private(set) var pendingValue = false
    var showPushOptions: Bool {
        guard let push = settings?.mobilePush else { return false }
        if pendingPush == .device { return pendingValue && push.pushAvailable && push.enabled }
        return push.showsPushOptions
    }

    func setMobilePushPreference(_ preference: MobilePushPreference, enabled: Bool) async {
        guard pendingPush == nil, !isLoading else { return }
        pendingPush = preference
        pendingValue = enabled
        defer { pendingPush = nil }
        do {
            let result = try await api.setMobilePushPreference(preference, enabled: enabled)
            guard result.isSuccess else {
                errorMessage = result.message ?? "推送设置未保存，请重试。"
                return
            }
            if preference == .device {
                settings?.mobilePush.deviceAllowed = enabled
                errorMessage = nil
            } else {
                await load()
            }
        } catch {
            errorMessage = error.displayMessage
        }
    }
}

enum SettingsPage: String, Hashable, CaseIterable, Identifiable {
    case appearance = "外观与观看"
    case tmdb = "TMDB"
    case connections = "关联账号"
    case notifications = "通知"
    case downloads = "下载偏好"
    case status = "连接状态"
    case account = "账号与服务器"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .appearance: "sun.max"
        case .tmdb: "film"
        case .connections: "link"
        case .notifications: "bell"
        case .downloads: "arrow.down"
        case .status: "antenna.radiowaves.left.and.right"
        case .account: "person"
        }
    }
    var needsServer: Bool { self != .appearance && self != .account }
    static func split(width: CGFloat, accessibility: Bool) -> Bool {
        width >= 620 && !accessibility
    }
}

enum SettingsStatusSection: Equatable, Identifiable {
    case serviceGroup(SettingsServiceStatusGroup)
    case externalAPIs([MobileExternalService])

    static func sections(for settings: MobileSettings) -> [SettingsStatusSection] {
        var sections = SettingsServiceStatusGroup.groups(for: settings.serviceStatus)
            .map(SettingsStatusSection.serviceGroup)
        if !settings.externalServices.isEmpty {
            sections.append(.externalAPIs(settings.externalServices))
        }
        return sections
    }

    var id: String {
        switch self {
        case .serviceGroup(let group):
            return "service-\(group.group)"
        case .externalAPIs:
            return "external-apis"
        }
    }

    var title: String {
        switch self {
        case .serviceGroup(let group):
            return group.title
        case .externalAPIs:
            return "外部服务"
        }
    }
}

struct SettingsServiceStatusGroup: Equatable {
    let group: String
    let title: String
    let services: [MobileServiceStatus]

    static func groups(for services: [MobileServiceStatus]) -> [SettingsServiceStatusGroup] {
        let grouped = Dictionary(grouping: services, by: \.group)
        return grouped.keys
            .sorted { lhs, rhs in
                let leftPriority = priority(for: lhs)
                let rightPriority = priority(for: rhs)
                if leftPriority == rightPriority {
                    return title(for: lhs) < title(for: rhs)
                }
                return leftPriority < rightPriority
            }
            .map { group in
                SettingsServiceStatusGroup(
                    group: group,
                    title: title(for: group),
                    services: grouped[group] ?? []
                )
            }
    }

    private static func priority(for group: String) -> Int {
        switch group {
        case "downloaders":
            return 0
        case "indexers":
            return 1
        case "mediaservers":
            return 2
        default:
            return 100
        }
    }

    private static func title(for group: String) -> String {
        switch group {
        case "downloaders":
            return "下载器"
        case "indexers":
            return "索引器"
        case "mediaservers":
            return "媒体服务器"
        default:
            return group
                .split(separator: ".")
                .flatMap { $0.split(separator: "_") }
                .flatMap { $0.split(separator: "-") }
                .map { $0.capitalized }
                .joined(separator: " ")
        }
    }
}

@available(iOS 18, *)
private struct SettingsPresentation: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        // Keep the sheet independent of the selected column after rotation.
        ProposedViewSize(width: 900, height: 690)
    }
}

struct SettingsView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(CompanionSession.self) private var companion: CompanionSession?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("row9.appearance") private var appearance = "system"
    private var pages: [SettingsPage] {
        SettingsPage.allCases.filter {
            ($0 != .tmdb || companion?.tmdbPreferences != nil) &&
            ($0 != .connections || companion?.accountLinks == true || companion?.personalDouban == true)
        }
    }
    @State private var selected = SettingsPage.appearance
    @State private var store: SettingsStore?
    @State private var confirmLogout = false
    @State private var showingWish = false
    @State private var accountError: String?
    @State private var tvLogin: TVLoginFlow?
    private let injectedAPI: (any SettingsAPI)?

    init(api: (any SettingsAPI)? = nil) {
        self.injectedAPI = api
    }

    var body: some View {
        Group {
            if #available(iOS 18, *), sizeClass == .regular {
                layout.presentationSizing(SettingsPresentation())
            } else {
                layout
            }
        }
        .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
        .sheet(item: $tvLogin) { flow in
            TVLoginView(flow: flow)
        }
        .sheet(isPresented: $showingWish) {
            if let api = sessionStore.apiClient, store?.settings?.canManageDouban == true {
                DoubanWishView(api: api).id(sessionStore.workspaceID)
            }
        }
        .task {
            guard store == nil, let api = injectedAPI ?? sessionStore.apiClient else { return }
            let model = SettingsStore(api: api)
            store = model
            await model.load()
        }
    }

    private var layout: some View {
        GeometryReader { proxy in
            if SettingsPage.split(width: proxy.size.width, accessibility: typeSize.isAccessibilitySize) {
                let inset: CGFloat = proxy.size.width > 780 ? 30 : 20
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        settingsTitle
                        Spacer()
                        if sessionStore.isAuthenticated { tvLoginButton }
                        if #available(iOS 26, *) {
                            close.buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                        } else {
                            close.frame(width: 44, height: 44).background(Cinema.wash, in: Circle())
                        }
                    }.padding(.top, 22).padding(.bottom, 5)
                    HStack(alignment: .top, spacing: inset * 1.4) {
                        ScrollView {
                            VStack(spacing: 0) {
                                ticket(compact: true).padding(.bottom, 12)
                                ForEach(pages) { page in
                                    if page == .account { Divider().padding(.vertical, 15) }
                                    navigationRow(page, split: true)
                                }
                            }.padding(.horizontal, 5)
                        }.frame(width: max(218, proxy.size.width * 0.27))
                        pageContent(selected, split: true).id(selected)
                    }
                }.padding(.horizontal, inset)
            } else {
                NavigationStack(path: Binding(
                    get: { selected == .appearance ? [] : [selected] },
                    set: { selected = $0.last ?? .appearance }
                )) {
                    compactPage(.appearance)
                        .navigationDestination(for: SettingsPage.self) { page in
                            compactPage(page)
                        }
                }
            }
        }.foregroundStyle(Cinema.ink).tint(Cinema.accent).background(Cinema.paper)
    }

    private var tvLoginButton: some View {
        Button { tvLogin = TVLoginFlow(session: sessionStore) } label: {
            Label("扫码登录 Apple TV", systemImage: "qrcode.viewfinder")
                .labelStyle(.iconOnly)
                .foregroundStyle(Cinema.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("settings.tvLogin")
    }

    private var close: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark").foregroundStyle(Cinema.ink)
        }
        .accessibilityLabel("关闭设置")
        .accessibilityIdentifier("settings.close")
    }

    private var settingsTitle: some View {
        Text("设置").font(Cinema.heading(32)).fixedSize().accessibilityAddTraits(.isHeader)
    }

    private func compactPage(_ page: SettingsPage) -> some View {
        pageContent(page, split: false)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if page == .appearance {
                    if #available(iOS 26, *) {
                        ToolbarItem(placement: .topBarLeading) { settingsTitle }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarLeading) { settingsTitle }
                    }
                } else {
                    ToolbarItem(placement: .principal) {
                        Text(page.rawValue).font(Cinema.heading(23)).accessibilityAddTraits(.isHeader)
                    }
                }
                if sessionStore.isAuthenticated, page == .appearance || page == .account {
                    ToolbarItem(id: "settings.tvLogin", placement: .topBarTrailing) { tvLoginButton }
                }
                ToolbarItem(id: "settings.close", placement: .topBarTrailing) { close }
            }
    }

    private var serverName: String {
        guard let url = sessionStore.credentials?.serverURL else { return "未连接" }
        return sessionStore.servers.first { $0.url == url }?.name ?? url.host ?? url.absoluteString
    }

    private func ticket(compact: Bool) -> some View {
        Button { selected = .account } label: {
            AccountTicket(username: sessionStore.credentials?.username ?? "账号", server: serverName, compact: compact)
        }
        .buttonStyle(.plain).accessibilityHint("查看账号与服务器")
        .accessibilityIdentifier("settings.ticket")
    }

    private func pageContent(_ page: SettingsPage, split: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                if split {
                    Text(page.rawValue).font(Cinema.heading(24)).accessibilityAddTraits(.isHeader)
                }
                switch page {
                case .appearance:
                    if !split { ticket(compact: false) }
                    if split {
                        AppearanceOptions(choice: $appearance)
                    } else {
                        DetailSection("外观") { AppearanceOptions(choice: $appearance) }
                    }
                    if companion?.accountLinks != true, let api = sessionStore.apiClient { ViewingPreferences(api: api) }
                    if split {
                        DetailSection("当前连接") {
                            VStack(spacing: 0) {
                                LabeledContent { Text(serverName).foregroundStyle(Cinema.quiet) } label: {
                                    Label("服务器", systemImage: "server.rack")
                                }.settingsRow()
                                Button { selected = .account } label: {
                                    HStack {
                                        Label("账号", systemImage: "person")
                                        Spacer()
                                        Text(sessionStore.credentials?.username ?? "").foregroundStyle(Cinema.quiet)
                                        chevron
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).settingsRow()
                            }
                        }
                    } else {
                        VStack(spacing: 0) {
                            ForEach(pages.filter(\.needsServer)) { tab in
                                navigationRow(tab, split: false).settingsRow()
                            }
                        }
                    }
                case .tmdb:
                    if let companion, let preferences = companion.tmdbPreferences {
                        TMDBSettings(session: companion, preferences: preferences)
                    }
                case .connections:
                    if let companion, companion.accountLinks {
                        AccountLinksView(session: companion, canManageWishes: store?.settings?.canManageDouban == true) {
                            await store?.load()
                        }.id(sessionStore.workspaceID)
                    } else if let companion, companion.personalDouban {
                        PersonalDoubanView(session: companion).id(sessionStore.workspaceID)
                    }
                case .account: accountSection
                default:
                    if page == .notifications, let companion, companion.releaseAlerts || companion.watchedActivity {
                        ActivitySettings(session: companion).id(sessionStore.workspaceID)
                    }
                    if let store {
                        if let error = store.errorMessage {
                            ServerNotice(message: error) { await store.load() }.disabled(store.isLoading)
                        }
                        if let settings = store.settings {
                            serverPage(page, settings, store)
                        } else if store.isLoading { CinemaLoading("正在读取设置") }
                    } else {
                        Text("未连接服务器").foregroundStyle(Cinema.quiet)
                    }
                }
            }
            .padding(.horizontal, split ? 6 : 20).padding(.top, 7).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Cinema.paper.ignoresSafeArea())
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet).accessibilityHidden(true)
    }

    private func navigationRow(_ page: SettingsPage, split: Bool) -> some View {
        let active = split && selected == page
        return Button { selected = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).frame(width: 18).foregroundStyle(active ? Cinema.accent : Cinema.quiet)
                Text(page.rawValue).fontWeight(active ? .semibold : .regular)
                Spacer(minLength: 0)
                if active { Circle().fill(Cinema.accent).frame(width: 6, height: 6) }
                if !split {
                    if page == .tmdb, let preferences = companion?.tmdbPreferences {
                        Text(preferences.summary).font(.subheadline).foregroundStyle(Cinema.quiet)
                    }
                    if let settings = store?.settings, page == .notifications, let allowed = settings.mobilePush.deviceAllowed, settings.mobilePush.pushAvailable {
                        Text(allowed ? "已允许" : "已关闭").font(.subheadline).foregroundStyle(Cinema.quiet)
                    }
                    if page == .status {
                        Text(store?.errorMessage != nil ? "读取失败" : store?.settings != nil ? "已连接" : "")
                            .font(.subheadline).foregroundStyle(Cinema.quiet)
                    }
                    chevron
                }
            }
            .foregroundStyle(active || !split ? Cinema.ink : Cinema.quiet)
            .padding(.horizontal, split ? 12 : 0).frame(minHeight: split ? 46 : 34)
            .background(active ? Cinema.wash : .clear, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("settings." + page.rawValue)
    }

    @ViewBuilder
    private func serverPage(_ page: SettingsPage, _ settings: MobileSettings, _ store: SettingsStore) -> some View {
        switch page {
        case .status:
            let sections = SettingsStatusSection.sections(for: settings)
            if sections.isEmpty { Text("暂无已配置的服务。").foregroundStyle(Cinema.quiet) }
            ForEach(sections) { section in
                DetailSection(section.title) {
                    VStack(spacing: 0) {
                        switch section {
                        case .serviceGroup(let group):
                            ForEach(group.services) { ServiceStatusRow(service: $0, store: store).settingsRow() }
                        case .externalAPIs(let services):
                            if settings.canManageDouban, companion?.accountLinks == true {
                                navigationRow(.connections, split: false).settingsRow()
                            } else {
                                ForEach(services) { service in
                                    VStack(spacing: 0) {
                                        ExternalServiceStatusRow(service: service).settingsRow()
                                        if service.id == "douban", settings.canManageDouban {
                                            Button { showingWish = true } label: {
                                                HStack {
                                                    Text("想看自动追更")
                                                    Spacer()
                                                    chevron
                                                }.contentShape(Rectangle())
                                            }.buttonStyle(.plain).settingsRow()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        case .downloads:
            if settings.canManageSubtitleTiming, let api = sessionStore.apiClient {
                DetailSection("中文字幕校准") {
                    SubtitleAutomation(api: api).id(sessionStore.credentials?.serverURL)
                }
            }
            DetailSection("默认下载设置") {
                VStack(spacing: 0) {
                    if settings.downloadSettings.isEmpty { Text("暂无下载设置。").foregroundStyle(Cinema.quiet) }
                    ForEach(settings.downloadSettings) { DownloadSettingRow(setting: $0, store: store).settingsRow() }
                }
            }
        case .notifications:
            notifications(settings, store)
        case .account, .appearance, .tmdb, .connections: EmptyView()
        }
    }

    @ViewBuilder
    private func notifications(_ settings: MobileSettings, _ store: SettingsStore) -> some View {
        let push = settings.mobilePush
        if !push.enabled {
            DetailSection("此设备") {
                Text("服务器未启用推送。").foregroundStyle(Cinema.quiet)
            }
        } else {
            DetailSection(push.deviceAllowed == nil ? "服务器推送" : "此设备") {
                VStack(alignment: .leading, spacing: 0) {
                    if !push.pushAvailable {
                        Text("服务器尚未配置完整的 APNs 凭据。").foregroundStyle(Cinema.quiet)
                    } else {
                        if let allowed = push.deviceAllowed {
                            pushToggle("允许推送", .device, allowed, store)
                        }
                        if store.showPushOptions {
                            VStack(alignment: .leading, spacing: 0) {
                                pushToggle("可观看与任务提醒", .completionNotifications, push.completionNotificationsEnabled, store)
                                pushToggle("实时活动", .liveActivityUpdates, push.liveActivityUpdatesEnabled, store)
                                Text("这两类通知的设置会同步到所有设备。")
                                    .font(.footnote).foregroundStyle(Cinema.quiet).padding(.top, 10)
                            }.transition(.opacity)
                        }
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: store.showPushOptions)
            }
        }
        DetailSection("通知渠道") {
            VStack(spacing: 0) {
                if settings.notificationClients.isEmpty { Text("暂无通知渠道。").foregroundStyle(Cinema.quiet) }
                ForEach(settings.notificationClients) { NotificationClientRow(client: $0, store: store).settingsRow() }
            }
        }
    }

    private func pushToggle(_ title: String, _ preference: MobilePushPreference, _ enabled: Bool, _ store: SettingsStore) -> some View {
        Toggle(title, isOn: Binding(
            get: { store.pendingPush == preference ? store.pendingValue : enabled },
            set: { value in
                Task {
                    await store.setMobilePushPreference(preference, enabled: value)
                    if value, preference != .liveActivityUpdates, store.errorMessage == nil, injectedAPI == nil,
                       let api = sessionStore.apiClient {
                        await MobilePushRegistrar(api: api).requestAuthorizationAndRegisterForRemoteNotifications()
                    }
                }
            }
        ))
        .accessibilityIdentifier("settings.push." + preference.formField)
        .disabled(store.pendingPush != nil || store.isLoading)
        .settingsRow()
    }

    @ViewBuilder private var accountSection: some View {
        DetailSection("当前连接") {
            VStack(spacing: 0) {
                if let credentials = sessionStore.credentials {
                    LabeledContent("服务器", value: serverName).settingsRow()
                    LabeledContent("地址", value: credentials.serverURL.absoluteString).textSelection(.enabled).settingsRow()
                    LabeledContent("用户名", value: credentials.username).settingsRow()
                }
            }
        }
        VStack(alignment: .leading, spacing: 0) {
            Button("切换服务器") {
                do { try sessionStore.disconnect() } catch { accountError = error.localizedDescription }
            }.settingsRow()
            Button("退出登录", role: .destructive) { confirmLogout = true }
                .confirmationDialog("退出当前账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
                    Button("退出登录", role: .destructive) {
                        do {
                            try sessionStore.logout()
                        } catch { accountError = error.localizedDescription }
                    }
                    Button("取消", role: .cancel) {}
                } message: { Text("清除当前服务器的登录凭证，保留服务器地址。") }
                .settingsRow()
            if let accountError { Text(accountError).foregroundStyle(Cinema.accent) }
        }
    }

    private struct ViewingPreferences: View {
        struct Response: Decodable {
            struct Profile: Decodable {
                let server: String
                let name: String
                let bound: Bool
                let enabled: Bool
                let warning: String?
            }
            let data: Profile
        }

        let api: NastoolAPIClient
        @Environment(SessionStore.self) private var session
        @Environment(CompanionSession.self) private var companion: CompanionSession?
        @State private var profile: Response.Profile?
        @State private var busy = false
        @State private var failure: String?

        var body: some View {
            DetailSection("观看与推荐") {
                if let profile {
                    VStack(spacing: 0) {
                        LabeledContent {
                            Text(profile.name.isEmpty ? (profile.bound ? "账号不可用" : "未绑定") : profile.name)
                                .foregroundStyle(Cinema.quiet)
                        } label: {
                            Label(profile.server.isEmpty ? "媒体服务器" : profile.server.capitalized,
                                  systemImage: "play.tv")
                        }.settingsRow()
                        if profile.bound {
                            Toggle("使用我的观看历史", isOn: Binding(
                                get: { profile.enabled },
                                set: { value in Task { await update(value) } }
                            )).disabled(busy || (!profile.enabled && profile.name.isEmpty)).settingsRow()
                            if profile.enabled, profile.server.lowercased() == "jellyfin",
                               let companion, companion.canWatchLater {
                                WatchPreferences(store: companion.watchLater)
                                    .disabled(busy).settingsRow(verticalPadding: 0)
                            }
                        } else {
                            Text("由管理员在用户管理中分配观看账号。").foregroundStyle(Cinema.quiet).padding(.top, 8)
                        }
                    }
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("重试") { Task { await update() } }.disabled(busy)
                } else if profile == nil {
                    CinemaLoading("正在读取个人设置")
                }
            }
            .task { await update() }
        }

        private func update(_ enabled: Bool? = nil) async {
            guard !busy else { return }
            let workspace = session.workspaceID
            busy = true
            failure = nil
            defer { busy = false }
            do {
                let response: Response = try await api.postForm(
                    path: "/api/v1/mobile/viewing",
                    fields: enabled.map { ["enabled": $0 ? "1" : "0"] } ?? [:]
                )
                guard session.workspaceID == workspace else { return }
                profile = response.data
                if enabled != nil {
                    session.viewingWarning = response.data.warning?.filmText
                    session.refreshWorkspace()
                }
            } catch {
                failure = "无法读取个人设置，请检查连接或重新登录。"
            }
        }
    }

}

struct ActivitySettings: View {
    let session: CompanionSession

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if session.watchedActivity { WatchedSettings(session: session) }
            if session.releaseAlerts { ReleaseAlertSettings(session: session) }
        }
    }
}

private struct WatchedSettings: View {
    let session: CompanionSession
    private struct Preferences: Decodable { let enabled, bound: Bool }
    @State private var current: Preferences?
    @State private var pending: Bool?
    @State private var errorMessage: String?

    var body: some View {
        DetailSection("观影动态") {
            if let current {
                Toggle("电影看完后记录动态", isOn: Binding(
                    get: { pending ?? current.enabled },
                    set: { enabled in
                        guard pending == nil else { return }
                        pending = enabled
                        Task { await load(change: enabled) }
                    }
                ))
                .disabled(!current.bound || pending != nil)
                .settingsRow()
                Text(current.bound ? "仅记录开启后看完的电影。关闭后保留已有动态。" : "请先绑定并启用观看账号。")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
                if current.bound && session.movieTickets && !session.personalDouban {
                    DoubanConnectionView(api: session.api, settings: true)
                }
            } else if errorMessage == nil {
                CinemaLoading("正在读取观影设置")
            }
            if let errorMessage {
                ServerNotice(message: errorMessage) { await load() }
            }
        }
        .task { await load() }
    }

    private func load(change: Bool? = nil) async {
        errorMessage = nil
        defer { pending = nil }
        do {
            current = try await session.api.companion("activity/watched", body: change.map { ["enabled": $0] })
        } catch {
            if !Task.isCancelled { errorMessage = error.displayMessage }
        }
    }
}

struct ReleaseAlertSettings: View {
    let session: CompanionSession
    private struct Preferences: Decodable {
        let MOV, TV: Bool
    }
    @State private var values: Preferences?
    @State private var pending: (kind: String, value: Bool)?
    @State private var failure: String?

    var body: some View {
        DetailSection("热门上线提醒") {
            VStack(alignment: .leading, spacing: 0) {
                if let values {
                    toggle("电影数字发行", "MOV", values.MOV)
                    toggle("剧集新季开播", "TV", values.TV)
                    Text("仅在「动态」显示，每天最多 3 部，保留 7 天。")
                        .font(.footnote).foregroundStyle(Cinema.quiet).padding(.top, 12)
                } else if failure == nil {
                    CinemaLoading("正在读取提醒设置")
                }
                if let failure {
                    ServerNotice(message: failure) { await load() }.padding(.top, 10)
                }
            }
        }
        .task { await load() }
    }

    private func toggle(_ title: String, _ kind: String, _ value: Bool) -> some View {
        Toggle(title, isOn: Binding(
            get: { pending?.kind == kind ? pending?.value ?? value : value },
            set: { enabled in
                guard pending == nil else { return }
                pending = (kind, enabled)
                Task { await load(change: [kind: enabled]) }
            }
        )).disabled(pending != nil).settingsRow()
    }

    private func load(change: [String: Bool]? = nil) async {
        failure = nil
        defer { pending = nil }
        do {
            values = try await session.api.companion("activity/releases", body: change)
            if change != nil {
                session.changed()
                await session.syncBadge()
            }
        } catch {
            if !Task.isCancelled { failure = error.displayMessage }
        }
    }
}

private struct AccountTicket: View {
    let username: String
    let server: String
    let compact: Bool
    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            Image("Row9Portrait").resizable().scaledToFit()
                .frame(width: compact ? 50 : 74)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(username).font(Cinema.heading(compact ? 20 : 24)).minimumScaleFactor(0.8)
                Text(server).font(.caption).foregroundStyle(Cinema.quiet)
            }
            .lineLimit(2).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 0) {
                Text("ROW").font(.system(size: 9, weight: .bold, design: .monospaced)).tracking(1.4)
                Text("9").font(.custom("Baskerville-BoldItalic", fixedSize: 34))
                Canvas { context, _ in
                    for x in [0, 3, 5, 10, 14, 17, 21, 26, 28] {
                        context.fill(Path(CGRect(x: x, y: 0, width: x.isMultiple(of: 5) ? 2 : 1, height: 8)), with: .color(Cinema.accent))
                    }
                }.frame(width: 30, height: 8)
            }
            .accessibilityHidden(true)
            .foregroundStyle(Cinema.accent)
            .frame(width: compact ? 46 : 62).frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                Canvas { context, size in
                    var line = Path()
                    line.move(to: CGPoint(x: 8, y: 12))
                    line.addLine(to: CGPoint(x: 8, y: size.height - 12))
                    context.stroke(line, with: .color(Cinema.quiet.opacity(0.55)), style: .init(lineWidth: 1, dash: [3, 2]))
                    for y in [0, size.height] {
                        context.fill(Path(ellipseIn: CGRect(x: 0, y: y - 8, width: 16, height: 16)), with: .color(Cinema.paper))
                    }
                }.frame(width: 16).offset(x: -8)
            }
        }
        .padding(.leading, compact ? 10 : 15).frame(minHeight: compact ? 84 : 94)
        .fixedSize(horizontal: false, vertical: true)
        .background(Cinema.wash.opacity(0.8), in: RoundedRectangle(cornerRadius: 13))
        .clipShape(RoundedRectangle(cornerRadius: 13))
    }
}

private struct AppearanceOptions: View {
    @Binding var choice: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            option("system", "跟随系统")
            option("light", "浅色")
            option("dark", "深色")
        }
        .padding(.vertical, 5)
    }

    private func option(_ value: String, _ title: String) -> some View {
        let selected = choice == value
        return Button {
            choice = value
        } label: {
            VStack(spacing: 10) {
                Color.clear.aspectRatio(1.64, contentMode: .fit)
                    .overlay {
                        Image("Row9Horizon").resizable().scaledToFill()
                            .environment(\.colorScheme, value == "light" ? .light : .dark)
                    }
                    .overlay {
                        if value == "system" {
                            Image("Row9Horizon").resizable().scaledToFill().environment(\.colorScheme, .light)
                                .mask {
                                    GeometryReader { proxy in
                                        Path { path in
                                            path.move(to: .zero)
                                            path.addLine(to: CGPoint(x: proxy.size.width * 0.57, y: 0))
                                            path.addLine(to: CGPoint(x: proxy.size.width * 0.43, y: proxy.size.height))
                                            path.addLine(to: CGPoint(x: 0, y: proxy.size.height))
                                            path.closeSubpath()
                                        }
                                    }
                                }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 13).stroke(Cinema.accent, lineWidth: 2).padding(-4)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white).frame(width: 20, height: 20)
                                .background(Color(red: 0.74, green: 0.25, blue: 0.11), in: Circle())
                                .overlay(Circle().stroke(.white.opacity(0.6))).padding(6)
                        }
                    }.accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(selected ? Cinema.accent : Cinema.ink)
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityIdentifier("settings.theme." + value)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    func settingsRow(verticalPadding: CGFloat = 9) -> some View {
        self.padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(Cinema.line).frame(height: 0.7) }
    }
}

private struct ExternalServiceStatusRow: View {
    let service: MobileExternalService

    var body: some View {
        LabeledContent {
            Text(service.authorized ? "已授权" : (service.configured ? "已配置" : "未配置"))
                .foregroundStyle(service.authorized || service.configured ? Color.secondary : Color.red)
        } label: {
            Text(service.name)
        }
    }
}

private struct ServiceStatusRow: View {
    let service: MobileServiceStatus
    let store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.name)
                    if !service.subtitle.isEmpty {
                        Text(service.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
            if !service.testCommand.isEmpty {
                Button(store.testingServiceIDs.contains(service.id) ? "测试中…" : "测试连接") {
                    Task {
                        await store.test(service)
                    }
                }
                .disabled(store.testingServiceIDs.contains(service.id))
            }
        }
    }

    private var statusText: String {
        if let result = store.testResults[service.id] {
            return result ? "在线" : "连接失败"
        }
        return service.configured ? "已配置" : "未配置"
    }

    private var statusColor: Color {
        if let result = store.testResults[service.id] {
            return result ? .green : .red
        }
        return service.configured ? .secondary : .red
    }
}

private struct DownloadSettingRow: View {
    let setting: MobileDownloadSetting
    let store: SettingsStore

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(setting.name)
                Text(downloadSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if setting.isDefault {
                Text("默认")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else {
                Button("使用") {
                    Task {
                        await store.setDefaultDownloadSetting(setting.id)
                    }
                }
            }
        }
    }

    private var downloadSubtitle: String {
        [setting.downloader, setting.category]
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
    }
}

private struct NotificationClientRow: View {
    let client: MobileNotificationClient
    let store: SettingsStore

    var body: some View {
        Toggle(isOn: Binding(
            get: { client.enabled },
            set: { enabled in
                Task {
                    await store.setNotification(client, enabled: enabled)
                }
            }
        )) {
            HStack(spacing: 11) {
                Image(systemName: client.type.lowercased() == "telegram" ? "paperplane" : "bell")
                    .foregroundStyle(Cinema.quiet).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.name.isEmpty ? client.typeName : client.name)
                    let detail = client.name == client.typeName || client.name.isEmpty ? "" : client.typeName + " · "
                    Text(detail + "\(client.switchCount) 个事件").font(.caption).foregroundStyle(Cinema.quiet)
                }
            }
        }
    }
}

private struct TMDBSettings: View {
    typealias Field = TMDBPreferences.Field
    let session: CompanionSession
    let preferences: TMDBPreferences
    @State private var expanded: Field?
    @State private var failure: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private func reveal(_ field: Field?) {
        withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded = field }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Field.allCases, id: \.self) { field in
                let open = expanded == field
                Button { reveal(open ? nil : field) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: field.symbol).frame(width: 22).foregroundStyle(Cinema.quiet)
                        Text(field.title).fontWeight(.medium)
                        Spacer(minLength: 0)
                        Text(preferences[field] == "inherit"
                             ? "跟随服务器 · " + field.label(preferences.serverLanguage)
                             : field.label(preferences[field])).foregroundStyle(Cinema.quiet)
                        Image(systemName: "chevron.down").font(.caption.bold())
                            .foregroundStyle(Cinema.quiet).rotationEffect(.degrees(open ? 180 : 0))
                    }.frame(minHeight: 56).contentShape(Rectangle())
                }
                .accessibilityHint(open ? "收起" : "展开")
                .accessibilityIdentifier("tmdb." + field.rawValue)
                VStack(spacing: 5) {
                    if field == .language { choice(field, code: "inherit") }
                    let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2)
                    LazyVGrid(columns: columns, spacing: 5) {
                        ForEach(field.choices.filter { $0.code != "inherit" }, id: \.code) { option in
                            choice(field, code: option.code)
                        }
                    }
                }.padding(.bottom, 14).cinemaReveal(open)
                Divider()
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(Cinema.accent).padding(.top, 12) }
        }.buttonStyle(.plain).disabled(session.savingTMDB)
    }

    private func choice(_ field: Field, code: String) -> some View {
        let selected = code == preferences[field]
        return Button {
            failure = nil
            Task {
                do {
                    try await session.saveTMDB(field, value: code)
                    reveal(nil)
                } catch { failure = error.displayMessage }
            }
        } label: {
            HStack(spacing: 6) {
                Text(field.label(code))
                Spacer(minLength: 0)
                if code == "inherit" {
                    Text(field.label(preferences.serverLanguage)).foregroundStyle(Cinema.quiet)
                }
                if selected { Image(systemName: "checkmark").font(.footnote.bold()) }
            }
            .font(.subheadline).foregroundStyle(selected ? Cinema.accent : Cinema.ink)
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(selected ? Cinema.accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}
