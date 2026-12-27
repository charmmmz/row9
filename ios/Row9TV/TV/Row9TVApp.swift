import SwiftUI

@main
struct Row9TVApp: App {
    @State private var session: SessionStore
    @State private var restored = false

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        var keychain: any CredentialStore = KeychainStore(service: "com.charm.row9.tv")
        #if DEBUG && targetEnvironment(simulator)
        if TVFixture.enabled {
            configuration.protocolClasses = [TVFixture.self]
            keychain = TVFixture.accountStore()
        }
        #endif
        let transport = URLSession(configuration: configuration, delegate: Row9RedirectPolicy.shared, delegateQueue: nil)
        _session = State(initialValue: SessionStore(credentialStore: keychain, session: transport) { url, user, password, remember in
            let response = try await NastoolAPIClient(baseURL: url, session: transport)
                .login(username: user, password: password, remember: remember)
            guard !response.data.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NastoolAPIError.invalidResponse
            }
            // A shared TV only keeps the user's session, never a fallback server API key.
            let personal = LoginSession(token: response.data.token, refreshToken: response.data.refreshToken,
                                        expiresIn: response.data.expiresIn, apiKey: "", user: response.data.user)
            return LoginResponse(code: response.code, success: response.success, message: response.message, data: personal)
        })
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if !restored {
                    CinemaLoading("正在连接")
                } else if let api = session.apiClient {
                    TVWorkspace(api: api).id(session.workspaceID)
                } else {
                    TVLogin()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Cinema.paper.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .tint(Cinema.accent)
            .environment(session)
            .task {
                guard !restored else { return }
                do { try session.restore() } catch { session.errorMessage = "无法读取已保存的登录信息。" }
                #if DEBUG && targetEnvironment(simulator)
                if TVFixture.enabled, ProcessInfo.processInfo.environment["ROW9_TV_MANUAL_LOGIN"] != "1",
                   let url = URL(string: "https://row9.invalid") {
                    await session.login(serverURL: url, username: "模拟器", password: "fixture", remember: false)
                }
                #endif
                restored = true
            }
        }
    }
}

struct TVManualLogin: View {
    @Environment(SessionStore.self) private var session
    @State private var discovery = ServerDiscovery()
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true
    @State private var scan = 0
    @State private var check: NearbyServer?
    @State private var note: String?
    @FocusState private var addressFocus: Bool
    @FocusState private var passwordFocus: Bool

    private var url: URL? { ServerAddress.parse(address) }

