import SwiftUI

struct TVVersions: View {
    @State private var store: VersionStore
    @Environment(TVNavigation.self) private var nav
    @FocusState private var focusedID: Int?
    private var active: ReleaseOption? { store.current }

    init(session: CompanionSession, entry: VersionEntry) {
        _store = State(initialValue: VersionStore(session: session, entry: entry))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 54) {
            VStack(alignment: .leading, spacing: 24) {
                TVCover(title: store.title, path: store.backdrop ?? store.entry.poster,
                        note: filmLine(store.entry.year, active?.target.episode), height: 309)
                TVHeading(title: "片库对照", note: store.shelfNote)
                if let file = store.file {
                    if store.versions.count > 1 {
                        Menu("已有版本 \(store.fileIndex + 1) / \(store.versions.count)") {
                            ForEach(Array(store.versions.enumerated()), id: \.offset) { index, version in
                                Button(filmLine("版本 \(index + 1)", version.spec, version.size)) { store.fileIndex = index }
                            }
                        }
                    }
                    TVFileLabel(file: file)
                }
                if let active {
                    Text("发布原名").foregroundStyle(Cinema.quiet)
                    Text(active.name).font(.system(size: 25)).lineLimit(4)
                    let cautions = active.unsupported(by: store.preferences.profile)
                    if !cautions.isEmpty {
                        Text("当前播放偏好未启用 " + cautions.joined(separator: "、")).foregroundStyle(Cinema.accent)
                    }
                }
            }.frame(width: 640)
            VStack(alignment: .leading, spacing: 20) {
                TVHeading(title: "选择资源", note: store.loading ? nil : "\(store.releases.count) 个结果")
                if store.loading {
                    CinemaLoading("正在搜索资源")
                } else if store.releases.isEmpty {
                    if let failure = store.failure {
                        TVMessage(text: failure, action: "重新核对") { Task { await store.load() } }
                    }
                } else {
                    HStack(spacing: 14) {
                        ForEach(VersionStore.Sort.allCases, id: \.self) { sort in
                            Button(sort.rawValue) { store.order = sort }.buttonStyle(TVButton(selected: sort == store.order))
                        }
                    }
                    if let issue = store.preferenceError {
                        Button(issue) { Task { await store.updatePreferences() } }.buttonStyle(TVButton())
                    }
                    if !store.session.can("下载管理") {
                        Text("当前账号只能浏览资源").foregroundStyle(Cinema.quiet)
                    }
                    ScrollView {
                        LazyVStack(spacing: 24) {
                            ForEach(store.ordered) { option in
                                Button {
                                    inspect(option)
                                    guard option.available != false, store.session.can("下载管理") else { return }
                                    let plan = DownloadPlan(session: store.session, searchID: store.entry.searchID, option: option)
                                    nav.push(.confirm(plan, comparison: store.file))
                                } label: {
                                    TVResourceRow(option: option, score: store.score(option).label)
                                }
                                .focused($focusedID, equals: option.id)
                                .buttonStyle(TVButton(tile: true)).accessibilityIdentifier("resource.\(option.id)")
                            }
                        }.padding(15)
                    }.focusSection()
                }
            }
        }
        .padding(.top, 38)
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
        .task(id: store.target) { await store.refreshLibrary() }
    }

    private func inspect(_ option: ReleaseOption) {
        guard active?.id != option.id else { return }
        // Select the new row first so moving within a title keeps the chosen library file.
        store.toggle(option)
        if let prior = store.selected.first(where: { $0.id != option.id }) { store.toggle(prior) }
    }
}

private struct TVResourceRow: View {
    let option: ReleaseOption
    var score: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 20) {
                Text(option.title).font(.system(size: 32, weight: .semibold)).lineLimit(1)
                Spacer()
                Text(option.specs[.size]).monospacedDigit()
            }
            HStack {
                FilmListFormats(formats: option.advertisedFormats, detail: true)
                Spacer()
                if let score { Text("推荐分 " + score).foregroundStyle(Cinema.accent) }
            }
            Text(filmLine(option.available == false ? "不可用" : nil, option.target.episode,
                          option.group == option.specs[.site] ? nil : option.group,
                          option.specs[.site], option.seeds.map { "做种 \($0)" }, option.promotion))
                .lineLimit(1).foregroundStyle(Cinema.quiet).font(.system(size: 25))
        }.padding(29)
    }
}

