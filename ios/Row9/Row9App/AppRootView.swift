import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case home, subscriptions, library, downloads, search
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "发现"
        case .subscriptions: "日历"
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
                        guard !Task.isCancelled, previous == sessionStore.workspaceID, let result else { return }
                        let version = result.data.version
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
    @State private var settingsAfterProfile = false
    @State private var profileTab: AppTab?
    @State private var collections: [AppTab: CollectionPage] = [:]
    @State private var recommendations: ForYouStore
    @State private var inbox: ReviewInbox
    @State private var companion: CompanionSession
    @State private var search: GlobalSearchStore
    @State private var previousTab: AppTab = .home
    @State private var presentingSearch = false
    @State private var notification: NoticeRoute?
    @FocusState private var searchFocused: Bool
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var scenePhase

    private var showPlayback: Bool {
        companion.canViewPlayback && !companion.playback.sessions.isEmpty
    }

    init(api: NastoolAPIClient, username: String) {
        self.api = api
        _recommendations = State(initialValue: ForYouStore(api: api))
        _inbox = State(initialValue: ReviewInbox(api: api, username: username))
        let session = CompanionSession(api: api)
        _companion = State(initialValue: session)
        _search = State(initialValue: GlobalSearchStore(session: session, username: username))
    }

    var body: some View {
        tabs
            .environment(companion)
            .focusedSceneValue(\.workspaceTab, $selected)
            .onChange(of: selected) { previous, current in
                if current == .search {
                    previousTab = previous
                    if #unavailable(iOS 26.0) { presentingSearch = true }
                } else if previous == .search {
                    searchFocused = false
                    presentingSearch = false
                }
            }
            .background(Cinema.paper.ignoresSafeArea())
            .onOpenURL { NoticeRouter.shared.openLive($0) }
            .onChange(of: NoticeRouter.shared.pending, initial: true) { _, route in
                guard let route else { return }
                settings = false
                settingsAfterProfile = false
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
            }
            .task(id: scenePhase == .active && companion.hasInbox) {
                guard scenePhase == .active else { return }
                while companion.hasInbox && !Task.isCancelled {
                    await companion.syncBadge()
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                }
            }
            .task(id: scenePhase == .active && companion.canViewPlayback) {
                guard scenePhase == .active, companion.canViewPlayback else { return }
                await companion.playback.load()
            }
            .task(id: scenePhase == .active && showPlayback) {
                while scenePhase == .active && showPlayback && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    await companion.playback.load(ifStale: true)
                }
            }
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 26.0, *), !companion.legacy {
            modernTabs
                .tabViewSearchActivation(.searchTabSelection)
        } else if #available(iOS 18.0, *) {
            modernTabs
        } else {
            TabView(selection: $selected) {
                ForEach(AppTab.allCases) { tab in
                    tabContent(tab)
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

    @available(iOS 18.0, *)
    private var modernTabs: some View {
        TabView(selection: $selected) {
            ForEach(AppTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab,
                    role: tab == .search && !companion.legacy ? .search : nil) {
                    tabContent(tab)
                }
                .badge(tab == .downloads ? companion.unread : 0)
                .accessibilityIdentifier("tab." + tab.rawValue)
            }
        }
    }

    @ViewBuilder private func tabContent(_ tab: AppTab) -> some View {
        if tab != .search || companion.legacy {
            tabRoot(tab)
        } else if #available(iOS 26.0, *) {
            tabRoot(tab)
                .searchable(text: $search.text, isPresented: $presentingSearch,
                            placement: widthClass == .regular ? .navigationBarDrawer(displayMode: .always) : .automatic,
                            prompt: Text(search.prompt))
                .searchPresentationToolbarBehavior(.avoidHidingContent)
                .searchFocused($searchFocused)
                .task(id: selected) {
                    guard selected == .search, widthClass == .regular else { return }
                    presentingSearch = true
                    searchFocused = true
                }
                .onSubmit(of: .search) { search.remember() }
        } else {
            tabRoot(tab)
                .searchable(text: $search.text, isPresented: $presentingSearch,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: Text(search.prompt))
                .onSubmit(of: .search) { search.remember() }
                .onChange(of: presentingSearch) {
                    if !presentingSearch && selected == .search {
                        search.reset()
                        selected = previousTab
                    }
                }
        }
    }

    private func tabRoot(_ tab: AppTab) -> some View {
        NavigationStack {
            page(tab)
                .background(Cinema.paper)
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(item: $collections[tab]) { page in
                    switch page {
                    case .watchLater: WatchLaterPage(session: companion)
                    case .favorites: FavoritesPage(session: companion)
                    }
                }
                .toolbar {
                    if tab == .search, widthClass == .regular, !companion.legacy {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消", role: .cancel) {
                                search.reset()
                                selected = previousTab
                            }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarLeading) { CinemaLettering(height: 36) }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarLeading) { CinemaLettering(height: 36) }
                    }
                    if tab == .home && companion.initialConnectionIssue == nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            TonightButton(store: recommendations, api: api)
                        }
                    }
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarTrailing) { profileMenu(for: tab) }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarTrailing) { profileMenu(for: tab) }
                    }
                }
        }
    }

    private func profileMenu(for tab: AppTab) -> some View {
        Button {
            profileTab = tab
        } label: {
            // iOS 27 clips taller portraits while the toolbar menu closes.
            Image("Row9Portrait").renderingMode(.original).resizable().scaledToFill()
                .frame(width: 36, height: 36)
                .background(Color(red: 0.83, green: 0.65, blue: 0.46))
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Cinema.ink.opacity(0.14), lineWidth: 0.5))
                .frame(width: 44, height: 44)
                .overlay(alignment: .bottomTrailing) {
                    if showPlayback { PlaybackBadge(playing: companion.playback.isPlaying) }
                }
                .contentShape(Rectangle())
        }
        // Keep the full hit area and the original toolbar inset on every tab.
        .buttonStyle(.plain)
        .fixedSize()
        .padding(.horizontal, 6)
        .accessibilityIdentifier("\(tab.rawValue).profile")
        .accessibilityLabel("99 个人菜单")
        .accessibilityValue(showPlayback ? (companion.playback.isPlaying ? "正在播放" : "已暂停") : "")
        .popover(isPresented: Binding(
            get: { profileTab == tab },
            set: { if !$0 { profileTab = nil } }
        ), arrowEdge: .top) {
            let content = profileContent(for: tab)
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }
            }
            .frame(width: showPlayback ? 300 : 186)
            .presentationBackground(Cinema.surface)
            .presentationCompactAdaptation(.popover)
            .onDisappear {
                // Wait for the profile popover to release the presenting controller.
                if settingsAfterProfile {
                    settingsAfterProfile = false
                    settings = true
                }
            }
            .task {
                if companion.canViewPlayback { await companion.playback.load(ifStale: true) }
            }
        }
    }

    private func profileContent(for tab: AppTab) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showPlayback {
                PlaybackMenu(sessions: companion.playback.sessions, api: api)
                Divider().padding(.bottom, 4)
            }
            if companion.canWatchLater {
                Button("我的待播", systemImage: "text.badge.plus") {
                    profileTab = nil
                    collections[tab] = .watchLater
                }
                .accessibilityIdentifier("\(tab.rawValue).watchLater")
            }
            if companion.canFavorite {
                Button("我的收藏", systemImage: "heart") {
                    profileTab = nil
                    collections[tab] = .favorites
                }
                .accessibilityIdentifier("\(tab.rawValue).favorites")
            }
            if companion.canWatchLater || companion.canFavorite { Divider().padding(.vertical, 4) }
            Button("设置", systemImage: "slider.horizontal.3") {
                settingsAfterProfile = true
                profileTab = nil
            }
            .accessibilityIdentifier("workspace.settings")
        }
        .buttonStyle(ProfileActionStyle())
        .foregroundStyle(Cinema.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private struct ProfileActionStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.body)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
        }
    }

    @ViewBuilder private func page(_ tab: AppTab) -> some View {
        if tab != .home && tab != .subscriptions && !companion.legacy && companion.permissions == nil {
            if let issue = companion.initialConnectionIssue {
                ServerUnavailableView(issue: issue)
            } else if let message = companion.connectionError {
                ContentUnavailableView {
                    Label("无法连接服务", systemImage: "exclamationmark.icloud")
                } description: {
                    Text(message)
                } actions: {
                    Button("重新连接") { Task { await companion.connect() } }
                        .disabled(companion.isConnecting)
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
        case .subscriptions:
            SubscriptionsView(api: api, imageBaseURL: api.baseURL, companion: companion)
        case .search:
            if companion.permissions == nil {
                VStack(spacing: 0) {
                    CompanionHeader(title: "搜索") { EmptyView() }
                    SearchView(api: api, imageBaseURL: api.baseURL, isActive: selected == .search)
                }
            } else if !search.sources.isEmpty {
                GlobalSearchView(store: search) { searchFocused = false }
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