    var body: some View {
        HStack(spacing: 100) {
            VStack(alignment: .leading, spacing: 27) {
                TVBrand(width: 238)
                Text("连接你的服务器").font(Cinema.heading(54))
                Text("选择已保存或附近的 Row 9，也可以在右侧输入地址。")
                    .font(.system(size: 28)).foregroundStyle(Cinema.quiet)
                servers
            }
            .frame(width: 700, alignment: .leading)
            .disabled(session.isLoading)
            VStack(alignment: .leading, spacing: 32) {
                Text("个人账号").font(Cinema.heading(45))
                TextField("https://服务器地址", text: $address)
                    .keyboardType(.URL).textContentType(.URL).accessibilityIdentifier("address")
                    .focused($addressFocus)
                    .onChange(of: address) {
                        password = ""
                        note = nil
                        if check?.local != url { check = nil }
                    }
                TextField("用户名", text: $username).textContentType(.username).accessibilityIdentifier("username")
                    .onChange(of: username) { password = "" }
                SecureField("密码", text: $password).textContentType(.password).accessibilityIdentifier("password")
                    .focused($passwordFocus)
                Toggle("在这台 Apple TV 上保持登录", isOn: $remember)
                if let error = note ?? session.errorMessage {
                    Text(error).foregroundStyle(Cinema.accent)
                } else if url?.scheme == "http" {
                    Text("当前连接未加密，仅在可信局域网中使用。").foregroundStyle(Cinema.accent)
                }
                Button(session.isLoading ? "登录中…" : "登录") {
                    guard let url else { note = "请输入有效的服务器地址。"; return }
                    note = nil
                    Task {
                        await session.login(serverURL: url, username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                            password: password, remember: remember)
                    }
                }
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          password.isEmpty || address.isEmpty || session.isLoading)
                .accessibilityIdentifier("login")
            }
            .frame(width: 730)
            .disabled(session.isLoading)
        }
        .padding(.vertical, 75)
        .task(id: scan) { await discovery.browse() }
        .onAppear {
            let hint = session.loginHint
            address = hint?.serverURL.absoluteString ?? session.servers.first?.url.absoluteString ?? ""
            username = hint?.username ?? session.servers.first?.username ?? ""
            remember = hint?.remember ?? true
            addressFocus = address.isEmpty
        }
    }

    private var servers: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !session.servers.isEmpty {
                    Text("已保存").font(Cinema.heading(32))
                    ForEach(Array(session.servers.enumerated()), id: \.element.id) { index, server in
                        serverButton(server.name, url: server.url, user: server.username) {
                            check = nil
                            fill(server.url, user: server.username)
                        }.accessibilityIdentifier("login.saved.\(index)")
                    }
                }
                Text("附近的服务器").font(Cinema.heading(32)).padding(.top, 10)
                ForEach(discovery.nearby) { server in
                    serverButton(server.name, url: server.local, user: nil) {
                        check = server
                        let known = session.servers.first { $0.url == server.local }
                        fill(server.local, user: known?.username ?? "")
                    }.accessibilityIdentifier("login.nearby." + server.id)
                    if server == check, let preferred = server.preferred {
                        Button("改用 \(ServerAddress.label(preferred))") {
                            Task {
                                let matches = await server.matchesPreferred()
                                guard check == server, url == server.local, !session.isLoading else { return }
                                if matches { fill(preferred, user: username) }
                                else { note = "无法核对服务器地址，请确认后手动输入。" }
                            }
                        }.buttonStyle(TVButton())
                    }
                }
                if discovery.searching {
                    CinemaLoading("正在查找附近的服务器")
                } else {
                    if let problem = discovery.problem {
                        Text(problem).font(.system(size: 26)).foregroundStyle(Cinema.quiet)
                    } else if discovery.nearby.isEmpty {
                        Text("暂未发现附近的 Row 9").font(.system(size: 26)).foregroundStyle(Cinema.quiet)
                    }
                    Button("重新查找", systemImage: "arrow.clockwise") { scan += 1 }
                        .buttonStyle(TVButton()).accessibilityIdentifier("login.rescan")
                }
            }.padding(12)
        }.focusSection()
    }

    private func serverButton(_ name: String, url endpoint: URL, user: String?,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 22) {
                Image(systemName: user == nil ? "network" : "externaldrive")
                VStack(alignment: .leading, spacing: 6) {
                    Text(filmLine(name, user)).lineLimit(1)
                    Text(endpoint.absoluteString).font(.system(size: 23)).foregroundStyle(Cinema.quiet)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if url == endpoint { Image(systemName: "checkmark") }
            }.padding(.horizontal, 26).padding(.vertical, 20)
        }
        .buttonStyle(TVButton(selected: url == endpoint, tile: true))
    }

    private func fill(_ endpoint: URL, user: String) {
        password = ""
        address = endpoint.absoluteString
        username = user
        note = nil
        session.errorMessage = nil
        if !user.isEmpty { passwordFocus = true }
    }
}

enum TVTab: String, Identifiable, CaseIterable {
    case home = "发现", search = "搜索", calendar = "日历", library = "片库", activity = "动态"
    var id: Self { self }
    var icon: String {
        switch self {
        case .home: "safari"
        case .search: "magnifyingglass"
        case .calendar: "calendar"
        case .library: "books.vertical"
        case .activity: "tray"
        }
    }

    @MainActor static func available(in session: CompanionSession) -> [Self] {
        allCases.filter {
            switch $0 {
            case .home: session.can("探索")
            case .search: session.can("资源搜索") || (session.unifiedSearch && (session.can("我的媒体库") || session.hasInbox))
            case .calendar: session.calendarSnapshot
            case .library: session.can("我的媒体库")
            case .activity: session.hasInbox
            }
        }
    }
}

