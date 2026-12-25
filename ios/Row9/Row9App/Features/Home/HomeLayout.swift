import SwiftUI

enum HomeShelf: String, CaseIterable, Codable {
    case resume = "continue"
    case festival, recent, trending
    case similar = "because_watched"
    case rated = "high_rated"
    case saved

    var title: String {
        switch self {
        case .resume: "继续观看"
        case .festival: "本周影展"
        case .recent: "最近入库"
        case .trending: "本周热门"
        case .similar: "同类影片"
        case .rated: "高分电影"
        case .saved: "我的收藏"
        }
    }
}

struct HomeLayout: Codable, Equatable {
    var order = HomeShelf.allCases
    var hidden: Set<HomeShelf> = []
    var revision: String?

    var visible: [HomeShelf] { order.filter { !hidden.contains($0) } }
    var complete: Bool { order.count == HomeShelf.allCases.count && Set(order) == Set(HomeShelf.allCases) }

    mutating func move(_ item: HomeShelf, by step: Int) {
        guard let index = order.firstIndex(of: item), order.indices.contains(index + step) else { return }
        order.swapAt(index, index + step)
    }
}

enum HomeDensity: String, CaseIterable {
    case spacious, standard, compact

    var title: String {
        switch self {
        case .spacious: "宽松"
        case .standard: "标准"
        case .compact: "紧凑"
        }
    }

    var width: CGFloat {
        switch self {
        case .spacious: 150
        case .standard: 112
        case .compact: 84
        }
    }
}

struct HomePosterMetrics: DynamicProperty {
    // SwiftUI rounds scaled lengths to pixels. Scaling a single point loses precision.
    @ScaledMetric(relativeTo: .subheadline) private var standardWidth = HomeDensity.standard.width

    func width(_ base: CGFloat) -> CGFloat {
        base * max(1, standardWidth / HomeDensity.standard.width)
    }
}

@MainActor @Observable
final class HomeLayoutStore {
    private let api: NastoolAPIClient
    private let defaults: UserDefaults
    private(set) var layout = HomeLayout()
    private(set) var loading = false
    private(set) var saving = false
    private(set) var loadFailed = false

    init(api: NastoolAPIClient, defaults: UserDefaults = .standard) {
        self.api = api
        self.defaults = defaults
        if let key = api.homeLayoutKey, let data = defaults.data(forKey: key),
           let cached = try? JSONDecoder().decode(HomeLayout.self, from: data), cached.complete {
            layout = cached
        }
    }

    private func apply(_ value: HomeLayout) {
        layout = value
        guard let key = api.homeLayoutKey else { return }
        // A cached layout can be displayed immediately but cannot authorize a write.
        let cache = HomeLayout(order: value.order, hidden: value.hidden)
        defaults.set(try? JSONEncoder().encode(cache), forKey: key)
    }

    func load() async {
        guard !loading, !saving else { return }
        loading = true
        loadFailed = false
        defer { loading = false }
        do {
            let response: HomeLayout = try await api.companion("discover/layout")
            try Task.checkCancellation()
            guard response.complete, response.revision != nil else { loadFailed = true; return }
            apply(response)
        } catch {
            loadFailed = !Task.isCancelled && !error.isRequestCancellation
        }
    }

    func save(_ draft: HomeLayout, sync: Bool) async throws {
        guard draft.complete, !loading, !saving else { throw URLError(.badServerResponse) }
        guard sync else { apply(draft); return }
        guard let revision = layout.revision, !loadFailed else { throw URLError(.badServerResponse) }
        saving = true
        defer { saving = false }
        let response: HomeLayout = try await api.companion("discover/layout", body: [
            "order": draft.order.map(\.rawValue), "hidden": draft.hidden.map(\.rawValue).sorted(),
            "revision": revision,
        ])
        guard response.complete, response.revision == revision else { throw URLError(.badServerResponse) }
        apply(response)
    }
}

struct HomeCustomization: View {
    let store: HomeLayoutStore
    let sync: Bool
    @Binding var density: HomeDensity
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if sync && (store.loading || store.loadFailed || store.layout.revision == nil) {
                    if store.loadFailed {
                        ServerNotice(message: "无法读取首页设置") { await store.load() }.padding()
                    } else {
                        CinemaLoading("正在读取首页设置")
                    }
                } else {
                    HomeLayoutEditor(store: store, sync: sync, density: $density,
                                     draft: store.layout, draftDensity: density)
                }
            }
            .navigationTitle("定制首页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(store.saving)
                }
            }
        }
        .interactiveDismissDisabled(store.saving)
        .tint(Cinema.accent)
        .task {
            if sync && store.layout.revision == nil && !store.loadFailed { await store.load() }
        }
    }
}

private struct HomeLayoutEditor: View {
    let store: HomeLayoutStore
    let sync: Bool
    @Binding var density: HomeDensity
    @State var draft: HomeLayout
    @State var draftDensity: HomeDensity
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                ForEach(draft.order, id: \.self) { shelf in
                    HStack(spacing: 0) {
                        let hidden = draft.hidden.contains(shelf)
                        Text(shelf.title).foregroundStyle(hidden ? .secondary : .primary)
                        Spacer(minLength: 4)
                        moveButton(shelf, up: true)
                        moveButton(shelf, up: false)
                        Button {
                            if hidden { draft.hidden.remove(shelf) } else { draft.hidden.insert(shelf) }
                        } label: {
                            Image(systemName: hidden ? "eye.slash" : "eye")
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel((hidden ? "显示" : "隐藏") + shelf.title)
                    }.buttonStyle(.borderless)
                }
            } header: {
                Text("首页栏目")
            } footer: {
                Text(sync ? "栏目顺序和显示设置与同一账号的 Web 端同步。没有内容的栏目自动隐藏。"
                          : "当前服务器不支持同步，栏目设置保存在本机。没有内容的栏目自动隐藏。")
            }
            Section {
                Picker("海报密度", selection: $draftDensity) {
                    ForEach(HomeDensity.allCases, id: \.self) { density in
                        Text(density.title).tag(density)
                    }
                }.pickerStyle(.segmented)
            } header: {
                Text("海报密度")
            } footer: {
                Text("仅影响本机首页的海报视图。")
            }
            Button("恢复默认") {
                draft = HomeLayout()
                draftDensity = .standard
            }
        }
        .disabled(store.saving)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    if store.saving { CinemaLoading("正在保存首页设置", iconOnly: true) }
                    else { Text("完成") }
                }.disabled(store.saving)
            }
        }
        .alert("首页设置未保存", isPresented: $failed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请检查连接后重新保存。如果观看账号已变更，请下拉刷新首页再试。")
        }
    }

    private func save() async {
        do {
            if draft.hidden != store.layout.hidden || draft.order != store.layout.order {
                try await store.save(draft, sync: sync)
            }
            density = draftDensity
            dismiss()
        } catch { failed = true }
    }

    private func moveButton(_ shelf: HomeShelf, up: Bool) -> some View {
        Button { draft.move(shelf, by: up ? -1 : 1) } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel((up ? "上移" : "下移") + shelf.title)
        .disabled(shelf == (up ? draft.order.first : draft.order.last))
    }
}
