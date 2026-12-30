import SwiftUI
import UIKit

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
                    TVWorkspaceHost(api: api, account: session)
                        .id(session.workspaceID)
                        .ignoresSafeArea(.container)
                } else {
                    TVWorkspaceHost(api: nil, account: session).ignoresSafeArea(.container)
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
    typealias SubtitleUpdate = @MainActor (SubtitleTarget, SubtitleListing) -> Void

    enum Screen {
        case topic(String, [TVListFilm])
        case charts
        case detail(CompanionFilm, episode: Int? = nil, filters: ShelfFilters? = nil, origin: InboxItem? = nil)
        case file(CompanionFilm, FilmHoldings.Version, Int, Int?, backdrop: String?, SubtitleUpdate)
        case person(FilmCatalog.Credit, isTV: Bool)
        case activity(Int)
        case versions(VersionEntry)
        case confirm(DownloadPlan, TVResourceContext)
        case subtitles(SubtitleTarget, String, String, backdrop: String?, SubtitleUpdate)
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
    let remoteDial = TVRemoteDial()
    var filmTopics = TVFilmTopic.Index()
    var canvas: CGSize = .zero
    var layoutSamples = TVLayoutSamples()
    var tab: TVTab = .home
    var path: [TVRoute] = []
    var libraryRevision = 0
    let focusRoutes = TVFocusRoutes()
    let signedIn: Bool

    init(signedIn: Bool = true) { self.signedIn = signedIn }

    var focusPage: TVFocusPage {
        guard signedIn else { return .login }
        return path.last.map { .destination($0.id) } ?? .tab(tab)
    }

    func push(_ screen: TVRoute.Screen) { path.append(TVRoute(screen: screen)) }

    func activity() {
        tab = .activity
        path = []
    }
}

private struct TVRoot: View {
    let api: NastoolAPIClient?
    let account: SessionStore
    let nav: TVNavigation

    var body: some View {
        Group {
            if let api { TVWorkspace(api: api, account: account, nav: nav) }
            else { TVLogin() }
        }
        .environment(nav).environment(account)
        .tint(Cinema.accent)
    }
}

private struct TVWorkspaceHost: UIViewControllerRepresentable {
    let api: NastoolAPIClient?
    let account: SessionStore

    func makeUIViewController(context: Context) -> Controller {
        Controller(rootView: TVRoot(api: api, account: account, nav: TVNavigation(signedIn: api != nil)))
    }

    // The account is observable. Switching workspaces replaces this controller via workspaceID.
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIHostingController<TVRoot>, UIGestureRecognizerDelegate {
        private weak var homeArrow: UIPress?

        override func viewDidLoad() {
            super.viewDidLoad()
            // Observe the start of each input, declining it so the native focus engine
            // still owns the gesture, its animation and horizontal momentum.
            let observer = UITapGestureRecognizer()
            observer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            observer.allowedPressTypes = [UIPress.PressType.upArrow, .downArrow, .leftArrow, .rightArrow, .select, .menu]
                .map { NSNumber(value: $0.rawValue) }
            observer.delegate = self
            view.addGestureRecognizer(observer)
            rootView.nav.remoteDial.acceptsInput = { [weak self] in
                guard let self else { return false }
                return handlesRemote && view.window?.windowScene?.activationState == .foregroundActive
            }
            view.addGestureRecognizer(rootView.nav.remoteDial)
        }

        private var handlesRemote: Bool {
            presentedViewController == nil && !UIAccessibility.isVoiceOverRunning
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            homeArrow = nil
            rootView.nav.focusRoutes.beginInput(touch: true, enabled: handlesRemote)
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            rootView.nav.remoteDial.press(interrupt: true)
            #if DEBUG && targetEnvironment(simulator)
            let touch = TVFixture.simulateSwipe
            #else
            let touch = false
            #endif
            let isArrow = press.type == .upArrow || press.type == .downArrow
            homeArrow = isArrow && rootView.nav.focusPage == .tab(.home) ? press : nil
            rootView.nav.focusRoutes.beginInput(touch: touch, enabled: handlesRemote, homeArrow: homeArrow != nil)
            return false
        }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            let heading = context.focusHeading
            let allowed = super.shouldUpdateFocus(in: context)
            guard allowed, !heading.isEmpty, handlesRemote else { return allowed }
            let nav = rootView.nav
            if nav.remoteDial.blocksMovement,
               !heading.isDisjoint(with: [.up, .down, .left, .right]) { return false }
            let repeating = homeArrow?.phase == .stationary || homeArrow?.phase == .changed
            guard nav.focusRoutes.allows(heading, repeating: repeating) else { return false }
            return !nav.focusRoutes.handle(heading, on: nav.focusPage)
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            rootView.nav.focusRoutes.didMove(context.focusHeading)
        }
    }
}

