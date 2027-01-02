import SwiftUI

struct GlobalSearchView: View {
    @Bindable var store: GlobalSearchStore
    let hideKeyboard: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.isSearching) private var isSearching
    @State private var selection: SearchHit.ID?
    @State private var resourceHistory = false
    @State private var clearing = false

    private var session: CompanionSession { store.session }

    var body: some View {
        let request = store.request
        Group {
            if request.term.isEmpty {
                recentSearches
            } else {
                results(request)
            }
        }
        .foregroundStyle(Cinema.ink)
        .background(Cinema.paper)
        .task(id: request) { await store.search() }
        .onChange(of: request.term) { selection = nil }
        .onChange(of: store.scope) { hideKeyboard() }
        .onChange(of: store.provider) { hideKeyboard() }
        .onChange(of: request.sources) {
            if let scope = store.scope, !store.sources.contains(scope) { store.scope = nil }
            if !session.can("资源搜索") { resourceHistory = false }
        }
        .onChange(of: store.mediaType) { hideKeyboard() }
        .onChange(of: session.changes) { Task { await store.refresh() } }
        .onChange(of: session.revision) { Task { await store.load(.activity) } }
        .sheet(isPresented: $resourceHistory) {
            ResourceWorkspace(session: session, film: nil)
        }
    }

    private var recentSearches: some View {
        VStack(spacing: 0) {
            HStack {
                if !store.recent.isEmpty {
                    Text("最近搜索").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 8)
                recentActions
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 20).padding(.top, 12)

            ScrollView {
                recentTerms
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
            }
            .safeAreaPadding(.bottom, searchBarClearance)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // On compact screens the floating search field overlaps the last row above the keyboard.
    private var searchBarClearance: CGFloat {
        if #available(iOS 26.0, *), widthClass == .compact, isSearching { return 60 }
        return 0
    }

    private var recentActions: some View {
        HStack(spacing: 6) {
            if session.can("资源搜索") {
                Button {
                    hideKeyboard()
                    resourceHistory = true
                } label: {
                    recentIcon("clock.arrow.circlepath", color: Cinema.ink)
                }
                .accessibilityLabel("资源搜索历史")
                .accessibilityIdentifier("search.resourceHistory")
            }
            if !store.recent.isEmpty {
                Button { clearing = true } label: {
                    recentIcon("trash", color: Cinema.accent)
                }
                .accessibilityLabel("清除最近搜索")
                .accessibilityIdentifier("search.clearRecent")
                .confirmationDialog("清除最近搜索？", isPresented: $clearing, titleVisibility: .visible) {
                    Button("清除最近搜索", role: .destructive) { store.clearRecent() }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func recentIcon(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol).foregroundStyle(color)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var recentTerms: some View {
        VStack(alignment: .leading, spacing: 0) {
            CinemaHistoryRows(items: store.recent, id: \.self, preview: 4) { word in
                HStack(spacing: 0) {
                    Button {
                        store.text = word
                        store.remember()
                        hideKeyboard()
                    } label: {
                        Text(word)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    Button {
                        store.removeRecent(word)
                    } label: {
                        Image(systemName: "xmark").font(.footnote).foregroundStyle(Cinema.quiet)
                            .frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityHidden(true)
                    }.accessibilityLabel("删除最近搜索，\(word)")
                }.buttonStyle(.plain)
            }
        }
    }

    private var filters: some View {
        let scope = Picker("搜索范围", selection: $store.scope) {
            Text("全部").tag(nil as SearchSource?)
            ForEach(store.sources, id: \.self) { source in
                Text(source.rawValue).tag(Optional(source))
            }
        }
        return Group {
            if store.sources.count > 1, typeSize.isAccessibilitySize {
                let menu = scope.pickerStyle(.menu).fixedSize()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { menu; Spacer(); filterMenus }
                    VStack(alignment: .leading, spacing: 4) { menu; filterMenus }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(spacing: 8) {
                    if store.sources.count > 1 { scope.pickerStyle(.segmented) }
                    else { Spacer() }
                    filterMenus
                }
            }
        }.padding(.leading, 20).padding(.trailing, 10).padding(.top, 6)
    }

    private var filterMenus: some View {
        HStack(spacing: 8) {
            if store.request.visible.contains(.online) {
                Menu {
                    Picker("在线来源", selection: $store.provider) {
                        ForEach(FilmSearchProvider.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.provider.title).font(.subheadline.weight(.medium))
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .fixedSize().frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("在线来源")
                .accessibilityValue(store.provider.title)
                .accessibilityIdentifier("search.provider")
            }
            Menu {
                Picker("影视类型", selection: $store.mediaType) {
                    Text("全部").tag("")
                    Text("电影").tag("MOV")
                    Text("剧集").tag("TV")
                }
            } label: {
                HStack(spacing: 4) {
                    if !store.mediaType.isEmpty {
                        Text(store.mediaType == "MOV" ? "电影" : "剧集").font(.caption)
                    }
                    Image(systemName: store.mediaType.isEmpty
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }.frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("影视类型")
            .accessibilityValue(store.mediaType.isEmpty ? "全部" : store.mediaType == "MOV" ? "电影" : "剧集")
        }
    }

    private func results(_ request: GlobalSearchStore.Request) -> some View {
        let sections = (store.pending ? [] : request.visible).map { source in
            SectionData(source: source, group: store.groups[source], hits: store.filtered(source),
                        limited: request.visible.count > 1)
        }
        let items = sections.flatMap(\.hits)
        let feedback = store.feedback
        let waiting = store.pending || sections.contains { $0.group == nil || $0.group?.loading == .initial }
        return CompanionColumns(items: items, selected: $selection, compactSheet: true) { current in
            VStack(spacing: 0) {
                filters
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(sections) { section in
                            groupView(section, current: current)
                        }
                        if waiting {
                            CinemaLoading("正在搜索").frame(maxWidth: .infinity).padding()
                        } else if !feedback.isEmpty {
                            ForEach(feedback) { issue in
                                let label = issue.label(visibleCount: request.visible.count)
                                if issue.retryable {
                                    ServerNotice(message: label) { await store.refresh(retrying: issue) }.padding()
                                } else {
                                    Text(label).font(.footnote).foregroundStyle(Cinema.quiet)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                                }
                            }
                        } else if items.isEmpty && sections.allSatisfy({ $0.group?.cursor == nil && $0.group?.loading == nil }) {
                            ContentUnavailableView("没有匹配的结果", systemImage: "magnifyingglass")
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await store.refresh(pulled: true) }
                .id(store.scope)
            }
        } detail: { hit, wide in
            switch hit {
            case .film(let film):
                if wide {
                    FilmSummary(session: session, film: film) { selection = nil }
                } else {
                    MovieSheet(session: session, film: film)
                }
            case .task(let item):
                // Merely previewing the first match on iPad must not mark it read.
                let record = TaskRecord(session: session, initial: item, backTitle: nil,
                                        opened: !wide || selection == hit.id) { selection = nil }
                if wide { record } else { record.detailSheet() }
            }
        }
        .prepareListFavorites(session, enabled: request.visible.contains(where: { $0 != .activity }))
        .onChange(of: items.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }

    private struct SectionData: Identifiable {
        let source: SearchSource
        let group: GlobalSearchStore.Group?
        let hits: [SearchHit]
        let showAll: Bool
        var id: SearchSource { source }

        init(source: SearchSource, group: GlobalSearchStore.Group?, hits: [SearchHit], limited: Bool) {
            self.source = source
            self.group = group
            self.hits = limited ? Array(hits.prefix(source.previewCount)) : hits
            showAll = limited && (hits.count > source.previewCount || group?.cursor != nil)
        }
    }

    @ViewBuilder private func groupView(_ section: SectionData, current: SearchHit.ID?) -> some View {
        if let group = section.group, !section.hits.isEmpty || group.cursor != nil {
            let source = section.source
            HStack {
                Text(source.heading).font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
                Spacer()
                if section.showAll {
                    Button {
                        store.scope = source
                    } label: {
                        HStack(spacing: 4) {
                            Text("全部")
                            Image(systemName: "chevron.right").font(.caption)
                        }.frame(minHeight: 44)
                    }.accessibilityLabel("查看全部" + source.heading)
                }
            }.frame(minHeight: 44).padding(.horizontal, 20).padding(.top, 8)
            LazyVStack(spacing: 0) {
                ForEach(section.hits) { hit in
                    let row = Button {
                        store.remember()
                        hideKeyboard()
                        selection = hit.id
                    } label: {
                        switch hit {
                        case .film(let film):
                            FilmListRow(film: film, api: session.api, library: source == .library,
                                        selected: current == hit.id, reload: session.changes)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                .accessibilityIdentifier("film." + film.id)
                        case .task(let item):
                            ActivityRow(item: item, api: session.api, selected: current == hit.id, completed: true, inset: 10)
                                .accessibilityIdentifier("activity.\(item.id)")
                        }
                    }.buttonStyle(.plain)
                    if case .film(let film) = hit {
                        row.modifier(FilmFavoriteShortcut(session: session, film: film))
                    } else {
                        row
                    }
                }
            }.padding(.horizontal, 10)
            if group.loading == .more {
                CinemaLoading("正在加载更多").frame(maxWidth: .infinity).padding()
            } else if !section.showAll && group.cursor != nil && group.error == nil {
                Button("载入更多") { Task { await store.load(source, more: true) } }
                    .disabled(group.loading != nil).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }
}
