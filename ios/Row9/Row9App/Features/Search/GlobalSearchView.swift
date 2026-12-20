import SwiftUI

struct GlobalSearchView: View {
    @Bindable var store: GlobalSearchStore
    let hideKeyboard: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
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
        .onChange(of: request) { selection = nil }
        .onChange(of: store.scope) { hideKeyboard() }
        .onChange(of: request.sources) {
            if let scope = store.scope, !store.sources.contains(scope) { store.scope = nil }
            if !session.can("资源搜索") { resourceHistory = false }
        }
        .onChange(of: store.mediaType) {
            selection = nil
            hideKeyboard()
        }
        .onChange(of: session.changes) { Task { await store.refresh() } }
        .onChange(of: session.revision) { Task { await store.load(.activity) } }
        .sheet(isPresented: $resourceHistory) {
            ResourceWorkspace(session: session, film: nil)
        }
    }

    private var recentSearches: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("最近搜索").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !store.recent.isEmpty {
                        Button("清除") { clearing = true }
                            .frame(minHeight: 44)
                            .confirmationDialog("清除最近搜索？", isPresented: $clearing, titleVisibility: .visible) {
                                Button("清除最近搜索", role: .destructive) { store.clearRecent() }
                            }
                    }
                }.frame(minHeight: 44)
                if store.recent.isEmpty {
                    Text("暂无最近搜索").font(.subheadline).foregroundStyle(Cinema.quiet).padding(.vertical, 12)
                }
                ForEach(store.recent, id: \.self) { word in
                    HStack(spacing: 0) {
                        Button {
                            store.text = word
                            store.remember()
                            hideKeyboard()
                        } label: {
                            Label(word, systemImage: "clock")
                                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        Button {
                            store.removeRecent(word)
                        } label: {
                            Image(systemName: "xmark").font(.footnote).foregroundStyle(Cinema.quiet)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("删除最近搜索，\(word)")
                    }.buttonStyle(.plain)
                    Divider()
                }
                if session.can("资源搜索") {
                    Button {
                        hideKeyboard()
                        resourceHistory = true
                    } label: {
                        HStack {
                            Label("资源搜索历史", systemImage: "clock.arrow.circlepath")
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Cinema.quiet)
                        }.frame(minHeight: 52).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.top, 10)
                }
            }.padding(.horizontal, 20).padding(.top, 12)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var filters: some View {
        HStack(spacing: 8) {
            if store.sources.count > 1 {
                let scope = Picker("搜索范围", selection: $store.scope) {
                    Text("全部").tag(nil as SearchSource?)
                    ForEach(store.sources, id: \.self) { source in
                        Text(source.rawValue).tag(Optional(source))
                    }
                }
                if typeSize.isAccessibilitySize {
                    scope.pickerStyle(.menu)
                    Spacer()
                } else {
                    scope.pickerStyle(.segmented)
                }
            } else {
                Spacer()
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
        }.padding(.leading, 20).padding(.trailing, 10).padding(.top, 6)
    }

    private func results(_ request: GlobalSearchStore.Request) -> some View {
        let sections = request.visible.map { source in
            SectionData(source: source, group: store.groups[source], hits: store.filtered(source),
                        limited: request.visible.count > 1)
        }
        let items = sections.flatMap(\.hits)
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
                        } else if items.isEmpty && sections.allSatisfy({ $0.group?.error == nil && $0.group?.cursor == nil }) {
                            ContentUnavailableView("没有匹配的结果", systemImage: "magnifyingglass")
                        }
                    }
                    .disabled(store.pending)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await store.refresh() }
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
        if let group = section.group, !section.hits.isEmpty || group.error != nil || group.notice != nil || group.cursor != nil {
            let source = section.source
            HStack {
                Text(source.heading).font(.title3.bold()).accessibilityAddTraits(.isHeader)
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
            if let notice = group.notice, group.error == nil {
                Text(notice).font(.footnote).foregroundStyle(Cinema.quiet).padding(.horizontal, 20)
            }
            LazyVStack(spacing: 0) {
                ForEach(section.hits) { hit in
                    Button {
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
                            ActivityRow(item: item, api: session.api, selected: current == hit.id, completed: true)
                                .accessibilityIdentifier("activity.\(item.id)")
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 10)
            if let error = group.error {
                VStack(spacing: 6) {
                    Text(error).font(.footnote).foregroundStyle(Cinema.quiet)
                    Button("重新加载") { Task { await store.load(source, more: group.failedAppend) } }
                }.frame(maxWidth: .infinity).padding()
            } else if group.loading == .more {
                CinemaLoading("正在加载更多").frame(maxWidth: .infinity).padding()
            } else if !section.showAll && group.cursor != nil {
                Button("载入更多") { Task { await store.load(source, more: true) } }
                    .disabled(group.loading != nil).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }
}
