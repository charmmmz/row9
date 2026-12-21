import SwiftUI

struct SubtitleManager: View {
    private enum Filter: String, CaseIterable { case all = "全部", external = "外挂", embedded = "内嵌" }

    let title: String
    let file: FilmHoldings.Version
    let startSearch: Bool
    let initialFile: String?
    let close: (() -> Void)?
    let writing: (Bool) -> Void
    let update: (SubtitleListing) -> Void
    @State private var store: SubtitleStore
    @State private var filter = Filter.all
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(session: CompanionSession, target: SubtitleTarget, title: String, file: FilmHoldings.Version,
         startSearch: Bool = false, initialFile: String? = nil, close: (() -> Void)? = nil,
         writing: @escaping (Bool) -> Void = { _ in },
         update: @escaping (SubtitleListing) -> Void) {
        self.title = title
        self.file = file
        self.startSearch = startSearch
        self.initialFile = initialFile
        self.close = close
        self.writing = writing
        self.update = update
        // The presenting sheet is keyed by this immutable file and episode.
        _store = State(initialValue: SubtitleStore(session: session, target: target))
    }

    private var heading: String {
        switch store.page {
        case .library: "字幕管理"
        case .results: "搜索字幕"
        case .review: "确认下载"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(filmLine(title, store.target.episodeLabel)).font(Cinema.heading(22))
                        Text(file.file?.filmText ?? file.spec.filmText ?? "当前版本")
                            .font(.footnote).foregroundStyle(Cinema.quiet).textSelection(.enabled)
                    }.padding(.vertical, 4)
                }.listRowBackground(Cinema.surface)
                switch store.page {
                case .library: library
                case .results: SubtitleResults(store: store)
                case .review: SubtitleReview(store: store)
                }
            }
            .id(store.page)
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .background(Cinema.paper).foregroundStyle(Cinema.ink)
            .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if store.page != .library {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("返回", systemImage: "chevron.left") { store.back() }
                            .disabled(store.busy != nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            if let close { close() } else { dismiss() }
                        }.disabled(committing)
                }
            }
        }
        .tint(Cinema.accent)
        .interactiveDismissDisabled(committing)
        .onChange(of: committing) { writing(committing) }
        .task {
            await store.refresh()
            if !Task.isCancelled, startSearch, store.listing?.chinese == false { await store.search() }
        }
        .task(id: scenePhase == .active && store.followingSync) {
            var seconds = 4
            while scenePhase == .active && store.followingSync {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard !Task.isCancelled, store.followingSync else { return }
                await store.refresh(quiet: true)
                seconds = min(15, seconds * 2)
            }
        }
        .onChange(of: store.listing?.id) {
            if let listing = store.listing { update(listing) }
        }
        .onChange(of: store.notice) { if store.notice != nil { filter = .external } }
    }

    private var committing: Bool {
        switch store.busy {
        case .save, .sync: true
        default: false
        }
    }

    @ViewBuilder private var library: some View {
        if let notice = store.notice {
            Label(notice, systemImage: "checkmark.circle").font(.subheadline)
                .listRowBackground(Cinema.surface).accessibilityIdentifier("subtitles.saved")
        } else if let issue = store.saveIssue {
            Text(issue).font(.subheadline).foregroundStyle(Cinema.accent).listRowBackground(Cinema.surface)
        }
        let showTracksFirst = store.listing.map { $0.chinese != false && !$0.tracks.isEmpty } ?? false
        if showTracksFirst, let listing = store.listing { existing(listing) }
        Section {
            if store.listing == nil && store.busy == .list {
                CinemaLoading("正在核对字幕")
            } else if let error = store.error {
                Text(error).foregroundStyle(Cinema.accent)
                Button("重新核对") { Task { await store.refresh() } }
            } else if let listing = store.listing {
                if store.canSearch {
                    Button("搜索字幕", systemImage: "magnifyingglass") { Task { await store.search() } }
                        .accessibilityIdentifier("subtitles.search")
                        .disabled(store.busy != nil)
                } else {
                    Text(listing.reason.filmText ?? "当前账号只能查看字幕").foregroundStyle(Cinema.quiet)
                }
                Button {
                    Task { await store.refresh() }
                } label: {
                    if store.busy == .list { CinemaLoading("正在核对字幕") }
                    else { Label("刷新字幕列表", systemImage: "arrow.clockwise") }
                }
                .disabled(store.busy != nil)
            }
        } footer: {
            if store.canSearch, let listing = store.listing {
                Text(listing.searchNote)
            }
        }
        .listRowBackground(Cinema.surface)
        if !showTracksFirst, let listing = store.listing { existing(listing) }
    }

    private func existing(_ listing: SubtitleListing) -> some View {
        var rows = listing.tracks.filter {
            filter == .all || $0.track.external == (filter == .external)
        }
        if let initialFile, let i = rows.firstIndex(where: { $0.track.file == initialFile }), i > 0 {
            rows.insert(rows.remove(at: i), at: 0)
        }
        return Section {
            if !listing.tracks.isEmpty {
                Picker("字幕来源", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 5) {
                    TrackLine(track: row.track, showPending: store.notice == nil || row.synced_copy == true)
                    if row.synced_copy == true {
                        Label("校时版", systemImage: "clock.badge.checkmark").font(.footnote)
                    } else if let timing = row.sync {
                        Label(timing.state == "synced" ? "已生成校时版" : timing.summary,
                              systemImage: timing.active ? "clock" : "waveform")
                            .font(.subheadline)
                        if let text = timing.adjustmentText {
                            SubtitleTimingChange(text: text, segments: timing.state == "synced" ? timing.adjustment?.segments : nil)
                                .id(row.track.file)
                        }
                        if let confidence = timing.confidence, (0...1).contains(confidence) {
                            Text("置信度 \(confidence.formatted(.percent.precision(.fractionLength(0...1))))")
                                .font(.footnote).foregroundStyle(Cinema.quiet)
                        }
                        if let output = timing.output?.filmText {
                            Text(output).font(.footnote).foregroundStyle(Cinema.quiet).textSelection(.enabled)
                        }
                    }
                    if store.canSync(row) {
                        if close != nil, row.sync?.state == "review" {
                            SubtitleAdjustment(store: store, row: row).id(row.track.file)
                        }
                        Button {
                            Task { await store.sync(row) }
                        } label: {
                            if store.busy == .sync(row.id) {
                                CinemaLoading("正在提交校准").frame(minHeight: 44)
                            } else {
                                Label(row.sync == nil ? "校准时间轴" : "重新校准", systemImage: "waveform")
                                    .frame(minHeight: 44)
                            }
                        }
                        .font(.subheadline).buttonStyle(.borderless)
                        .accessibilityIdentifier("subtitles.sync.\(row.id)")
                        .accessibilityHint("校准后另存一份，原字幕保留")
                        .disabled(store.busy != nil || store.error != nil)
                    }
                }
            }
            if rows.isEmpty, store.busy == nil, store.error == nil {
                Text(!listing.known && listing.tracks.isEmpty ? "暂无字幕信息" :
                     filter == .all ? "未发现字幕" : "未发现\(filter.rawValue)字幕")
                    .foregroundStyle(Cinema.quiet)
            }
        } header: {
            Text("已有字幕")
        } footer: {
            if !listing.known && !listing.tracks.isEmpty {
                Text("媒体服务器尚未返回完整轨道信息。")
            }
        }
        .listRowBackground(Cinema.surface)
    }
}