struct TVWorkspace: View {
    let account: SessionStore
    let nav: TVNavigation
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var tabCapsule
    @State private var session: CompanionSession
    @State private var activity = TVActivityStore()
    @State private var firstActivityCover: CoverSource?
    @Environment(\.displayScale) private var scale
    @State private var connecting = true
    @State private var opened = Set<TVTab>()
    @FocusState private var accountFocused: Bool
    @State private var returningFromAccount = false
    @FocusState private var focused: TVTab?
    @FocusState private var headerFocused: Bool
    @FocusState private var queueFocused: Bool

    init(api: NastoolAPIClient, account: SessionStore, nav: TVNavigation) {
        self.nav = nav
        self.account = account
        _session = State(initialValue: CompanionSession(api: api))
    }

    private var tabs: [TVTab] { TVTab.available(in: session) }

    // Leave Back to tvOS on the active tab, and to the navigation stack on detail pages.
    private var returnToActiveTab: (() -> Void)? {
        let tab = nav.tab
        guard !connecting, nav.path.isEmpty, tabs.contains(tab), focused != tab else { return nil }
        return { focused = tab }
    }

    var body: some View {
        @Bindable var nav = nav
        NavigationStack(path: $nav.path) {
            VStack(spacing: 32) {
                header.focusSection().focused($headerFocused).zIndex(1)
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
                                    case .home:
                                        TVHome(session: session, headerFocused: headerFocused) { focused = .home }
                                    case .search:
                                        TVSearch(session: session, username: account.credentials?.username ?? "",
                                                 headerFocused: headerFocused)
                                    case .calendar: TVCalendar(session: session, headerFocused: headerFocused)
                                    case .library: TVLibrary(api: session.api, headerFocused: headerFocused)
                                    case .activity: TVActivity(headerFocused: headerFocused)
                                    }
                                }
                                .environment(\.tvFocusPage, .tab(tab))
                                .opacity(nav.tab == tab ? 1 : 0)
                                .disabled(nav.tab != tab)
                                .allowsHitTesting(nav.tab == tab)
                                .accessibilityHidden(nav.tab != tab)
                                .transformPreference(TVSpotlightArtwork.self) { path in
                                    if nav.tab != tab { path = nil }
                                }
                                .onAppear { opened.insert(tab) }
                                .transition(.opacity)
                            }
                        }
                        .animation(TVMotion.change(reduced), value: nav.tab)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .backgroundPreferenceValue(TVSpotlightArtwork.self) { frame in
                if let frame {
                    if nav.tab == .activity {
                        TVActivityBackdrop(frame: frame).ignoresSafeArea()
                    } else {
                        TVSpotlightBackdrop(frame: frame).ignoresSafeArea()
                    }
                    if nav.tab == .calendar || nav.tab == .library || nav.tab == .activity {
                        let library = nav.tab == .library
                        LinearGradient(stops: [.init(color: .black.opacity(library ? 0.6 : 0.5), location: library ? 0.48 : 0.4),
                                               .init(color: .clear, location: library ? 0.74 : 0.63)],
                                       startPoint: .leading, endPoint: .trailing).ignoresSafeArea()
                    }
                    if frame.shadeBottom {
                        LinearGradient(stops: [.init(color: .black.opacity(0.53), location: 0.39),
                                               .init(color: .clear, location: 0.65)],
                                       startPoint: .leading, endPoint: .trailing).ignoresSafeArea()
                    }
                }
            }
            .tvPage()
            .onExitCommand(perform: returnToActiveTab)
            .navigationDestination(for: TVRoute.self) { route in
                Group {
                    switch route.screen {
                    case let .topic(title, items): TVTopic(title: title, items: items)
                    case .charts: TVCharts()
                    case let .detail(film, episode, filters, origin):
                        TVDetail(film: film, episode: episode, filters: filters, origin: origin)
                    case let .file(film, file, season, episode, backdrop, update):
                        TVFileInspector(film: film, file: file, season: season, episode: episode,
                                        backdrop: backdrop, onListing: update)
                    case let .person(credit, isTV):
                        TVFilmography(credit: credit, isTV: isTV)
                    case .activity(let id): TVActivity(target: id)
                    case .versions(let entry): TVVersions(session: session, entry: entry)
                    case .confirm(let plan, let context): TVConfirmation(plan: plan, context: context)
                    case let .subtitles(target, title, file, backdrop, update):
                        TVSubtitles(session: session, target: target, title: title, file: file,
                                    backdrop: backdrop, onListing: update)
                    case .player(let target): TVPlayer(target: target)
                    case .account:
                        TVSettings(session: session)
                            .onAppear { returningFromAccount = true }
                    }
                }
                .tvPage()
                .environment(\.tvFocusPage, .destination(route.id))
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            let insets = proxy.safeAreaInsets
            return CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                          height: proxy.size.height + insets.top + insets.bottom)
        } action: { nav.canvas = $0 }
        .environment(session).environment(activity)
        #if DEBUG && targetEnvironment(simulator)
        // A simulated contact must still reach the controller when focus is outside a dial.
        .onPlayPauseCommand(perform: TVFixture.replayDial)
        #endif
        .onChange(of: activity.recent.page?.revision) {
            // Use just the first item already returned with the badge. Never fetch a feed
            // or scan a library in anticipation of a tab visit.
            guard firstActivityCover == nil, !opened.contains(.activity), session.activityTools else { return }
            if session.releaseAlerts, let alert = activity.recent.page?.releases?.first {
                firstActivityCover = TVActivityEntry.release(alert).coverSource(session: session)
            } else if let item = activity.records.first {
                firstActivityCover = .record(item, session: session)
            }
        }
        .preloadCovers(phase == .active ? [firstActivityCover].compactMap { $0 } : [],
                       pixels: nav.coverPixels(activity: true, scale: scale), framed: false, session: session)
        .prefetchPosters(phase == .active ? [firstActivityCover?.poster] : [],
                         cache: nav.artwork.cards, api: session.api)
        .onChange(of: headerFocused) { _, entered in
            guard entered, !connecting, nav.path.isEmpty else { return }
            if returningFromAccount {
                returningFromAccount = false
                accountFocused = true
            } else if tabs.contains(nav.tab) {
                focused = nav.tab
            }
        }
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
            CinemaLettering(height: 68)
                .frame(width: 204, alignment: .leading)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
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
                            .foregroundStyle(selected ? Cinema.paper : focused == tab ? Cinema.ink : Cinema.ink.opacity(0.86))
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
            .padding(9)
            .background(.black.opacity(0.32), in: .capsule)
            .background(.thinMaterial, in: .capsule)
            .overlay(Capsule().strokeBorder(.white.opacity(0.1), lineWidth: 1))
            .animation(TVMotion.change(reduced), value: nav.tab)
            .focusSection()
            Spacer()
            HStack(spacing: 16) {
                if session.can("下载管理"), session.activityTools {
                    let summary = activity.summary
                    Button {
                        activity.openDownloads()
                        nav.activity()
                    } label: {
                        ZStack {
                            Circle().stroke(Cinema.line, lineWidth: 5)
                            Circle().trim(from: 0, to: summary.fraction ?? 0)
                                .stroke(Cinema.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .animation(TVMotion.change(reduced), value: summary.fraction)
                            Text("\(activity.queue.entries.count)").font(.system(size: 25, weight: .medium))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.68).frame(width: 44)
                        }.frame(width: 53, height: 53).frame(width: 76, height: 76)
                            .background(.black.opacity(0.44), in: .circle)
                    }
                    .buttonStyle(TVMastButton())
                    .accessibilityLabel("下载队列，\(activity.queue.entries.count) 个任务")
                    .focused($queueFocused)
                    .accessibilityValue(summary.label)
                    .accessibilityIdentifier("queue.shortcut")
                    .overlay(alignment: .bottomTrailing) {
                        if queueFocused {
                            Text(summary.label).font(.system(size: 25, weight: .medium)).monospacedDigit()
                                .fixedSize().padding(.horizontal, 16).background(Cinema.paper)
                                .offset(y: 38).accessibilityHidden(true).allowsHitTesting(false)
                        }
                    }
                }
                Button { nav.push(.account) } label: {
                    TVAccountAvatar(size: 76)
                }.buttonStyle(TVMastButton())
                .focused($accountFocused)
                .disabled(connecting)
                .accessibilityLabel("账号与设置")
                .accessibilityIdentifier("account")
            }.frame(width: 204, alignment: .trailing)
        }.frame(height: 90)
    }
}

// Keep the active page filled while the remote's focus ring travels independently.
struct TVMastButton: ButtonStyle {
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
