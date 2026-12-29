import SwiftUI

struct TVAccountAvatar: View {
    let size: CGFloat

    var body: some View {
        Image("Row9Portrait").renderingMode(.original).resizable().scaledToFill()
            .frame(width: size, height: size)
            .background(Color(red: 0.83, green: 0.65, blue: 0.46))
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Cinema.ink.opacity(0.18), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

enum TVLayoutChoice: Hashable, Identifiable {
    case all, custom, picks, shelf(HomeShelf), search, library

    var id: String {
        switch self {
        case .all: "home.all"
        case .custom: "custom"
        case .picks: "home.picks"
        case .shelf(let shelf): "home." + shelf.rawValue
        case .search: "search"
        case .library: "library"
        }
    }

    var name: String {
        switch self {
        case .all: "发现 · 全部栏目"
        case .custom: "单独设置栏目"
        case .picks: "片库精选"
        case .shelf(let shelf): shelf.title
        case .search: TVTab.search.rawValue
        case .library: TVTab.library.rawValue
        }
    }

    var symbol: String {
        switch self {
        case .custom: "slider.horizontal.3"
        case .search: TVTab.search.icon
        case .library: TVTab.library.icon
        default: TVTab.home.icon
        }
    }
}

enum TVLayoutMode: String {
    case strip = "横排", grid = "网格", list = "列表", mixed = "分别设置"

    var symbol: String {
        switch self {
        case .strip: "rectangle.split.3x1"
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        case .mixed: "slider.horizontal.3"
        }
    }
}

struct TVLayoutOptions: Equatable {
    let home: [TVLayoutChoice]
    let main: [TVLayoutChoice]

    init(picks: Bool, shelves: [HomeShelf], search: Bool, library: Bool) {
        home = (picks ? [.picks] : []) + shelves.map(TVLayoutChoice.shelf)
        main = (home.count > 1 ? [.all, .custom] : home) + (search ? [.search] : []) + (library ? [.library] : [])
    }

    @MainActor init(_ session: CompanionSession) {
        let tabs = session.legacy ? [] : TVTab.available(in: session)
        let library = tabs.contains(.library)
        let discovery = tabs.contains(.home)
        let shelves = session.homeLayout.layout.visible.filter { shelf in
            switch shelf {
            case .saved: session.canFavorite
            case .trending: true
            default: library
            }
        }
        self.init(picks: discovery && library, shelves: discovery ? shelves : [],
                  search: tabs.contains(.search), library: library)
    }

    func mode(for choice: TVLayoutChoice, views: HomeShelfViews) -> TVLayoutMode {
        switch choice {
        case .shelf(let shelf): return views[shelf] ? .strip : .list
        case .picks: return views.picks ? .strip : .list
        default:
            let flags = home.map { mode(for: $0, views: views) == .strip }
            if !flags.contains(true) { return .list }
            return flags.contains(false) ? .mixed : .strip
        }
    }

    func toggled(_ choice: TVLayoutChoice, views: HomeShelfViews) -> HomeShelfViews {
        let posters = mode(for: choice, views: views) == .list
        var next = views
        // The account's hidden and inaccessible shelves retain their preferences.
        for item in home where choice == .all || choice == item {
            if case .shelf(let shelf) = item { next[shelf] = posters }
            else { next.picks = posters }
        }
        return next
    }
}

struct TVSettings: View {
    let session: CompanionSession
    @Environment(SessionStore.self) private var account
    @Environment(\.dismiss) private var dismiss
    @AppStorage private var searchList: Bool
    @AppStorage private var libraryList: Bool
    @FocusState private var focused: String?
    @State private var preview: TVLayoutChoice?
    @State private var custom = false
    @State private var confirmLogout = false
    @State private var logoutError: String?

    init(session: CompanionSession) {
        self.session = session
        _searchList = AppStorage(wrappedValue: false, TVListPage.search.storageKey(for: session.api))
        _libraryList = AppStorage(wrappedValue: false, TVListPage.library.storageKey(for: session.api))
    }

    var body: some View {
        let options = TVLayoutOptions(session)
        let choices = custom ? options.home : options.main
        let exit: (() -> Void)? = custom ? { back() } : nil
        let entry = choices.first?.id ?? "back"
        content(options, choices: choices)
            .buttonStyle(TVButton(zoom: false))
            .onExitCommand(perform: exit)
            .onAppear { focused = entry }
            .tvVerticalMove { direction in
                guard let last = choices.last?.id else { return nil }
                if direction == .down, focused == last { return { focused = "back" } }
                if direction == .up, focused == "back" || focused == "logout" { return { focused = last } }
                return nil
            }
            .onChange(of: focused) { _, next in
                if let item = choices.first(where: { $0.id == next }) { preview = item }
            }
            .onChange(of: custom) {
                focused = !custom && options.main.contains(.custom) ? TVLayoutChoice.custom.id : entry
            }
            .onChange(of: options) {
                if custom && options.home.count < 2 { custom = false }
                if let preview, !choices.contains(preview) { focused = entry }
            }
            .task {
                if session.canSyncHome, session.homeLayout.layout.revision == nil { await session.homeLayout.load() }
            }
    }

    private func content(_ options: TVLayoutOptions, choices: [TVLayoutChoice]) -> some View {
        let current = choices.first(where: { $0 == preview }) ?? choices.first
        return Group {
            if let current {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Spacer()
                    HStack(spacing: 95) {
                        controls(options, choices: choices)
                            .frame(width: 585, alignment: .leading)
                            .focusSection()
                        TVLayoutPreview(choice: current, options: options, mode: mode(current, options))
                    }
                    .frame(height: 680)
                    Spacer()
                    footer
                }
                .frame(width: 1690, height: 890)
            } else {
                VStack(spacing: 36) {
                    CinemaLettering(height: 70)
                    TVAccountAvatar(size: 190)
                    credentials(alignment: .center)
                    footer.padding(.top, 18)
                }.frame(maxWidth: 1200)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color(red: 0.035, green: 0.038, blue: 0.045)
                RadialGradient(colors: [Color(red: 0.50, green: 0.32, blue: 0.19).opacity(0.28), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 1160)
                RadialGradient(colors: [Color(red: 0.16, green: 0.24, blue: 0.32).opacity(0.27), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 1110)
            }.ignoresSafeArea()
        }
    }

    private var header: some View {
        HStack(spacing: 24) {
            CinemaLettering(height: 70)
            Rectangle().fill(.white.opacity(0.23)).frame(width: 1.5, height: 40).padding(.horizontal, 6)
            Text("设置").font(Cinema.heading(48)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 80)
            credentials(alignment: .trailing)
            TVAccountAvatar(size: 98)
        }
    }

    private func credentials(alignment: HorizontalAlignment) -> some View {
        let remembered = account.servers.first { $0.url == account.credentials?.serverURL }?.remembered == true
        return VStack(alignment: alignment, spacing: 8) {
            Text(account.credentials?.username ?? "").font(.system(size: 35, weight: .semibold))
            HStack(spacing: 16) {
                Text(ServerAddress.label(session.api.baseURL)).truncationMode(.middle)
                Text("·").accessibilityHidden(true)
                Text(remembered ? "保持登录" : "仅本次登录").fixedSize()
            }.font(.system(size: 25)).foregroundStyle(Cinema.quiet)
        }.lineLimit(1).minimumScaleFactor(0.8)
    }

    private var footer: some View {
        HStack(spacing: 22) {
            Button("返回", systemImage: "chevron.left", action: back)
                .focused($focused, equals: "back").accessibilityIdentifier("account.back")
            Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right") { confirmLogout = true }
                .focused($focused, equals: "logout").accessibilityIdentifier("logout")
                .confirmationDialog("退出这台 Apple TV 上的 Row 9 账号？", isPresented: $confirmLogout,
                                    titleVisibility: .visible) {
                    Button("确认退出", role: .destructive) {
                        do { try account.logout() } catch { logoutError = "无法移除登录信息，请重试。" }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("退出后会保留服务器地址和用户名。")
                }
            if let logoutError { Text(logoutError).foregroundStyle(Cinema.accent) }
        }
    }

    private func back() {
        if custom { custom = false }
        else { dismiss() }
    }

    private func mode(_ choice: TVLayoutChoice, _ options: TVLayoutOptions) -> TVLayoutMode {
        switch choice {
        case .search: searchList ? .list : .strip
        case .library: libraryList ? .list : .grid
        default: options.mode(for: choice, views: session.homeLayout.posters)
        }
    }

    private func controls(_ options: TVLayoutOptions, choices: [TVLayoutChoice]) -> some View {
        VStack(alignment: .leading, spacing: 23) {
            if custom {
                Button("发现栏目", systemImage: "chevron.left", action: back)
                    .accessibilityIdentifier("layout.back")
            } else {
                Text("显示方式").font(Cinema.heading(48)).padding(.bottom, 11)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: custom ? 8 : 14) {
                ForEach(choices) { item in
                    if !custom, !options.home.isEmpty, item == .search || (item == .library && !choices.contains(.search)) {
                        Divider().padding(.vertical, 10)
                    }
                    row(item, mode: mode(item, options)) {
                        switch item {
                        case .custom: custom = true
                        case .search: searchList.toggle()
                        case .library: libraryList.toggle()
                        default:
                            let store = session.homeLayout
                            store.setPosters(options.toggled(item, views: store.posters))
                        }
                    }
                }
            }
        }
    }

    private func row(_ item: TVLayoutChoice, mode: TVLayoutMode, action: @escaping () -> Void) -> some View {
        let link = item == .custom
        let alternative = item == .library ? "网格" : "横排"
        return Button(action: action) {
            HStack(spacing: custom ? 15 : 19) {
                if !custom { Image(systemName: item.symbol).font(.system(size: 29, weight: .medium)).frame(width: 42) }
                Text(item.name).font(.system(size: custom ? 28 : 31, weight: .medium))
                Spacer()
                if link {
                    Image(systemName: "chevron.right").font(.system(size: 24, weight: .medium)).opacity(0.65)
                } else {
                    Image(systemName: mode.symbol).font(.system(size: custom ? 22 : 25))
                    Text(mode.rawValue).font(.system(size: custom ? 25 : 27, weight: .medium)).opacity(0.81)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, custom ? 24 : 26).frame(height: custom ? 62 : 86)
        }
        .buttonStyle(TVDetailLink())
        .background(.white.opacity(link ? 0.062 : 0.088), in: .rect(cornerRadius: 15))
        .focused($focused, equals: item.id)
        .accessibilityLabel(item.name)
        .accessibilityValue(link ? "" : mode.rawValue)
        .accessibilityHint(link ? "按确定逐栏设置" : "切换到" + (mode == .list ? alternative : "列表"))
        .accessibilityIdentifier("layout." + item.id)
    }
}
