import SwiftUI

struct SubtitleCenter: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: SubtitleCenterStore
    @State private var filters = false

    init(session: CompanionSession) {
        _store = State(initialValue: SubtitleCenterStore(session: session))
    }

    var body: some View {
        GeometryReader { proxy in
            let split = proxy.size.width >= 820
            let width = split && store.selected != nil ? max(380, proxy.size.width * 0.43) : proxy.size.width
            let compactDetail = !split && store.selected != nil
            ZStack(alignment: .leading) {
                master(wide: width >= 730)
                    .frame(width: width)
                    .opacity(compactDetail ? 0 : 1)
                    .accessibilityHidden(compactDetail).allowsHitTesting(!compactDetail)
                if let selection = store.selected {
                    SubtitleManager(session: store.session, target: selection.target,
                                    title: selection.film.title, file: selection.entry.version,
                                    startSearch: selection.entry.writable && selection.entry.state == "missing",
                                    initialFile: selection.entry.state == "missing" ? nil : selection.entry.track?.file,
                                    close: { store.selected = nil }, writing: { store.writing = $0 }) { listing in
                        if listing.tracks.contains(where: { $0.sync != nil || $0.track.external }) {
                            Task { await store.load() }
                        }
                    }
                    .id(selection.id)
                    .overlay(alignment: .leading) { if split { Cinema.line.frame(width: 1) } }
                    .frame(width: split ? proxy.size.width - width : proxy.size.width)
                    .offset(x: split ? width : 0)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .background(Cinema.paper).foregroundStyle(Cinema.ink).tint(Cinema.accent)
        .interactiveDismissDisabled(store.locked)
        .onChange(of: store.query) { old, _ in store.change(old) }
        .task(id: scenePhase == .active ? store.query : nil) {
            if scenePhase == .active { await store.loadQuery() }
        }
        .task(id: scenePhase == .active ? store.pollInterval : nil) {
            if scenePhase == .active { await store.follow() }
        }
        .sheet(isPresented: $filters) {
            SubtitleFilters(store: store).presentationDetents([.medium, .large])
        }
    }

    private func master(wide: Bool) -> some View {
        @Bindable var store = store
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").frame(width: 36, height: 44)
                }.accessibilityLabel("返回片库")
                Text("字幕管理").font(Cinema.heading(28)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { Task { await store.load(.rebuild) } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 40, height: 44)
                }.accessibilityLabel("重新扫描全部字幕").disabled(store.loading || store.result?.refreshing == true)
                if store.canWrite {
                    Button(store.bulk ? "完成" : store.query.section == .tasks ? "批量重试" : "批量处理") {
                        store.changeBatch()
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(Cinema.accent)
                    .frame(minHeight: 44).accessibilityIdentifier("subtitleCenter.batch")
                }
            }.buttonStyle(.plain).padding(.leading, 6).padding(.trailing, 17).padding(.vertical, 6)
                .disabled(store.locked)

            Picker("字幕栏目", selection: $store.query.section) {
                ForEach(SubtitleSection.allCases, id: \.self) { section in
                    Text(section == .issues && store.result != nil && store.result?.indexed != false ? "待处理 \(store.result?.issues ?? 0)" : section.label)
                        .tag(section)
                }
            }.pickerStyle(.segmented).padding(.horizontal, 16).disabled(store.locked)
            HStack(spacing: 0) {
                CompanionField(text: $store.query.text, placeholder: "搜索影片或剧集")
                Button { filters = true } label: {
                    Image(systemName: store.query.hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel("筛选").padding(.trailing, 9)
            }.disabled(store.locked).padding(.top, 8)
            FilmFilters(entries: [("", "全部")] + store.query.section.filters.map { key, label in
                if store.query.section == .issues, store.result?.indexed != false, let count = store.result?.counts[key] {
                    return (key, "\(label) \(count)")
                }
                return (key, label)
            }, selection: $store.query.filter).disabled(store.locked)
            if let progress = store.progress {
                HStack {
                    CinemaLoading(progress)
                    Spacer()
                    Button("停止后续处理") { store.stopped = true }.disabled(store.stopped)
                }.font(.subheadline).padding(16)
            } else if store.bulk {
                SubtitleBulkBar(store: store)
            }
            SubtitleList(store: store, wide: wide)
        }
    }
}

private struct SubtitleList: View {
    let store: SubtitleCenterStore
    let wide: Bool

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    Color.clear.frame(height: 1).id("start")
                    if let report = store.report {
                        HStack(alignment: .top) {
                            Text(report).font(.footnote).textSelection(.enabled)
                            Spacer()
                            Button { store.report = nil } label: {
                                Image(systemName: "xmark").frame(width: 36, height: 36)
                            }.accessibilityLabel("关闭提示")
                        }.padding(10).background(Cinema.wash, in: RoundedRectangle(cornerRadius: 12)).padding(.vertical, 8)
                    }
                    if let error = store.error {
                        VStack {
                            Text(error).font(.subheadline).foregroundStyle(Cinema.accent)
                            Button("重新读取") { Task { await store.load(.changes) } }
                        }.padding()
                    } else if let page = store.result {
                        if page.scanning {
                            CinemaLoading(page.scanLabel).padding()
                        } else if page.items.isEmpty {
                            ContentUnavailableView(store.query.section == .issues && page.issues == 0
                                ? "暂时没有待处理的字幕" : "没有符合条件的记录", systemImage: "captions.bubble")
                        }
                        if page.skipped > 0 {
                            Text("有 \(page.skipped) 个条目未能核对。").foregroundStyle(Cinema.quiet).font(.footnote)
                        }
                    } else {
                        CinemaLoading("正在读取片库字幕").padding(.top, 42)
                    }
                    if let page = store.result {
                        ForEach(page.items) { group in
                            SubtitleInventoryRow(store: store, group: group, wide: wide)
                        }
                        if page.pages > 1 {
                            HStack(spacing: 16) {
                                Button { store.query.page = page.page - 1 } label: {
                                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                                }.accessibilityLabel("上一页").disabled(page.page <= 1)
                                Text("\(page.page) / \(page.pages)").font(.subheadline).monospacedDigit()
                                Button { store.query.page = page.page + 1 } label: {
                                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                                }.accessibilityLabel("下一页").disabled(page.page >= page.pages)
                            }.padding(.vertical, 8).disabled(store.locked)
                        }
                    }
                }.padding(.horizontal, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await store.load(.changes) }
            .onChange(of: store.query) { reader.scrollTo("start", anchor: .top) }
        }
    }
}