private struct TrackLine: View {
    let track: FilmHoldings.Version.Subtitle
    let showPending: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            let language = track.name == track.file ? "语言未知" : track.name
            Text(filmLine(language, track.codec, track.kind, track.isCommentary ? "评论" : nil))
                .font(.subheadline.weight(.semibold))
            let source = track.source == "assrt" ? "Assrt" : track.source == "opensubtitles" ? "OpenSubtitles" : nil
            Text(filmLine(track.external ? "外挂" : "内嵌 · 只读", source, track.file?.filmText ?? track.label))
                .font(.footnote).foregroundStyle(Cinema.quiet).textSelection(.enabled)
            if showPending && track.external && track.indexed == false {
                Label("已保存，等待媒体库更新", systemImage: "clock")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
            }
        }.padding(.vertical, 4)
    }
}

private struct SubtitleTimingChange: View {
    let text: String
    let segments: [SubtitleSync.Adjustment.Segment]?
    @State private var expanded = false

    var body: some View {
        if let segments, !segments.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                CinemaDisclosureButton(expanded: $expanded, title: text, alignment: .leading)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("原字幕起点")
                        Text("条数")
                        Text("调整量")
                    }
                    .foregroundStyle(Cinema.quiet)
                    ForEach(segments) { segment in
                        GridRow {
                            Text(segment.timestamp)
                            Text(segment.count.formatted())
                            Text(SubtitleSync.shiftText(segment.offset_ms))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .font(.caption.monospacedDigit())
                .padding(.bottom, 8)
                .cinemaReveal(expanded)
            }
        } else {
            Text(text).font(.footnote.monospacedDigit())
        }
    }
}

