import SwiftUI

enum VersionSheet: String, Identifiable {
    case device = "播放设备"
    case names = "完整发布名"
    case paths = "路径详情"
    case disk = "选择下载盘"
    case client = "下载器"
    case method = "完成后"
    var id: Self { self }
}

struct VersionFlow: View {
    enum Tool: String {
        case device = "播放设备", names = "完整发布名", close = "关闭"

        var symbol: String {
            switch self {
            case .device: "tv"
            case .names: "doc.text"
            case .close: "xmark"
            }
        }

        static func available(page: VersionStore.Page, hasSelection: Bool, playerVisible: Bool) -> [Tool] {
            var tools: [Tool] = []
            if !playerVisible { tools.append(.device) }
            if hasSelection && (page == .list || page == .confirm) { tools.append(.names) }
            if page != .list { tools.append(.close) }
            return tools
        }
    }

    // The presenting screen owns one review, including its picker, across cover rebuilds.
    @Bindable var store: VersionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalClass
    @AppStorage("companion.resource.full") private var full = false

    var body: some View {
        GeometryReader { viewport in
            let wide = viewport.size.width >= 680 && sizeClass == .regular && !typeSize.isAccessibilitySize
            let short = verticalClass == .compact
            HStack(alignment: .top, spacing: 0) {
                if wide {
                    rail(height: min(390, max(205, viewport.size.height * 0.42)))
                        .frame(width: min(415, viewport.size.width * 0.34))
                    Divider()
                }
                VStack(spacing: 0) {
                    if wide {
                        navigation(wide: true).padding(.horizontal, 22).padding(.vertical, 8)
                    } else {
                        cover(wide: false, height: short ? 80 : 150)
                    }
                    pages(wide: wide)
                        .padding(.horizontal, wide ? 24 : 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Cinema.paper.ignoresSafeArea())
        .foregroundStyle(Cinema.ink).tint(Cinema.accent)
        .task { await store.load() }
        .task { if !store.preferencesReady { await store.updatePreferences() } }
        .task(id: store.target) { await store.refreshLibrary(ifNeeded: true) }
        .sheet(item: $store.sheet) { panel in
            VersionPanel(store: store, panel: panel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .interactiveDismissDisabled(store.plan?.busy == true)
        .accessibilityAction(.escape) { back() }
    }

    private func back() {
        if store.page == .list { dismiss() } else { store.back() }
    }

    private func navigation(wide: Bool) -> some View {
        HStack(spacing: 12) {
            Button(action: back) {
                Image(systemName: store.page == .list ? "xmark" : "chevron.left")
                    .frame(width: 44, height: 44).versionGlass()
            }
            .accessibilityLabel(store.page == .list ? "关闭" : "返回")
            .accessibilityIdentifier("versions.back")
            .disabled(store.plan?.busy == true)
            if !wide { Spacer(minLength: 0) }
            Text(store.stage).font(wide ? Cinema.heading(26) : .headline)
                .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            navigationTools(playerVisible: wide || showsCoverPlayer)
                .disabled(store.plan?.busy == true)
        }.buttonStyle(.plain).font(.body.weight(.semibold))
    }

    private var showsCoverPlayer: Bool { verticalClass != .compact && !typeSize.isAccessibilitySize }

    @ViewBuilder private func navigationTools(playerVisible: Bool) -> some View {
        let tools = Tool.available(page: store.page, hasSelection: store.current != nil, playerVisible: playerVisible)
        if tools.count > 1 {
            Menu {
                ForEach(tools, id: \.self) { tool in
                    Button(tool.rawValue, systemImage: tool.symbol) { perform(tool) }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).versionGlass()
            }
            .accessibilityLabel("更多选项")
        } else if let tool = tools.first {
            Button { perform(tool) } label: {
                Image(systemName: tool.symbol).frame(width: 44, height: 44).versionGlass()
            }.accessibilityLabel(tool.rawValue)
        } else {
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
    }

    private func perform(_ tool: Tool) {
        switch tool {
        case .device: store.sheet = .device
        case .names: store.sheet = .names
        case .close: dismiss()
        }
    }

    private func cover(wide: Bool, height: CGFloat) -> some View {
        // Keep the image, crop and title stable across pages.
        ZStack {
            HomeAuthenticatedRemoteImage(
                path: store.backdrop ?? store.entry.poster, baseURL: store.session.api.baseURL,
                api: store.session.api, fallbackPath: store.entry.poster, framing: store.backdrop != nil ? .cover : nil
            )
            .blur(radius: store.backdrop == nil ? 16 : 0)
            .scaleEffect(store.backdrop != nil || wide || height < 100 ? 1 : 1.32, anchor: .topLeading)
            .accessibilityHidden(true)
            // On short covers, the controls and title occupy nearly the entire image.
            let shade = contrast == .increased ? 0.71 : 0.58
            LinearGradient(stops: [
                .init(color: .black.opacity(shade + 0.1), location: 0),
                .init(color: .black.opacity(shade), location: 0.22),
                .init(color: .black.opacity(wide && height > 320 ? 0.32 : shade), location: 0.36),
                .init(color: .black.opacity(shade), location: 0.52),
                .init(color: .black.opacity(0.8), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                if wide {
                    CinemaWordmark().environment(\.colorScheme, .dark).padding(20)
                } else {
                    navigation(wide: false).padding(.horizontal, 14).padding(.top, 6)
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.title).font(Cinema.heading(height < 100 ? 17 : wide ? 34 : 28))
                            .lineLimit(wide ? 3 : height < 100 ? 1 : 2).minimumScaleFactor(0.65)
                            .accessibilityIdentifier("versions.title")
                        if height >= 100 {
                            Text(
                                filmLine(
                                    store.entry.original == store.title ? nil : store.entry.original,
                                    store.entry.year, store.entry.season.map { "第 \($0) 季" },
                                    store.entry.episode.map { "第 \($0) 集" })
                            )
                            .italic().font(.subheadline).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if !wide && showsCoverPlayer { player(wide: false) }
                }.padding(.horizontal, 18).padding(.bottom, height < 100 ? 5 : 14)
            }
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .frame(height: height).clipped().contentShape(Rectangle())
        .accessibilityElement(children: .contain).accessibilityIdentifier("versions.hero")
    }

    private func player(wide: Bool) -> some View {
        let profile = store.preferences.profile
        return Button {
            store.sheet = .device
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "tv")
                Text(wide ? filmLine(profile?.device, profile?.player).filmText ?? "播放设备" : profile?.player ?? "播放设备")
                    .lineLimit(1)
                if wide {
                    Spacer()
                    Image(systemName: "chevron.right")
                }
            }.font(.footnote.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36)
                .versionGlass().frame(minHeight: 44)
        }.buttonStyle(.plain)
        .accessibilityLabel("播放设备")
        .accessibilityValue(filmLine(profile?.device, profile?.player))
    }

    private func rail(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            cover(wide: true, height: height)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if store.page != .list || !store.selected.isEmpty {
                        HStack {
                            Text(store.page == .confirm ? "本次下载" : "候选版本").font(.headline)
                            Spacer()
                            if store.canPick {
                                Button("换选") { store.pageToList() }.frame(minHeight: 44)
                            }
                        }
                    }
                    if store.page == .confirm || store.scoreFromList {
                        if let current = store.current { label(current, active: true, selectable: false) }
                    } else {
                        ForEach(store.selected) { option in
                            let active = option.id == store.current?.id
                            Button {
                                if store.page == .list { store.toggle(option) } else { store.pick(option) }
                            } label: {
                                label(option, active: active, selectable: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(store.page == .list ? "移除 \(option.group)" : "选择 \(option.group)")
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                }.padding(16)
            }
            player(wide: true).padding(16)
        }
    }

    private func label(_ x: ReleaseOption, active: Bool, selectable: Bool) -> some View {
        HStack(spacing: 9) {
            if selectable {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(active ? Cinema.accent : Cinema.quiet).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(x.group).font(.headline).foregroundStyle(Cinema.ink)
                Text(filmLine(x.sourceLabel, x.specs[.size])).font(.caption).foregroundStyle(Cinema.quiet)
                if !x.advertisedFormats.isEmpty { FilmListFormats(formats: x.advertisedFormats) }
            }
            Spacer(minLength: 0)
            Text(store.score(x).label).font(.headline).foregroundStyle(Cinema.quiet)
        }.padding(.vertical, 10).frame(minHeight: 44).contentShape(Rectangle())
    }

    @ViewBuilder private func pages(wide: Bool) -> some View {
        switch store.page {
        case .list:
            if store.loading {
                VStack(spacing: 14) {
                    CinemaLoading("正在读取搜索结果")
                    Button("返回") { dismiss() }
                        .font(.subheadline).foregroundStyle(Cinema.accent)
                        .accessibilityHint("搜索将在后台继续")
                }.padding(.top, 44)
            } else if let emptyTitle = store.emptyTitle {
                ContentUnavailableView(emptyTitle, systemImage: "magnifyingglass")
            } else if let failure = store.failure {
                ContentUnavailableView {
                    Label(failure, systemImage: "film")
                } actions: {
                    if store.canRetryLoad {
                        Button("重试") { Task { await store.load() } }
                    }
                }
            } else {
                VersionList(store: store, full: $full, wide: wide)
            }
        case .compare, .score:
            if let x = store.current {
                VersionComparison(store: store, option: x, wide: wide, sheet: $store.sheet)
            }
        case .confirm:
            if let plan = store.plan {
                VersionConfirmation(store: store, plan: plan, sheet: $store.sheet)
            }
        }
    }
}

extension View {
    @ViewBuilder func versionGlass() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.ultraThinMaterial, in: Capsule())
        }
    }
}

struct VersionAction: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).lineLimit(1).minimumScaleFactor(0.78)
                Image(systemName: symbol).accessibilityHidden(true)
            }.font(.body.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 48)
        }.buttonStyle(VersionActionStyle())
    }
}

private struct VersionActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Cinema.paper : Cinema.quiet)
            .background(enabled ? (configuration.isPressed ? Cinema.mark : Cinema.ink) : Cinema.wash, in: Capsule())
    }
}

struct VersionDock<Info: View, Action: View>: View {
    @ViewBuilder let info: () -> Info
    @ViewBuilder let action: () -> Action
    var body: some View {
        Divider()
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                info().frame(maxWidth: .infinity, alignment: .leading)
                action().layoutPriority(1)
            }
            VStack(alignment: .leading, spacing: 8) {
                info()
                action()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 10).background(Cinema.paper)
    }
}
