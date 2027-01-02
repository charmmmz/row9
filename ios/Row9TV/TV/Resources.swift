import SwiftUI

struct TVResourceContext {
    let title: String
    let artwork: String?
    let year: String?
    let file: FilmHoldings.Version?

    @MainActor init(_ store: VersionStore) {
        title = store.title.filmText ?? store.current?.media.filmText ?? "下载资源"
        artwork = store.backdrop?.filmText ?? store.entry.poster
        year = store.entry.year
        file = store.file
    }
}

struct TVVersions: View {
    @State private var store: VersionStore
    @State private var filters = TVResourceFilters()
    @State private var pinned: ReleaseOption?
    @State private var returnTo: Int?
    @Environment(TVNavigation.self) private var nav
    @FocusState private var focusedID: Int?
    @FocusState private var focusedSort: VersionStore.Sort?
    @FocusState private var comparisonFocused: Bool
    private var active: ReleaseOption? { store.current }

    init(session: CompanionSession, entry: VersionEntry) {
        _store = State(initialValue: VersionStore(session: session, entry: entry))
    }

    var body: some View {
        let rows = filters.apply(to: store.ordered)
        let note = filters.count == 0 ? "\(rows.count) 个结果" :
            filmLine("\(rows.count) / \(store.releases.count) 个结果", filters.resolution, filters.source, filters.size?.rawValue)
        HStack(alignment: .top, spacing: 54) {
            VStack(alignment: .leading, spacing: 24) {
                let context = TVResourceContext(store)
                TVCover(title: context.title, path: context.artwork,
                        note: filmLine(context.year, active?.target.episode), height: pinned == nil ? 309 : 235)
                if let pinned {
                    TVResourceDifferences(pinned: pinned, current: rows.isEmpty ? nil : active, libraryNote: libraryNote) {
                        self.pinned = nil
                        if !rows.isEmpty { focusedID = active?.id }
                    }
                } else if store.file != nil || !store.shelfNote.isEmpty {
                    library
                }
            }
            .frame(width: 640)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .focusSection()
            .focused($comparisonFocused)
            VStack(alignment: .leading, spacing: 20) {
                if store.loading {
                    CinemaLoading("正在搜索资源")
                } else if store.releases.isEmpty {
                    if let failure = store.failure, store.canRetryLoad {
                        TVMessage(text: failure, action: "重新核对") { Task { await store.load() } }
                    } else if let message = store.failure ?? store.emptyTitle {
                        TVMessage(text: message)
                    }
                } else {
                    TVHeading(title: "选择资源", note: note)
                    controls
                    if let issue = store.preferenceError {
                        Button(issue) { Task { await store.updatePreferences() } }.buttonStyle(TVButton())
                    }
                    if !store.session.can("下载管理") {
                        Text("当前账号只能浏览资源").foregroundStyle(Cinema.quiet)
                    }
                    if rows.isEmpty {
                        TVMessage(text: "没有符合条件的资源", action: "清空筛选") {
                            filters = TVResourceFilters()
                            focusedID = active?.id
                        }
                        .focusSection()
                    } else {
                        results(rows)
                    }
                }
            }
        }
        .padding(.top, 38)
        .tvHorizontalMove { direction in
            guard direction == .right, comparisonFocused, let id = active?.id,
                  rows.contains(where: { $0.id == id }) else { return nil }
            return { focusedID = id }
        }
        .tvVerticalMove { direction in
            guard store.preferenceError == nil, let first = rows.first else { return nil }
            if direction == .up, focusedID == first.id {
                return { focusedSort = store.order }
            }
            if direction == .down, focusedSort != nil {
                return { focusedID = first.id }
            }
            return nil
        }
        .onAppear {
            if let returnTo { focusedID = returnTo; self.returnTo = nil }
        }
        .onChange(of: filters) {
            if let first = rows.first, !rows.contains(where: { $0.id == active?.id }) { inspect(first) }
        }
        .task {
            guard store.releases.isEmpty else { return }
            async let preferences: Void = store.updatePreferences()
            await store.load()
            await preferences
            if !Task.isCancelled, let first = store.ordered.first, active == nil {
                inspect(first)
                focusedID = first.id
            }
        }
        .onChange(of: focusedID) {
            if let option = store.releases.first(where: { $0.id == focusedID }) { inspect(option) }
        }
        .task(id: store.target) {
            let previous = store.file
            await store.refreshLibrary()
            guard !Task.isCancelled, let previous else { return }
            let matches = store.versions.enumerated().filter { _, file in
                guard file.item_id == previous.item_id else { return false }
                if let key = previous.file_key?.filmText { return file.file_key == key }
                return previous.displayPath != nil && previous.displayPath == file.displayPath
            }
            if matches.count == 1, let match = matches.first { store.fileIndex = match.offset }
        }
    }