private struct SubtitleResults: View {
    @Bindable var store: SubtitleStore

    var body: some View {
        if !store.results.isEmpty {
            Section {
                if store.sources.count > 1 {
                    Picker("搜索来源", selection: $store.sourceFilter) {
                        Text("全部来源").tag("")
                        ForEach(store.sources, id: \.self) { Text(SubtitleCandidate.providerName($0)).tag($0) }
                    }
                    .accessibilityIdentifier("subtitles.source")
                }
                Picker("语言", selection: $store.language) {
                    ForEach(SubtitleLanguage.allCases, id: \.self) { Text($0.label) }
                }
                if store.formats.count > 1 {
                    Picker("格式", selection: $store.format) {
                        Text("全部格式").tag("")
                        ForEach(store.formats, id: \.self) { Text($0) }
                    }
                }
            }.listRowBackground(Cinema.surface).disabled(store.busy != nil)
        }
        let results = store.visibleResults
        Section {
            if store.busy == .search {
                CinemaLoading("正在搜索字幕")
            } else if let error = store.error, store.candidate == nil {
                Text(error).foregroundStyle(Cinema.accent)
                Button("重新搜索") { Task { await store.search() } }
            } else if results.isEmpty {
                if store.results.isEmpty {
                    Text("没有找到可用字幕").foregroundStyle(Cinema.quiet)
                    Button("重新搜索") { Task { await store.search() } }
                } else {
                    Text("没有符合条件的字幕").foregroundStyle(Cinema.quiet)
                    Button("清空筛选") { store.resetFilters() }
                }
            }
            if !store.searchWarnings.isEmpty, store.candidate == nil {
                Text(store.searchWarnings.joined(separator: "。")).font(.subheadline).foregroundStyle(Cinema.accent)
                Button("重新搜索") { Task { await store.search() } }
            }
            ForEach(results) { result in
                let current = result.id == store.candidate?.id
                Button {
                    Task { await store.preview(result) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(filmLine(result.language, result.format, result.provider)).font(.headline)
                            Text(filmLine(result.matchLabel, result.release, result.rate))
                                .font(.subheadline).foregroundStyle(result.matched ? Cinema.accent : Cinema.quiet)
                            Text(result.name).font(.footnote).foregroundStyle(Cinema.quiet)
                        }
                        Spacer(minLength: 0)
                        if current && store.busy == .preview {
                            CinemaLoading("正在核对字幕文件", iconOnly: true)
                        } else {
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet)
                                .accessibilityHidden(true)
                        }
                    }.contentShape(Rectangle()).padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .accessibilityHint("核对字幕文件与保存位置")
                if current, let error = store.error {
                    Text(error).font(.subheadline).foregroundStyle(Cinema.accent)
                    Button("重新搜索") { Task { await store.search() } }
                }
            }
        } header: {
            if !store.results.isEmpty {
                Text(results.count == store.results.count ? "\(results.count) 条" : "显示 \(results.count) 条，共 \(store.results.count) 条")
            }
        } footer: {
            if !results.isEmpty { Text("片源规格根据发布名判断，时间轴可能有偏差。") }
        }
        .listRowBackground(Cinema.surface)
        .disabled(store.busy != nil)
    }
}