struct TVRoute: Hashable {
    enum Screen {
        case detail(CompanionFilm, episode: Int? = nil, filters: ShelfFilters? = nil, origin: InboxItem? = nil)
        case file(CompanionFilm, FilmHoldings.Version, Int, Int?)
        case person(FilmCatalog.Credit, isTV: Bool)
        case activity(Int)
        case versions(VersionEntry)
        case confirm(DownloadPlan, comparison: FilmHoldings.Version?)
        case subtitles(SubtitleTarget, String, String)
        case player(TVPlayerTarget)
        case account
    }
    let id = UUID()
    let screen: Screen
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@MainActor @Observable
final class TVNavigation {
    let artwork = TVArtworkCache()
    var tab: TVTab = .home
    var path: [TVRoute] = []
    var libraryRevision = 0

    func push(_ screen: TVRoute.Screen) { path.append(TVRoute(screen: screen)) }

    func activity() {
        tab = .activity
        path = []
    }
}

struct TVWorkspace: View {
    @Environment(SessionStore.self) private var account
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var tabCapsule
    @State private var session: CompanionSession
    @State private var nav = TVNavigation()
    @State private var activity = TVActivityStore()
    @State private var connecting = true
    @State private var opened = Set<TVTab>()
    @State private var confirmLogout = false
    @State private var logoutError: String?
    @FocusState private var focused: TVTab?
    @FocusState private var headerFocused: Bool

    init(api: NastoolAPIClient) {
        _session = State(initialValue: CompanionSession(api: api))
    }

    private var tabs: [TVTab] { TVTab.available(in: session) }