    private var libraryNote: String {
        guard let file = store.file else { return store.shelfNote }
        return filmLine("片库 · 版本 \(store.fileIndex + 1)", file.size, file.sourceLabel)
    }

    @ViewBuilder private var library: some View {
        TVHeading(title: "片库对照", note: store.shelfNote)
        if let file = store.file {
            if store.versions.count > 1 {
                Menu("已有版本 \(store.fileIndex + 1) / \(store.versions.count)") {
                    ForEach(Array(store.versions.enumerated()), id: \.offset) { index, version in
                        Button(filmLine("版本 \(index + 1)", version.spec, version.size)) { store.fileIndex = index }
                    }
                }
            }
            TVFileLabel(file: file, showInference: true)
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            HStack(spacing: 0) {
                ForEach(VersionStore.Sort.allCases, id: \.self) { sort in
                    Button { store.order = sort } label: {
                        Text(sort.rawValue).font(.system(size: 28, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, minHeight: 59)
                    }
                    .buttonStyle(TVSegmentButton(selected: sort == store.order))
                    .focused($focusedSort, equals: sort)
                }
            }
            .padding(6).background(Cinema.surface, in: .capsule)
            TVResourceFilterMenu(releases: store.releases, filters: $filters)
                .fixedSize()
        }
    }

    private func results(_ rows: [ReleaseOption]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 24) {
                    ForEach(rows) { option in
                        candidate(option)
                            .tvAlignRow(when: focusedID == option.id)
                    }
                }.padding(15)
            }
            .focusSection()
            .onChange(of: rows.map(\.id)) {
                if let id = rows.first(where: { $0.id == active?.id })?.id ?? rows.first?.id {
                    proxy.scrollTo(id, anchor: .top)
                }
            }
        }
    }

    private func candidate(_ option: ReleaseOption) -> some View {
        let fixed = pinned?.id == option.id
        return Button {
            inspect(option)
            guard option.available != false, store.session.can("下载管理") else { return }
            let plan = DownloadPlan(session: store.session, searchID: store.entry.searchID, option: option)
            returnTo = option.id
            nav.push(.confirm(plan, TVResourceContext(store)))
        } label: {
            let current = active?.id == option.id
            TVResourceRow(option: option, episode: option.target.episode, score: store.score(option).label,
                          pinned: fixed, showName: current,
                          cautions: current ? option.unsupported(by: store.preferences.profile) : [])
                .padding(29)
        }
        .focused($focusedID, equals: option.id)
        .buttonStyle(TVButton(tile: true, zoom: false, restingFill: .clear))
        .accessibilityIdentifier("resource.\(option.id)")
        .contextMenu {
            if !fixed {
                Button(pinned == nil ? "固定这条作对比" : "改为固定这条", systemImage: "pin") { pinned = option }
                    .accessibilityIdentifier("resource.pin")
            }
            if pinned != nil {
                Button("取消固定", systemImage: "pin.slash") { pinned = nil }
            }
        }
    }

    private func inspect(_ option: ReleaseOption) {
        guard active?.id != option.id else { return }
        // Select the new row first so moving within a title keeps the chosen library file.
        store.toggle(option)
        if let prior = store.selected.first(where: { $0.id != option.id }) { store.toggle(prior) }
    }
}

extension ReleaseOption {
    var tvReleaseHeading: String {
        // The picture mark already identifies these resolutions. SD alone
        // cannot distinguish 480p from 576p, so keep the exact title there.
        guard let mark = advertisedFormats.resolutionMark, mark != .sd, !sourceLabel.isEmpty else { return title }
        let prefix = (specs[.resolution] == "2160p" ? "4K" : specs[.resolution]) + " "
        return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
    }
}