private struct SubtitleReview: View {
    @Bindable var store: SubtitleStore
    @State private var replacement: SubtitleOption?

    var body: some View {
        if let candidate = store.candidate {
            Section("\(candidate.provider) 发布信息") {
                VStack(alignment: .leading, spacing: 5) {
                    Text(filmLine(candidate.language, candidate.format, candidate.rate)).font(.subheadline.weight(.semibold))
                    Text(candidate.name).font(.footnote).foregroundStyle(Cinema.quiet)
                    if let warning = candidate.rateWarning {
                        Text(warning).font(.footnote).foregroundStyle(Cinema.accent)
                    } else if !candidate.matched {
                        Text("片源未能匹配，请核对字幕和视频的版本。").font(.footnote).foregroundStyle(Cinema.accent)
                    } else {
                        Text(candidate.matchLabel).font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                }.padding(.vertical, 4)
            }.listRowBackground(Cinema.surface)
        }
        Section("字幕文件") {
            ForEach(store.options) { option in
                Button {
                    store.select(option.id)
                } label: {
                    HStack {
                        Text(option.file).font(.subheadline)
                        Spacer()
                        if store.selected?.id == option.id {
                            Image(systemName: "checkmark").foregroundStyle(Cinema.accent).accessibilityHidden(true)
                        }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(store.selected?.id == option.id ? .isSelected : [])
            }
        }.listRowBackground(Cinema.surface).disabled(store.busy != nil)
        if let plan = store.selected {
            if let old = plan.replace {
                Section {
                    Text(old).font(.footnote).foregroundStyle(Cinema.quiet)
                    Picker("同名处理", selection: Binding(get: { store.choice }, set: store.choose)) {
                        if store.choice == .ask { Text("请选择").tag(SubtitleStore.Choice.ask) }
                        Text("跳过").tag(SubtitleStore.Choice.skip)
                        Text("另存一份").tag(SubtitleStore.Choice.copy)
                        if store.canReplace { Text("替换原字幕").tag(SubtitleStore.Choice.replace) }
                    }
                } header: {
                    Text("已有同名外挂字幕")
                }.listRowBackground(Cinema.surface).disabled(store.busy != nil)
            }
            Section {
                switch store.choice {
                case .ask: Text("请选择同名文件的处理方式").foregroundStyle(Cinema.quiet)
                case .skip: Button("跳过，返回搜索结果") { store.back() }
                case .copy, .replace:
                    let replacing = store.choice == .replace
                    Text(replacing ? (plan.replace ?? "") : plan.copy).font(.subheadline).textSelection(.enabled)
                    if plan.can_sync == true {
                        Toggle("下载后自动校准", isOn: $store.autoSync)
                            .disabled(store.busy != nil)
                            .accessibilityIdentifier("subtitles.autoSync")
                        if store.autoSync {
                            Text("服务器在后台核对时间轴。需要调整且匹配可靠时另存校时版，保留下载的字幕。")
                                .font(.footnote).foregroundStyle(Cinema.quiet)
                        }
                    }
                    Button(role: replacing ? .destructive : nil) {
                        if replacing { replacement = plan }
                        else { Task { await store.save() } }
                    } label: {
                        if store.busy == .save { CinemaLoading("保存中") }
                        else { Label(replacing ? "替换原字幕" : "下载并保存", systemImage: "arrow.down.to.line") }
                    }
                    .accessibilityIdentifier("subtitles.save")
                    .disabled(!store.canSearch || store.busy != nil || (replacing && !store.canReplace))
                }
            } header: {
                Text("保存到视频所在目录")
            }
            .listRowBackground(Cinema.surface)
            .alert("替换已有外挂字幕？", isPresented: Binding(
                get: { replacement != nil }, set: { if !$0 { replacement = nil } }
            ), presenting: replacement) { option in
                Button("替换", role: .destructive) { Task { await store.save(replacing: option.ticket) } }
                Button("取消", role: .cancel) {}
            } message: { option in
                Text("将覆盖 \(option.replace ?? "")。此操作无法撤销。")
            }
        }
    }
}