private struct SubtitleInventoryRow: View {
    let store: SubtitleCenterStore
    let group: SubtitleInventory.Group
    let wide: Bool
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func toggle() {
        withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded.toggle() }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let entry = group.entries.first {
                HStack(spacing: 10) {
                    if store.bulk { check(store.candidates(group)) }
                    Button(action: toggle) {
                        HStack(spacing: 11) {
                            HomeAuthenticatedRemoteImage(path: group.film.image, baseURL: store.session.api.baseURL,
                                                         api: store.session.api)
                                .frame(width: 48, height: 72).clipShape(RoundedRectangle(cornerRadius: 6))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Text(group.film.title).font(.body.weight(.semibold)).lineLimit(2)
                                    if let year = group.film.released {
                                        Text(year).font(.caption).foregroundStyle(Cinema.quiet).lineLimit(1)
                                    }
                                    Image(systemName: "chevron.down").font(.caption2)
                                        .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
                                }
                                if wide {
                                    if let label = group.entries.count == 1 ? entry.episodeName ?? group.film.original_title : group.film.original_title {
                                        Text(label).font(.caption).foregroundStyle(Cinema.quiet).lineLimit(1)
                                    }
                                } else {
                                    summary(entry)
                                    status(entry)
                                }
                            }
                            Spacer(minLength: 0)
                            if wide {
                                VStack(alignment: .leading, spacing: 5) {
                                    if group.entries.count == 1 {
                                        FilmListFormats(formats: entry.version.formats(episode: nil, forList: true))
                                        Text(filmLine(entry.version.source, entry.version.size))
                                            .font(.caption).foregroundStyle(Cinema.quiet)
                                    } else {
                                        summary(entry)
                                    }
                                }.frame(width: 194, alignment: .leading)
                                VStack(alignment: .leading, spacing: 5) {
                                    if group.entries.count == 1 {
                                        Text(entry.subtitleName).font(.caption).foregroundStyle(Cinema.quiet)
                                    }
                                    status(entry)
                                }.frame(width: 174, alignment: .leading)
                            }
                        }.contentShape(Rectangle())
                    }.accessibilityValue(expanded ? "已展开" : "已收起")
                    if !store.bulk {
                        if group.entries.count > 1 {
                            Button(expanded ? "收起" : entry.episode > 0 ? "选择分集" : "选择版本", action: toggle)
                                .modifier(SubtitleRowAction())
                        } else {
                            action(entry)
                        }
                    }
                }.padding(.vertical, 12)
                VStack(spacing: 0) {
                    ForEach(group.entries + group.others) { item in
                        HStack(spacing: 9) {
                            if store.bulk, group.entries.contains(where: { $0.id == item.id }),
                               let selection = SubtitleSelection(group.film, item),
                               store.operations.contains(where: { item.accepts($0, engine: store.engine) }) {
                                check([selection])
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(filmLine(item.episodeName, item.version.spec, item.version.size))
                                    .font(.subheadline.weight(.medium))
                                if let file = item.version.file { Text(file) }
                                Text(filmLine(item.track?.file?.filmText ?? item.subtitleName, item.label))
                                if let time = item.time, time > 0 {
                                    Text(Date(timeIntervalSince1970: time), format: .dateTime.month().day().hour().minute())
                                }
                            }.font(.caption).foregroundStyle(Cinema.quiet).textSelection(.enabled)
                            Spacer(minLength: 0)
                            if !store.bulk { action(item, detail: true) }
                        }.padding(11).background(Cinema.wash, in: RoundedRectangle(cornerRadius: 12)).padding(.bottom, 9)
                    }
                }.cinemaReveal(expanded)
            }
            Divider()
        }.buttonStyle(.plain)
        .background(group.entries.contains { $0.id == store.selected?.id } ? Cinema.wash : .clear)
    }

    private func status(_ entry: SubtitleInventory.Entry) -> some View {
        Label(entry.label, systemImage: symbol(entry.state))
            .font(.caption.weight(.medium)).foregroundStyle(color(entry.state))
    }

    @ViewBuilder private func summary(_ entry: SubtitleInventory.Entry) -> some View {
        if group.entries.count > 1 {
            Text(filmLine(entry.season > 0 ? "第 \(entry.season) 季" : nil, "\(group.entries.count) 个文件"))
                .font(.caption).foregroundStyle(Cinema.quiet)
        } else {
            if store.query.section == .issues {
                HStack(spacing: 5) {
                    if let name = entry.episodeName { Text(name).font(.caption.monospacedDigit()) }
                    let marks = entry.version.formats(episode: nil, forList: true)
                    if !marks.isEmpty { FilmListFormats(formats: marks) }
                    else if let size = entry.version.size { Text(size).font(.caption) }
                }
            } else {
                Text(filmLine(entry.episodeName, entry.subtitleName)).font(.caption).foregroundStyle(Cinema.quiet)
            }
        }
    }

    private func check(_ items: [SubtitleSelection]) -> some View {
        let checked = !items.isEmpty && items.allSatisfy { store.picks[$0.id] != nil }
        return Button { store.toggle(items) } label: {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(checked ? Cinema.accent : Cinema.quiet).frame(width: 44, height: 44)
        }.disabled(items.isEmpty || store.locked)
            .accessibilityLabel("选择" + group.film.title).accessibilityAddTraits(checked ? .isSelected : [])
    }

    @ViewBuilder private func action(_ entry: SubtitleInventory.Entry, detail: Bool = false) -> some View {
        if let selection = SubtitleSelection(group.film, entry) {
            let retry = !detail && entry.accepts(.retry, engine: store.engine)
            let stop = !detail && entry.accepts(.stop, engine: store.engine)
            Button {
                if stop { Task { await store.run(.stop, [selection]) } }
                else if retry { Task { await store.run(.retry, [selection]) } }
                else { store.selected = selection }
            } label: {
                Text(stop ? "停止" : retry ? "重试" : entry.state == "missing" && entry.writable ? "搜索字幕" :
                    entry.state == "review" ? "核对时间" : entry.state == "ready" && store.engine && entry.writable ? "校准" : "查看")
            }
            .modifier(SubtitleRowAction()).disabled(store.locked)
            .accessibilityIdentifier("subtitleCenter.open." + entry.id)
        }
    }

    private func symbol(_ state: String) -> String {
        switch state {
        case "missing": "captions.bubble"
        case "review", "queued", "running": "clock"
        case "failed": "xmark.circle"
        case "synced", "saved", "aligned", "copy": "checkmark.circle"
        default: "text.bubble"
        }
    }

    private func color(_ state: String) -> Color {
        switch state {
        case "missing", "failed": Cinema.accent
        case "review": .orange
        case "synced", "saved", "aligned", "copy": .green
        default: Cinema.quiet
        }
    }
}

