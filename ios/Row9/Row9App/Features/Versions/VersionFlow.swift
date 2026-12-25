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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalClass
    @AppStorage("companion.resource.full") private var full = false
    @State private var store: VersionStore
    @State private var sheet: VersionSheet?
    @Namespace private var movement

    init(session: CompanionSession, entry: VersionEntry) {
        _store = State(initialValue: VersionStore(session: session, entry: entry))
    }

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
                        .animation(reduceMotion ? nil : .snappy(duration: 0.4), value: store.page)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Cinema.paper.ignoresSafeArea())
        .foregroundStyle(Cinema.ink).tint(Cinema.accent)
        .task { await store.load() }
        .task { await store.updatePreferences() }
        .task(id: store.target) { await store.refreshLibrary() }
        .sheet(item: $sheet) { panel in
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
                .contentTransition(.opacity)
            Spacer(minLength: 0)
            Menu {
                Button("播放设备", systemImage: "tv") { sheet = .device }
                if store.current != nil {
                    Button("完整发布名", systemImage: "doc.text") { sheet = .names }
                }
                if store.page != .list {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).versionGlass()
            }
            .disabled(store.plan?.busy == true)
            .accessibilityLabel("更多选项")
        }.buttonStyle(.plain).font(.body.weight(.semibold))
    }

    private func cover(wide: Bool, height: CGFloat) -> some View {
        // Keep the image, crop and title outside the page switch and its animation transaction.
        ZStack {
            HomeAuthenticatedRemoteImage(
                path: store.backdrop ?? store.entry.poster, baseURL: store.session.api.baseURL,
                api: store.session.api, fallbackPath: store.entry.poster, framing: store.backdrop != nil ? .cover : nil
            )
            .blur(radius: store.backdrop == nil ? 16 : 0)
            .scaleEffect(store.backdrop != nil || wide || height < 100 ? 1 : 1.32, anchor: .topLeading)
            .accessibilityHidden(true)
            LinearGradient(
                colors: [.black.opacity(0.55), .black.opacity(0.1), .black.opacity(0.8)],
                startPoint: .top, endPoint: .bottom)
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
                            .italic().font(.subheadline).lineLimit(1).opacity(0.88)
                        }
                    }
                    Spacer(minLength: 0)
                    if !wide && height >= 100 && !typeSize.isAccessibilitySize { player(wide: false) }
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
            sheet = .device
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
    }

    private func rail(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            cover(wide: true, height: height)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(store.page == .confirm ? "本次下载" : "候选版本").font(.headline)
                        Spacer()
                        if store.canPick {
                            Button("换选") { store.pageToList() }.frame(minHeight: 44)
                        }
                    }
                    if store.page == .confirm || store.scoreFromList {
                        if let current = store.current { label(current, active: true) }
                    } else {
                        ForEach(store.selected) { option in
                            Button {
                                if store.page == .list { store.toggle(option) } else { store.pick(option) }
                            } label: {
                                label(option, active: option.id == store.current?.id)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(store.page == .list ? "移除 \(option.group)" : "选择 \(option.group)")
                        }
                        if store.selected.isEmpty { Text("从右侧选择最多两个版本").foregroundStyle(Cinema.quiet) }
                    }
                }.padding(16)
            }
            player(wide: true).padding(16)
        }.background(Cinema.wash)
    }

    private func label(_ x: ReleaseOption, active: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(active ? Cinema.accent : Cinema.quiet)
            VStack(alignment: .leading, spacing: 4) {
                Text(x.group).font(.headline)
                Text(filmLine(x.sourceLabel, x.specs[.size])).font(.caption).foregroundStyle(Cinema.quiet)
                if !x.advertisedFormats.isEmpty { FilmListFormats(formats: x.advertisedFormats) }
            }
            Spacer(minLength: 0)
            Text(store.score(x).label).font(.headline).foregroundStyle(active ? Cinema.accent : Cinema.quiet)
        }.padding(12).background(active ? Cinema.surface : .clear, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private func pages(wide: Bool) -> some View {
        switch store.page {
        case .list:
            if store.loading {
                VStack(spacing: 14) {
                    CinemaLoading("正在读取搜索结果")
                    Button("返回，搜索将在后台继续") { dismiss() }
                        .font(.subheadline).foregroundStyle(Cinema.accent)
                }.padding(.top, 44)
            } else if let failure = store.failure {
                ContentUnavailableView {
                    Label("资源暂不可用", systemImage: "film")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重新读取") { Task { await store.load() } }
                }
            } else {
                VersionList(store: store, full: $full)
            }
        case .compare, .score:
            if let x = store.current {
                VersionComparison(store: store, option: x, wide: wide, movement: movement, sheet: $sheet)
            }
        case .confirm:
            if let plan = store.plan {
                VersionConfirmation(store: store, plan: plan, movement: movement, sheet: $sheet)
            }
        }
    }
}

// Let shared elements clear the page before the new labels fade in.
struct VersionReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var visible = false

    func body(content: Content) -> some View {
        content.opacity(reduced || visible ? 1 : 0)
            .onAppear {
                withAnimation(reduced ? nil : .easeOut(duration: 0.16).delay(0.18)) { visible = true }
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
                Image(systemName: symbol)
            }.font(.subheadline.weight(.semibold)).padding(.horizontal, 18).frame(minHeight: 46)
                .foregroundStyle(Cinema.paper).background(Cinema.ink, in: Capsule())
        }.buttonStyle(.plain)
    }
}

struct VersionDock<Info: View, Action: View>: View {
    @ViewBuilder let info: () -> Info
    @ViewBuilder let action: () -> Action
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        Divider()
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            info().frame(maxWidth: .infinity, alignment: .leading)
            action().layoutPriority(1)
        }.padding(.vertical, 10).background(Cinema.paper)
    }
}