private struct TVResourceRow: View {
    let option: ReleaseOption
    var episode: String?
    var score: String?
    var pinned = false
    var showName = false
    var cautions: [String] = []
    var confirmedSize: Int64?
    var showsSize = true

    private var size: String {
        if let confirmedSize, confirmedSize > 0 { return diskSpace(confirmedSize) }
        return option.specs[.size]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                Text(option.tvReleaseHeading).font(.system(size: 32, weight: .semibold)).lineLimit(1)
                    .truncationMode(.middle).accessibilityLabel(option.title)
                if showName, let name = option.name.filmText, name != option.title {
                    Text(name).font(.system(size: 26, weight: .medium)).foregroundStyle(Cinema.ink.opacity(0.80))
                        .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                        .accessibilityLabel("发布原名 · \(name)")
                }
                Spacer()
                if !cautions.isEmpty {
                    Text("播放待确认 · " + cautions.joined(separator: "、"))
                        .font(.system(size: 25)).foregroundStyle(Cinema.accent).layoutPriority(1)
                }
                if pinned {
                    Image(systemName: "pin.fill").font(.system(size: 25)).foregroundStyle(Cinema.accent)
                        .accessibilityLabel("已固定")
                }
                if showsSize {
                    Text(size).font(.system(size: 30, weight: .semibold)).monospacedDigit().fixedSize()
                }
            }
            let formats = FilmListFormats(formats: option.advertisedFormats, detail: true)
            let source = Text(filmLine(option.available == false ? "不可用" : nil, episode,
                                       option.group == option.specs[.site] ? nil : option.group,
                                       option.specs[.site], option.seeds.map { "做种 \($0)" }, option.promotion))
                .font(.system(size: 26, weight: .medium)).monospacedDigit().foregroundStyle(Cinema.ink.opacity(0.80))
            let rating = score.map {
                Text("推荐分 " + $0).font(.system(size: 27, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(showName ? Cinema.ink : Cinema.quiet)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 25) {
                    formats.fixedSize()
                    source.fixedSize()
                    Spacer()
                    rating?.fixedSize()
                }
                VStack(alignment: .leading, spacing: 17) {
                    HStack {
                        formats
                        Spacer()
                        rating
                    }
                    source
                }
            }
        }
    }
}

struct TVReceiptProgress {
    let value: Double
    let note: String

    init?(_ receipt: DownloadReceipt, size: Int64?, now: TimeInterval = Date().timeIntervalSince1970) {
        guard receipt.monitoring, let live = receipt.live, live.progress.isFinite, live.progress >= 0 else { return nil }
        let running = receipt.state == "running"
        if running, let at = live.at, now - at > 60 { return nil }
        value = min(100, live.progress)
        let speed = running && live.speed >= 0 && live.speed < Double(Int64.max)
            ? QueueTransfer.speed(Int64(live.speed)) : nil
        note = filmLine(QueueTransfer.tvAmount(size: size, progress: value), speed)
    }
}

enum TVDownloadField: Hashable {
    case downloader, disk, link, save, back
}

extension DownloadPreview {
    var tvCanChooseDownloader: Bool { profiles?.contains { $0.id != setting } == true }
    var tvCanChooseDisk: Bool { disks?.contains { $0.id != disk } == true }

    // Never land on Submit when an option disappears or a conflict is resolved.
    var tvInitialField: TVDownloadField {
        if tvCanChooseDownloader { return .downloader }
        if tvCanChooseDisk { return .disk }
        if canOrganize == true { return method == "save" ? .save : .link }
        return .back
    }
}

struct TVConfirmation: View {
    let plan: DownloadPlan
    let context: TVResourceContext
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @FocusState private var field: TVDownloadField?

    private var episode: String {
        plan.preview?.episode?.filmText?.uppercased().filter { !$0.isWhitespace } ?? plan.option.target.episode
    }