private struct SubtitleRowAction: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.footnote.weight(.medium)).fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 13).padding(.vertical, 8).background(Cinema.wash, in: Capsule())
            .frame(minHeight: 44)
    }
}

private struct SubtitleBulkBar: View {
    @Bindable var store: SubtitleCenterStore
    @State private var confirmation: SubtitleBatch?

    var body: some View {
        let visible = store.visible
        let checked = !visible.isEmpty && visible.allSatisfy { store.picks[$0.id] != nil }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(checked ? "取消本页" : "本页全选") { store.toggle(visible) }.disabled(visible.isEmpty)
                Text("已选 \(store.picks.count) 项").foregroundStyle(Cinema.quiet)
                Spacer()
                if !store.chosen(.fill).isEmpty {
                    Menu {
                        Picker("搜索来源", selection: $store.source) {
                            Text("全部来源").tag("")
                            Text("Assrt").tag("assrt")
                            Text("OpenSubtitles").tag("opensubtitles")
                        }
                        if store.engine { Toggle("下载后自动校准", isOn: $store.auto) }
                    } label: {
                        Label(store.source.isEmpty ? "下载选项" : SubtitleCandidate.providerName(store.source),
                              systemImage: "slider.horizontal.3")
                    }
                }
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(store.operations) { op in
                        let count = store.chosen(op).count
                        Button(op.label + (count == 0 ? "" : " \(count)")) { confirmation = op }
                            .buttonStyle(.bordered).disabled(count == 0)
                    }
                }
            }.scrollIndicators(.hidden)
        }.font(.footnote).padding(12).background(Cinema.wash, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16).padding(.vertical, 6)
            .confirmationDialog("确认批量处理", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                                titleVisibility: .visible, presenting: confirmation) { op in
                Button("确认\(op.label) \(store.chosen(op).count) 项") {
                    let selected = store.chosen(op)
                    Task { await store.run(op, selected) }
                }
            } message: { op in
                Text(op == .fill ? "仅另存唯一匹配的中文字幕，可能消耗字幕源额度。" :
                    op == .duplicates ? "按文件内容核对，不删除字幕。" : "另存校时版，保留原字幕。")
            }
    }
}

