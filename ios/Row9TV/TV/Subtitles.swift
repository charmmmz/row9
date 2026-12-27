import SwiftUI

struct TVSubtitles: View {
    let title: String
    let file: String
    @State private var store: SubtitleStore
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: String?
    @State private var candidateID: String?
    @State private var lookup: Task<Void, Never>?

    init(session: CompanionSession, target: SubtitleTarget, title: String, file: String) {
        self.title = title
        self.file = file
        _store = State(initialValue: SubtitleStore(session: session, target: target))
    }

    private var heading: String {
        switch store.page {
        case .library: "管理字幕"
        case .results: "搜索字幕"
        case .review: "确认字幕"
        }
    }

    private var operation: String? {
        switch store.busy {
        case .list: "正在获取字幕列表"
        case .search: "正在搜索字幕"
        case .preview: "正在核对字幕文件"
        case .save: "正在保存字幕"
        case .sync: "正在提交校准"
        case nil: nil
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 27) {
                Text(title).font(Cinema.heading(51)).lineLimit(2)
                if let code = store.target.episodeLabel { Text(code).foregroundStyle(Cinema.accent) }
                Label(file, systemImage: "film").font(.system(size: 26)).lineLimit(6)
                if let note = store.listing?.searchNote { Text(note).foregroundStyle(Cinema.quiet).font(.system(size: 24)) }
                if let operation { CinemaLoading(operation) }
                else if let error = store.error ?? store.saveIssue { Text(error).foregroundStyle(Cinema.accent) }
                else if let notice = store.notice { Text(notice).foregroundStyle(Cinema.accent).lineLimit(5) }
                Button("返回", systemImage: "chevron.left", action: back).buttonStyle(TVButton())
            }.frame(width: 525, alignment: .leading)
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    TVHeading(title: heading, note: store.page == .results ? "\(store.visibleResults.count) 条" : nil)
                    switch store.page {
                    case .library: listing
                    case .results: results
                    case .review: review
                    }
                }.padding(15)
            }
        }
        .padding(.top, 58)
        .onExitCommand(perform: back)
        .onDisappear { lookup?.cancel() }
        .task {
            if store.listing == nil { await store.refresh() }
            if store.canSearch { focused = "search" }
        }
        .task(id: phase == .active && store.followingSync) {
            while phase == .active && store.followingSync {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await store.refresh(quiet: true)
            }
        }
    }

    private func back() {
        if store.page == .library { dismiss(); return }
        if let lookup {
            lookup.cancel()
            return
        }
        guard store.busy == nil else { return }
        store.back()
        focused = store.page == .library ? "search" : candidateID
    }

    private func search() {
        guard lookup == nil, store.busy == nil else { return }
        lookup = Task {
            defer { lookup = nil }
            await store.search()
            if Task.isCancelled {
                store.back()
                focused = "search"
            } else { focused = store.visibleResults.first?.id }
        }
    }

    @ViewBuilder private var listing: some View {
        HStack(spacing: 22) {
            if store.canSearch {
                Button("搜索字幕", systemImage: "magnifyingglass", action: search)
                    .focused($focused, equals: "search").accessibilityIdentifier("subtitle.search")
            }
            Button("刷新列表", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
        }.buttonStyle(TVButton())
        if let listing = store.listing {
            if !listing.reason.isEmpty { Text(listing.reason).foregroundStyle(Cinema.quiet) }
            if listing.tracks.isEmpty && store.busy == nil && store.error == nil && listing.reason.isEmpty {
                Text(listing.known ? "当前版本暂无字幕" : "无法确认字幕信息").foregroundStyle(Cinema.quiet)
            }
            ForEach(listing.tracks) { entry in
                let track = entry.track
                VStack(alignment: .leading, spacing: 14) {
                    Text(filmLine(track.label, track.format, track.external ? "外挂" : "内嵌",
                                  track.source.map(SubtitleCandidate.providerName))).font(.system(size: 30, weight: .medium))
                    if let name = track.file { Text(name).lineLimit(2).font(.system(size: 24)).foregroundStyle(Cinema.quiet) }
                    if entry.synced_copy == true {
                        Label("校时版", systemImage: "clock.badge.checkmark").foregroundStyle(Cinema.accent)
                    } else if let sync = entry.sync {
                        Text(filmLine(sync.state == "synced" ? "已生成校时版" : sync.summary,
                                      sync.state == "synced" ? sync.adjustmentText : nil))
                            .foregroundStyle(Cinema.accent)
                    }
                    if store.canSync(entry) {
                        Button(entry.sync == nil ? "校准时间轴" : "重新校准", systemImage: "waveform") {
                            Task { await store.sync(entry) }
                        }.buttonStyle(TVButton())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24).background(Cinema.surface, in: .rect(cornerRadius: 22))
                .focusable(!store.canSync(entry))
            }
        }
    }

    @ViewBuilder private var results: some View {
        HStack(spacing: 23) {
            Menu(store.language.label) {
                ForEach(SubtitleLanguage.allCases, id: \.self) { option in
                    Button(option.label) { store.language = option }
                }
            }
            Menu(store.sourceFilter.isEmpty ? "全部来源" : SubtitleCandidate.providerName(store.sourceFilter)) {
                Button("全部来源") { store.sourceFilter = "" }
                ForEach(store.sources, id: \.self) { id in
                    Button(SubtitleCandidate.providerName(id)) { store.sourceFilter = id }
                }
            }
            Menu(store.format.filmText ?? "全部格式") {
                Button("全部格式") { store.format = "" }
                ForEach(store.formats, id: \.self) { value in Button(value) { store.format = value } }
            }
            Button("重新搜索", systemImage: "arrow.clockwise", action: search)
                .labelStyle(.iconOnly).buttonStyle(TVButton())
        }
        ForEach(store.searchWarnings, id: \.self) { text in Text(text).foregroundStyle(Cinema.accent) }
        if store.visibleResults.isEmpty && store.busy == nil && store.error == nil {
            if store.results.isEmpty { Text("没有找到这份视频的字幕") }
            else { TVMessage(text: "没有符合条件的字幕", action: "清空筛选") { store.resetFilters() } }
        }
        LazyVStack(spacing: 19) {
            ForEach(store.visibleResults) { candidate in
                Button {
                    guard lookup == nil, store.busy == nil else { return }
                    candidateID = candidate.id
                    lookup = Task {
                        defer { lookup = nil }
                        await store.preview(candidate)
                        if Task.isCancelled { focused = candidate.id }
                        else if store.page == .review {
                            store.choose(.copy)
                            focused = "save"
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(filmLine(candidate.language, candidate.format, candidate.rate))
                            Spacer()
                            Text(candidate.provider).foregroundStyle(Cinema.accent)
                        }
                        Text(filmLine(candidate.name, candidate.release)).lineLimit(2).foregroundStyle(Cinema.quiet)
                        Text(candidate.matchLabel).font(.system(size: 24))
                    }.padding(27)
                }
                .buttonStyle(TVButton(tile: true)).focused($focused, equals: candidate.id)
                .accessibilityIdentifier("source." + candidate.sourceID)
            }
        }
    }

    @ViewBuilder private var review: some View {
        if let candidate = store.candidate, let selected = store.selected {
            Text(filmLine(candidate.provider, candidate.language, candidate.format, candidate.matchLabel))
                .foregroundStyle(Cinema.accent)
            Text(candidate.name).lineLimit(3)
            if let warning = candidate.rateWarning { Text(warning).foregroundStyle(Cinema.accent) }
            if store.options.count > 1 {
                Menu("字幕文件 · \(store.options.count) 个") {
                    ForEach(store.options) { option in
                        Button(option.file) { store.select(option.ticket); store.choose(.copy) }
                    }
                }
            }
            Text(selected.file).font(.system(size: 26)).lineLimit(3)
            Text("另存为").font(Cinema.heading(33))
            Text(selected.copy).lineLimit(4).foregroundStyle(Cinema.quiet)
            if selected.replace != nil { Text("保留原有字幕，不覆盖。") }
            if selected.can_sync == true {
                Button(store.autoSync ? "下载后自动校准 · 开" : "下载后自动校准 · 关",
                       systemImage: store.autoSync ? "checkmark.circle.fill" : "circle") {
                    store.autoSync.toggle()
                }.buttonStyle(TVButton(selected: store.autoSync))
            }
            Button("下载字幕", systemImage: "arrow.down.to.line") {
                guard store.choice == .copy, store.busy == nil else { return }
                Task {
                    await store.save()
                    // A transport error can also follow a successful save.
                    nav.libraryRevision += 1
                    focused = "search"
                }
            }
            .buttonStyle(TVButton()).focused($focused, equals: "save")
            .accessibilityIdentifier("subtitle.save")
        }
    }
}