    var body: some View {
        NavigationStack(path: $nav.path) {
            VStack(spacing: 32) {
                header.focused($headerFocused)
                Group {
                    if connecting { CinemaLoading("正在读取账号权限") }
                    else if tabs.isEmpty {
                        VStack(spacing: 36) {
                            Text(session.connectionError ?? (session.legacy ? "请更新 Row 9 服务器。" : "当前账号没有可用的页面。"))
                            Button("重新连接") { Task { await connect() } }
                        }
                    } else {
                        // Each visited tab keeps its scroll position and work in this account's workspace.
                        ZStack {
                            ForEach(tabs.filter { $0 == nav.tab || opened.contains($0) }) { tab in
                                Group {
                                    switch tab {
                                    case .home: TVHome(session: session)
                                    case .search: TVSearch(session: session, username: account.credentials?.username ?? "")
                                    case .calendar: TVCalendar(session: session)
                                    case .library: TVLibrary(api: session.api)
                                    case .activity: TVActivity(headerFocused: headerFocused)
                                    }
                                }
                                .opacity(nav.tab == tab ? 1 : 0)
                                .disabled(nav.tab != tab)
                                .allowsHitTesting(nav.tab == tab)
                                .accessibilityHidden(nav.tab != tab)
                                .onAppear { opened.insert(tab) }
                                .transition(.opacity)
                            }
                        }
                        .animation(TVMotion.change(reduced), value: nav.tab)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .tvPage()
            .navigationDestination(for: TVRoute.self) { route in
                Group {
                    switch route.screen {
                    case let .detail(film, episode, filters, origin):
                        TVDetail(film: film, episode: episode, filters: filters, origin: origin)
                    case let .file(film, file, season, episode):
                        TVFileInspector(film: film, file: file, season: season, episode: episode)
                    case let .person(credit, isTV):
                        TVFilmography(credit: credit, isTV: isTV)
                    case .activity(let id): TVActivity(target: id)
                    case .versions(let entry): TVVersions(session: session, entry: entry)
                    case .confirm(let plan, let comparison): TVConfirmation(plan: plan, comparison: comparison)
                    case let .subtitles(target, title, file):
                        TVSubtitles(session: session, target: target, title: title, file: file)
                    case .player(let target): TVPlayer(target: target)
                    case .account: accountPage
                    }
                }
                .tvPage()
            }
        }
        .environment(nav).environment(session).environment(activity)
        .onChange(of: connecting) {
            if !connecting { focused = tabs.first }
        }
        .task { await connect() }
        .task(id: phase == .active && !connecting && session.hasInbox) {
            guard phase == .active, !connecting, session.hasInbox else { return }
            await activity.monitor(session)
        }
    }

    private func connect() async {
        connecting = true
        await session.connect()
        guard !Task.isCancelled else { return }
        nav.tab = tabs.first ?? .home
        connecting = false
    }

    private var header: some View {
        HStack(spacing: 26) {
            TVBrand(width: 204)
            Spacer()
            HStack(spacing: 10) {
                ForEach(tabs) { tab in
                    let selected = tab == nav.tab
                    let unread = tab == .activity ? session.unread : 0
                    Button {
                        nav.tab = tab
                    } label: {
                        Label(tab.rawValue, systemImage: tab.icon)
                            .font(.system(size: 29, weight: .medium))
                            .frame(width: 168, height: 70)
                            .foregroundStyle(selected ? Cinema.paper : focused == tab ? Cinema.ink : Cinema.quiet)
                            .background {
                                if selected {
                                    Capsule().fill(Cinema.ink)
                                        .matchedGeometryEffect(id: "page", in: tabCapsule)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if unread > 0 {
                                    Circle().fill(Cinema.vermilion).frame(width: 13, height: 13)
                                        .padding(.top, 12).padding(.trailing, 16)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                    .buttonStyle(TVMastButton())
                    .focused($focused, equals: tab)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityValue(unread > 0 ? "\(unread) 条未读" : "")
                    .accessibilityIdentifier("tab." + tab.rawValue)
                }
            }
            .padding(9).background(Cinema.wash, in: .capsule)
            .animation(TVMotion.change(reduced), value: nav.tab)
            .focusSection()
            Spacer()
            HStack(spacing: 16) {
                if session.can("下载管理"), session.activityTools {
                    Button {
                        activity.openDownloads()
                        nav.activity()
                    } label: {
                        ZStack {
                            Circle().stroke(Cinema.line, lineWidth: 5)
                            Circle().trim(from: 0, to: activity.progress)
                                .stroke(Cinema.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .animation(TVMotion.change(reduced), value: activity.progress)
                            Text("\(activity.queue.entries.count)").font(.system(size: 25, weight: .medium))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.68).frame(width: 44)
                        }.frame(width: 53, height: 53).frame(width: 76, height: 76)
                    }
                    .buttonStyle(TVMastButton())
                    .accessibilityLabel("下载队列，\(activity.queue.entries.count) 个任务")
                    .accessibilityValue(activity.progressLabel)
                    .accessibilityIdentifier("queue.shortcut")
                }
                Button { nav.push(.account) } label: {
                    Image(systemName: "person.crop.circle").font(.system(size: 39))
                        .frame(width: 76, height: 76).background(Cinema.wash, in: .circle)
                }.buttonStyle(TVMastButton())
                .disabled(connecting)
                .accessibilityLabel("账号")
                .accessibilityIdentifier("account")
            }.frame(width: 204, alignment: .trailing)
        }.frame(height: 90)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Cinema.line).frame(height: 1).offset(y: 16).accessibilityHidden(true)
        }
    }

    private var accountPage: some View {
        VStack(alignment: .leading, spacing: 36) {
            TVBrand(width: 240)
            Text("连接与账号").font(Cinema.heading(54))
            Text(account.credentials?.username ?? "")
            Text(ServerAddress.label(session.api.baseURL)).foregroundStyle(Cinema.quiet)
            if let logoutError { Text(logoutError).foregroundStyle(Cinema.accent) }
            Button("退出登录", role: .destructive) { confirmLogout = true }
                .accessibilityIdentifier("logout")
                .confirmationDialog("退出这台 Apple TV 上的 Row 9 账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
                    Button("确认退出", role: .destructive) {
                        do { try account.logout() } catch { logoutError = "无法移除登录信息，请重试。" }
                    }
                    Button("取消", role: .cancel) {}
                }
            Button("返回") { nav.path.removeLast() }
        }
    }
}

// Keep the active page filled while the remote's focus ring travels independently.
private struct TVMastButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduced

        var body: some View {
            configuration.label
                .contentShape(Capsule())
                .overlay(Capsule().stroke(Cinema.accent, lineWidth: 5).padding(-4).opacity(focused ? 1 : 0))
                .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .animation(TVMotion.focus(reduced), value: focused)
                .animation(TVMotion.press(reduced), value: configuration.isPressed)
        }
    }
}
