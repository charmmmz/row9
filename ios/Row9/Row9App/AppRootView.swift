import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case home, subscriptions, search, library, downloads
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "发现"
        case .subscriptions: "追更"
        case .search: "搜索"
        case .library: "片库"
        case .downloads: "动态"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "safari"
        case .subscriptions: "calendar"
        case .search: "magnifyingglass"
        case .library: "books.vertical"
        case .downloads: "tray"
        }
    }
}

struct AppRootView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewingVersion: String?
    @AppStorage("row9.appearance") private var appearance = "system"

    var body: some View {
        Group {
            if let api = sessionStore.apiClient, let user = sessionStore.credentials?.username {
                CinemaWorkspace(api: api, username: user)
                    .id(sessionStore.workspaceID)
                    .task(id: scenePhase) {
                        guard scenePhase == .active else { return }
                        let previous = sessionStore.workspaceID
                        let result: ViewingStatus? = try? await api.postForm(path: "/api/v1/mobile/viewing")
                        guard !Task.isCancelled, previous == sessionStore.workspaceID else { return }
                        let version = result?.data.version
                        if let old = viewingVersion, old != version {
                            sessionStore.refreshWorkspace()
                        }
                        viewingVersion = version
                    }
            } else {
                LoginView()
            }
        }
        .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
        .tint(Cinema.accent)
        .alert("跨端待播", isPresented: Binding(
            get: { sessionStore.viewingWarning != nil },
            set: { if !$0 { sessionStore.viewingWarning = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: { Text(sessionStore.viewingWarning ?? "") }
    }

    private struct ViewingStatus: Decodable {
        struct Profile: Decodable { let version: String }
        let data: Profile
    }
}

private struct CinemaWorkspace: View {
    private enum CollectionPage: Hashable { case watchLater, favorites }

    let api: NastoolAPIClient
    @State private var selected: AppTab = .home
    @State private var settings = false
    @State private var collection: CollectionPage?
    @State private var recommendations: ForYouStore
    @State private var inbox: ReviewInbox
    @State private var companion: CompanionSession
    @State private var notification: NoticeRoute?
    @Environment(\.scenePhase) private var scenePhase

    init(api: NastoolAPIClient, username: String) {
        self.api = api
        _recommendations = State(initialValue: ForYouStore(api: api))
        _inbox = State(initialValue: ReviewInbox(api: api, username: username))
        _companion = State(initialValue: CompanionSession(api: api))
    }

    var body: some View {
        tabs
            .environment(companion)
            .focusedSceneValue(\.workspaceTab, $selected)
            .background(Cinema.paper.ignoresSafeArea())
            .onOpenURL { NoticeRouter.shared.openLive($0) }
            .onChange(of: NoticeRouter.shared.pending, initial: true) { _, route in
                guard let route else { return }
                settings = false
                selected = .downloads
                notification = route.inboxOnly ? nil : route
                NoticeRouter.shared.pending = nil
            }
            .sheet(item: $notification) { route in
                NoticeDestination(route: route, session: companion)
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Cinema.paper)
            }
            .sheet(isPresented: $settings) {
                SettingsView()
                    .environment(companion)
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Cinema.paper)
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await companion.connect()
                if companion.legacy { await inbox.load() }
                while companion.hasInbox && !Task.isCancelled {
                    await companion.syncBadge()
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                }
            }
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selected) {
                ForEach(AppTab.allCases) { tab in
                    Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                        tabRoot(tab)
                    }
                    .badge(tab == .downloads ? companion.unread : 0)
                    .accessibilityIdentifier("tab." + tab.rawValue)
                }
            }
        } else {
            TabView(selection: $selected) {
                ForEach(AppTab.allCases) { tab in
                    tabRoot(tab)
                        .tabItem {
                            Label(tab.title, systemImage: tab.systemImage)
                                .accessibilityIdentifier("tab." + tab.rawValue)
                        }
                        .badge(tab == .downloads ? companion.unread : 0)
                        .tag(tab)
                }
            }
        }
    }

    private func tabRoot(_ tab: AppTab) -> some View {
        NavigationStack {
            page(tab)
                .background(Cinema.paper)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarLeading) { wordmark(for: tab) }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarLeading) { wordmark(for: tab) }
                    }
                    if tab == .home {
                        ToolbarItem(placement: .topBarTrailing) {
                            TonightButton(store: recommendations, api: api)
                        }
                        if #available(iOS 26.0, *) {
                            ToolbarItem(placement: .topBarTrailing) { profileMenu }
                                .sharedBackgroundVisibility(.hidden)
                        } else {
                            ToolbarItem(placement: .topBarTrailing) { profileMenu }
                        }
                    } else {
                        ToolbarItem(placement: .topBarTrailing) { settingsButton }
                    }
                }
        }
    }

    @ViewBuilder private func wordmark(for tab: AppTab) -> some View {
        if tab == .home { CinemaLettering(height: 36) }
        else { CinemaWordmark() }
    }

    private var settingsButton: some View {
        Button("设置", systemImage: "slider.horizontal.3") { settings = true }
            .accessibilityIdentifier("workspace.settings")
    }

    private var profileMenu: some View {
        Menu {
            if companion.canWatchLater {
                Button("我的待播", systemImage: "text.badge.plus") { collection = .watchLater }
                    .accessibilityIdentifier("home.watchLater")
            }
            if companion.canFavorite {
                Button("我的收藏", systemImage: "heart") { collection = .favorites }
                    .accessibilityIdentifier("home.favorites")
            }
            if companion.canWatchLater || companion.canFavorite { Divider() }
            settingsButton
        } label: {
            Image("Row9Portrait").renderingMode(.original).resizable().scaledToFill()
                .frame(width: 40, height: 40)
                .background(Color(red: 0.83, green: 0.65, blue: 0.46))
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Cinema.ink.opacity(0.14), lineWidth: 0.5))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("home.profile")
        .accessibilityLabel("99 个人菜单")
    }

    @ViewBuilder private func page(_ tab: AppTab) -> some View {
        if tab != .home && tab != .subscriptions && !companion.legacy && companion.permissions == nil {
            if let message = companion.connectionError {
                ContentUnavailableView {
                    Label("无法连接服务", systemImage: "exclamationmark.icloud")
                } description: {
                    Text(message)
                } actions: {
                    Button("重新连接") { Task { await companion.connect(); await companion.syncBadge() } }
                }
            } else {
                CinemaLoading("正在连接服务")
            }
        } else {
            workspacePage(tab)
        }
    }

    @ViewBuilder private func workspacePage(_ tab: AppTab) -> some View {
        switch tab {
        case .home:
            HomeView(api: api, imageBaseURL: api.baseURL, recommendations: recommendations)
                .navigationDestination(item: $collection) { page in
                    switch page {
                    case .watchLater: WatchLaterPage(session: companion)
                    case .favorites: FavoritesPage(session: companion)
                    }
                }
        case .subscriptions:
            SubscriptionsView(api: api, imageBaseURL: api.baseURL, companion: companion)
        case .search:
            if companion.permissions == nil {
                VStack(spacing: 0) {
                    CompanionHeader(title: "搜索") { EmptyView() }
                    SearchView(api: api, imageBaseURL: api.baseURL, isActive: selected == .search)
                }
            } else if companion.can("资源搜索") || (companion.unifiedSearch && companion.can("我的媒体库")) {
                FilmBrowser(session: companion, library: false)
            } else {
                ContentUnavailableView("没有搜索权限", systemImage: "lock")
            }
        case .library:
            if companion.permissions == nil {
                LibraryShelf(api: api, store: recommendations)
            } else if companion.can("我的媒体库") {
                FilmBrowser(session: companion, library: true)
            } else {
                ContentUnavailableView("没有片库权限", systemImage: "lock")
            }
        case .downloads:
            if companion.permissions == nil {
                DownloadsView(api: api, imageBaseURL: api.baseURL, inbox: inbox)
            } else if companion.hasInbox {
                ActivityInbox(session: companion, review: inbox)
            } else {
                ContentUnavailableView("没有动态权限", systemImage: "lock")
            }
        }
    }
}

extension FocusedValues {
    @Entry var workspaceTab: Binding<AppTab>?
}

struct WorkspaceCommands: Commands {
    @FocusedBinding(\.workspaceTab) private var selected

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("搜索影片") { selected = .search }
                .keyboardShortcut(KeyboardShortcut("k", modifiers: .command))
                .disabled(selected == nil)
        }
    }
}

#Preview {
    AppRootView()
        .environment(SessionStore(credentialStore: VolatileCredentialStore()))
}