struct TVConfirmation: View {
    let plan: DownloadPlan
    let comparison: FilmHoldings.Version?
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(alignment: .top, spacing: 65) {
            VStack(alignment: .leading, spacing: 30) {
                TVHeading(title: plan.step == .preview ? "确认下载" : "下载任务")
                TVResourceRow(option: plan.option).background(Cinema.surface, in: .rect(cornerRadius: 22))
                Text(plan.option.name).font(.system(size: 27)).foregroundStyle(Cinema.quiet).lineLimit(6)
                if plan.step == .preview {
                    Text("画质与音轨来自发布信息，实际规格以入库后检查为准。").font(.system(size: 25)).foregroundStyle(Cinema.quiet)
                    if let comparison {
                        Text("片库对照").font(Cinema.heading(34))
                        TVFileLabel(file: comparison)
                    }
                }
            }.frame(width: 645)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if plan.step == .pending {
                        Text("尚未确认提交结果").font(Cinema.heading(44))
                        Text("下载器可能已接受请求。请先核对任务，避免重复添加。")
                        Button("核对任务") { Task { await plan.verify() } }.disabled(plan.busy)
                            .accessibilityIdentifier("download.verify")
                    } else if let receipt = plan.receipt {
                        TVHeading(title: InboxItem.label(receipt.state), note: receipt.client)
                        Text(filmLine(receipt.options.disk, receipt.options.methodTitle))
                        if let live = receipt.live {
                            ProgressView(value: min(100, max(0, live.progress)), total: 100)
                        }
                        if plan.session.hasInbox {
                            Button("查看下载进度", systemImage: "arrow.down.circle") { nav.push(.activity(receipt.id)) }
                                .accessibilityIdentifier("download.activity")
                        }
                        Button("核对任务") { Task { await plan.verify() } }.disabled(plan.busy)
                    } else if let preview = plan.preview {
                        settings(preview)
                        if plan.busy { CinemaLoading("正在核对下载任务") }
                        Button("添加下载", systemImage: "arrow.down.to.line") { Task { await plan.submit() } }
                            .disabled(!plan.canSubmit || preview.conflict?.filmText != nil && preview.method == "link")
                            .accessibilityIdentifier("download.submit")
                        Button("返回选版") { dismiss() }.disabled(plan.busy)
                    } else if plan.busy {
                        CinemaLoading("正在核对磁盘空间")
                    }
                    if let message = plan.error {
                        Text(message).foregroundStyle(Cinema.accent)
                        if plan.step == .preview { Button("重新预览") { Task { await plan.review() } } }
                    }
                }.buttonStyle(TVButton()).padding(17)
            }
        }.padding(.top, 60)
        .task { if plan.preview == nil && plan.step == .preview { await plan.review() } }
        .task(id: phase == .active && plan.step == .task) {
            if phase == .active && plan.step == .task { await plan.monitor() }
        }
        .onExitCommand { if !plan.busy { dismiss() } }
    }

    @ViewBuilder private func settings(_ preview: DownloadPreview) -> some View {
        TVHeading(title: "下载设置", note: diskSpace(preview.size))
        HStack(spacing: 24) {
            Menu(preview.downloader ?? "选择下载器") {
                ForEach(preview.profiles ?? []) { profile in
                    Button(profile.label) { Task { await plan.review(changing: "setting", to: profile.id) } }
                }
            }
            Menu(preview.volume?.label ?? "选择下载盘") {
                ForEach(preview.disks ?? []) { disk in
                    Button(filmLine(disk.label, disk.free.map(diskSpace))) {
                        Task { await plan.review(changing: "disk", to: disk.id) }
                    }
                }
            }
        }.disabled(plan.busy)
        if let disk = preview.volume {
            if let usage = disk.usage { ProgressView(value: usage.fraction) }
            if let free = disk.free, let remaining = preview.remaining {
                Text(remaining >= 0 ? "可用 \(diskSpace(free))，下载后剩余 \(diskSpace(remaining))" : "磁盘空间不足")
                    .foregroundStyle(remaining >= 0 ? Cinema.quiet : Cinema.accent)
            } else { Text("无法确认可用空间").foregroundStyle(Cinema.accent) }
        }
        HStack(spacing: 22) {
            if preview.canOrganize == true {
                Button(DownloadPreview.methodTitle("link", episodePack: preview.episodePack)) {
                    Task { await plan.review(changing: "method", to: "link") }
                }.buttonStyle(TVButton(selected: preview.method == "link"))
            }
            Button("仅下载") { Task { await plan.review(changing: "method", to: "save") } }
                .buttonStyle(TVButton(selected: preview.method == "save"))
        }.disabled(plan.busy)
        if preview.paused == true { Text("该任务将以暂停状态添加。") }
        if let issue = preview.issue?.filmText ?? (preview.method == "link" ? preview.conflict?.filmText : nil) {
            Text(issue).foregroundStyle(Cinema.accent)
            Button("重新核对") { Task { await plan.review() } }.disabled(plan.busy)
        } else {
            if let path = preview.method == "link" ? preview.destination ?? preview.libraryRoot : preview.download {
                Text(path).font(.system(size: 24)).lineLimit(3).truncationMode(.middle)
            }
            Text(preview.method == "link" ? "保留现有版本和做种文件，完成后硬链接入库。" : "下载完成后不自动整理入库。")
                .foregroundStyle(Cinema.quiet)
        }
    }
}