    var body: some View {
        let progress = plan.receipt.flatMap { TVReceiptProgress($0, size: receiptSize) }
        HStack(alignment: .top, spacing: 65) {
            VStack(alignment: .leading, spacing: 22) {
                TVCover(title: plan.preview?.title?.filmText ?? context.title,
                        path: context.artwork ?? plan.preview?.backdrop,
                        note: filmLine(plan.preview?.released?.filmText ?? context.year, episode), height: 208)
                TVPagedScrollView(label: "滚动查看资源和片库文件", inset: 4) {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("发布标注").font(Cinema.heading(34))
                        TVResourceRow(option: plan.option, confirmedSize: plan.preview?.size,
                                      showsSize: progress == nil || receiptSize == nil)
                            .padding(.trailing, 14)
                        if let name = plan.option.name.filmText {
                            Text(name).font(.system(size: 26)).foregroundStyle(Cinema.quiet).padding(.trailing, 14)
                        }
                        if plan.step == .preview, let file = context.file, episode == plan.option.target.episode {
                            Divider()
                            Text("片库对照").font(Cinema.heading(34))
                            TVFileLabel(file: file, filenameLineLimit: nil, showInference: true)
                                .padding(.trailing, 12)
                        }
                    }
                }
            }.frame(width: 645)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if plan.step == .pending {
                        Text("可能已提交，请勿重复添加").font(Cinema.heading(44))
                        verification
                    } else if let receipt = plan.receipt {
                        let status = filmLine(plan.preview?.task == nil ? nil : "已有任务", InboxItem.label(receipt.state))
                        TVHeading(title: status, note: receipt.client)
                        let disk = plan.preview?.disks?.first { $0.id == receipt.options.disk }
                        Text(filmLine(disk?.label ?? receipt.options.disk, receipt.options.methodTitle))
                            .foregroundStyle(Cinema.quiet)
                        if let progress {
                            TVTransferMeter(value: progress.value, note: progress.note, prominent: true)
                                .padding(.vertical, 14)
                        } else if receipt.monitoring, receipt.state != "paused", !plan.busy, plan.error == nil {
                            Label("等待下载器更新", systemImage: "clock").foregroundStyle(Cinema.quiet)
                        }
                        if plan.session.hasInbox {
                            Button("查看任务详情", systemImage: "arrow.down.circle") { nav.push(.activity(receipt.id)) }
                                .accessibilityIdentifier("download.activity")
                        }
                        verification
                    } else {
                        TVHeading(title: "确认下载")
                        if let preview = plan.preview { settings(preview) }
                        if plan.operation == .review {
                            CinemaLoading("正在核对磁盘空间").frame(minHeight: 68)
                        } else if plan.operation == .submit {
                            CinemaLoading("正在添加下载").frame(minHeight: 68)
                        } else if let preview = plan.preview {
                            Button("添加下载", systemImage: "arrow.down.to.line") { Task { await plan.submit() } }
                                .disabled(!plan.canSubmit || preview.conflict?.filmText != nil && preview.method == "link")
                                .accessibilityIdentifier("download.submit")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .focusSection()
                        }
                        if plan.preview != nil {
                            Button("返回选版") { dismiss() }.disabled(plan.busy)
                                .focused($field, equals: .back)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .focusSection()
                        }
                    }
                    if !plan.busy, let message = plan.error {
                        Text(message).foregroundStyle(Cinema.accent)
                        if plan.step == .preview { Button("重新预览") { Task { await plan.review() } } }
                    }
                }.buttonStyle(TVButton()).padding(17)
            }
        }.padding(.top, 60)
        .onChange(of: plan.preview?.tvInitialField) { _, current in
            if let current, plan.step == .preview { field = current }
        }
        .onChange(of: plan.preview?.rename) { _, renamed in
            // Keep the next press away from Submit when the conflict button disappears.
            if renamed == true, plan.step == .preview { field = plan.preview?.tvInitialField }
        }
        .task { if plan.preview == nil && plan.step == .preview { await plan.review() } }
        .task(id: phase == .active && plan.step == .task) {
            if phase == .active && plan.step == .task { await plan.monitor() }
        }
        .onExitCommand { if !plan.busy { dismiss() } }
    }

    private var receiptSize: Int64? {
        if let size = plan.preview?.size, size > 0 { return size }
        guard let bytes = plan.option.bytes, bytes > 0, bytes < Double(Int64.max) else { return nil }
        return Int64(bytes)
    }

    @ViewBuilder private var verification: some View {
        if plan.operation == .verify {
            CinemaLoading("正在核对任务").frame(minHeight: 68)
        } else {
            Button("核对任务") { Task { await plan.verify() } }.disabled(plan.busy)
                .accessibilityIdentifier("download.verify")
        }
    }

    @ViewBuilder private func settings(_ preview: DownloadPreview) -> some View {
        if preview.tvCanChooseDownloader || preview.tvCanChooseDisk {
            HStack(spacing: 24) {
                if preview.tvCanChooseDownloader {
                    Menu(preview.downloader ?? "选择下载器") {
                        ForEach(preview.profiles ?? []) { profile in
                            Button(profile.label) { Task { await plan.review(changing: "setting", to: profile.id) } }
                        }
                    }.focused($field, equals: .downloader)
                        .accessibilityLabel("下载器").accessibilityValue(preview.downloader ?? "")
                        .accessibilityIdentifier("download.downloader")
                } else if let downloader = preview.downloader {
                    Text(downloader)
                }
                if preview.tvCanChooseDisk {
                    Menu(preview.volume?.label ?? "选择下载盘") {
                        ForEach(preview.disks ?? []) { disk in
                            Button(filmLine(disk.label, disk.free.map(diskSpace))) {
                                Task { await plan.review(changing: "disk", to: disk.id) }
                            }
                        }
                    }.focused($field, equals: .disk)
                        .accessibilityLabel("下载盘").accessibilityValue(preview.volume?.label ?? "")
                        .accessibilityIdentifier("download.disk")
                } else if let disk = preview.volume {
                    Text(disk.label)
                }
            }.disabled(plan.busy)
        } else if let summary = filmLine(preview.downloader, preview.volume?.label).filmText {
            Text(summary)
        }
        if let disk = preview.volume {
            if let usage = disk.usage { ProgressView(value: usage.fraction) }
            if let free = disk.free, let remaining = preview.remaining {
                Text(remaining >= 0 ? "可用 \(diskSpace(free))，下载后剩余 \(diskSpace(remaining))" : "磁盘空间不足")
                    .foregroundStyle(remaining >= 0 ? Cinema.quiet : Cinema.accent)
            } else { Text("无法确认可用空间").foregroundStyle(Cinema.accent) }
        }
        if preview.canOrganize == true {
            HStack(spacing: 22) {
                Button(DownloadPreview.methodTitle("link", episodePack: preview.episodePack)) {
                    Task { await plan.review(changing: "method", to: "link") }
                }.buttonStyle(TVButton(selected: preview.method == "link"))
                    .focused($field, equals: .link)
                Button("仅下载") {
                    Task { await plan.review(changing: "method", to: "save") }
                }.buttonStyle(TVButton(selected: preview.method == "save"))
                    .focused($field, equals: .save)
            }.disabled(plan.busy)
        } else if preview.method == "save" {
            Text("仅下载，不自动入库")
        }
        if preview.paused == true { Text("该任务将以暂停状态添加。") }
        if let issue = preview.issue?.filmText ?? (preview.method == "link" ? preview.conflict?.filmText : nil) {
            Text(issue).foregroundStyle(Cinema.accent)
            if preview.method == "link", preview.canOrganize == true, plan.session.can("媒体整理"),
               let conflict = preview.conflict?.filmText, !preview.linksEpisodes {
                Text((conflict as NSString).lastPathComponent)
                    .font(.system(size: 24)).lineLimit(2).truncationMode(.middle)
                if preview.rename != true {
                    Button("预览另存为 \(preview.suffix?.filmText ?? "新") 版本") {
                        Task { await plan.review(changing: "rename", to: true) }
                    }
                    .disabled(plan.busy)
                    .accessibilityIdentifier("download.rename")
                } else {
                    Text("另存文件名也已占用，可选择仅下载。").foregroundStyle(Cinema.quiet)
                }
            } else {
                Button("重新核对") { Task { await plan.review() } }.disabled(plan.busy)
            }
        } else {
            if let path = preview.method == "link" ? preview.destination ?? preview.libraryRoot : preview.download {
                Text(path).font(.system(size: 24)).lineLimit(3).truncationMode(.middle)
            }
            if preview.canOrganize == true {
                Text(preview.method == "link" ? "保留现有版本和做种文件，完成后硬链接入库。" : "下载完成后不自动整理入库。")
                    .foregroundStyle(Cinema.quiet)
            }
        }
    }
}