private struct SubtitleFilters: View {
    let store: SubtitleCenterStore
    @State private var draft: SubtitleQuery
    @Environment(\.dismiss) private var dismiss

    init(store: SubtitleCenterStore) {
        self.store = store
        // Snapshot the current filters once so cancelling leaves the list untouched.
        _draft = State(initialValue: store.query)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("类型", selection: $draft.type) {
                    Text("全部").tag("")
                    Text("电影").tag("MOV")
                    Text("剧集").tag("TV")
                }
                Picker("来源", selection: $draft.source) {
                    Text("全部").tag("")
                    ForEach(store.result?.sources ?? [], id: \.self) { source in
                        Text(source == "internal" ? "内嵌" : source == "local" ? "本地" :
                                SubtitleCandidate.providerName(source)).tag(source)
                    }
                }
                Picker("语言", selection: $draft.language) {
                    Text("全部").tag("")
                    ForEach(store.result?.languages ?? [], id: \.self) { code in
                        Text(Locale(identifier: "zh_CN").localizedString(forIdentifier: code) ?? code).tag(code)
                    }
                }
                Picker("格式", selection: $draft.format) {
                    Text("全部").tag("")
                    ForEach(store.result?.formats ?? [], id: \.self) { Text($0).tag($0) }
                }
                Button("清空筛选") {
                    draft = SubtitleQuery(section: draft.section, filter: draft.filter, text: draft.text)
                }
            }
            .navigationTitle("筛选字幕").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("应用") { store.query = draft; dismiss() } }
            }
        }
    }
}

struct SubtitleAdjustment: View {
    let store: SubtitleStore
    let row: SubtitleListing.Entry
    @State private var value: String
    @State private var confirming = false

    init(store: SubtitleStore, row: SubtitleListing.Entry) {
        self.store = store
        self.row = row
        // Seed the editable value only once for this subtitle. A refresh must not replace user input.
        _value = State(initialValue: row.sync?.offset_ms.map { String(format: "%.3f", Double($0) / 1000) } ?? "")
    }

    private var offset: Int? {
        guard let seconds = Double(value.replacingOccurrences(of: ",", with: ".")),
              seconds.isFinite, abs(seconds) <= 600 else { return nil }
        let ms = Int((seconds * 1000).rounded())
        return ms == 0 ? nil : ms
    }

    private func timestamp(_ ms: Int) -> String {
        guard ms >= 0 else { return "超出范围" }
        return String(format: "%02d:%02d:%02d.%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("手动调整（秒）")
                TextField("0", text: $value).keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 110)
            }
            Text("正数延后，负数提前。请先核对实际对白。").font(.caption).foregroundStyle(Cinema.quiet)
            if let cues = row.cue_ms, !cues.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 5) {
                    GridRow { Text("原字幕"); Text("调整后") }.foregroundStyle(Cinema.quiet)
                    ForEach(cues, id: \.self) { time in
                        GridRow { Text(timestamp(time)); Text(timestamp(time + (offset ?? 0))) }
                    }
                }.font(.caption.monospacedDigit()).padding(.vertical, 5)
            }
            Button("另存校时版") { confirming = true }
                .buttonStyle(.bordered).disabled(offset == nil || store.busy != nil || store.error != nil)
                .confirmationDialog("按 \(value) 秒调整并保留原字幕？", isPresented: $confirming, titleVisibility: .visible) {
                    Button("确认另存") {
                        if let offset { Task { await store.sync(row, adjusting: offset) } }
                    }
                }
        }.font(.subheadline)
    }
}
