import SwiftUI

struct DownloadDiskUsage: View {
    let disk: DownloadPreview.Disk

    var body: some View {
        if let usage = disk.usage {
            let percent = usage.fraction.formatted(.percent.precision(.fractionLength(0...1)))
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: usage.fraction)
                    .tint(Cinema.vermilion).accessibilityHidden(true)
                Text("已用 \(percent) · \(diskSpace(usage.used)) / \(diskSpace(usage.total))")
                    .font(.caption.monospacedDigit()).foregroundStyle(Cinema.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.bottom, 6)
        }
    }
}

struct VersionConfirmation: View {
    let store: VersionStore
    let plan: DownloadPlan
    let movement: Namespace.ID
    @Binding var sheet: VersionSheet?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var activity: InboxItem?
    @State private var activityError: String?
    private var option: ReleaseOption { plan.option }
    private var cost: String {
        if let size = plan.preview?.size, size > 0 { return diskSpace(size) }
        return option.specs[.size]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(filmLine(option.group, option.sourceLabel, option.target.episode).filmText ?? option.name).font(.headline).lineLimit(2)
                        .matchedGeometryEffect(id: "version", in: movement, properties: .position, anchor: .leading)
                    if !option.advertisedFormats.isEmpty {
                        FilmListFormats(formats: option.advertisedFormats).modifier(VersionReveal())
                    }
                }
                Spacer()
                Text(cost).font(.headline).monospacedDigit().fixedSize()
                    .matchedGeometryEffect(id: "size", in: movement, properties: .position)
            }.padding(.vertical, 15).zIndex(1)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if plan.step == .preview {
                        if let review = plan.preview {
                            settings(review).disabled(plan.busy).modifier(VersionReveal())
                        } else if plan.busy {
                            CinemaLoading("正在核对空间和路径").padding()
                        }
                    } else {
                        tracking
                    }
                    if let message = plan.error ?? activityError {
                        Text(message).foregroundStyle(Cinema.accent).font(.subheadline)
                    }
                }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .animation(reduced ? nil : .snappy(duration: 0.42), value: plan.step)
        .task { if plan.preview == nil { await plan.review() } }
        .task(id: phase == .active && plan.step == .task) {
            if phase == .active && plan.step == .task { await plan.monitor() }
        }
        .sheet(item: $activity, onDismiss: { Task { await plan.verify() } }) { item in
            TaskRecord(session: store.session, initial: item, backTitle: "下载任务") { activity = nil }
                .detailSheet()
        }
    }

    private func row(_ name: String, _ icon: String, _ value: String, _ target: VersionSheet) -> some View {
        Button {
            sheet = target
        } label: {
            HStack(spacing: 8) {
                Label(name, systemImage: icon).foregroundStyle(Cinema.quiet)
                Spacer(minLength: 4)
                Text(value).fontWeight(.medium).multilineTextAlignment(.trailing).lineLimit(3)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet)
            }.font(.subheadline).frame(minHeight: 50).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("versions.\(target.rawValue)")
    }

    private func settings(_ preview: DownloadPreview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            row("下载器", "arrow.down.to.line", preview.downloader ?? "未配置", .client)
            if preview.paused == true {
                Text("此设置会暂停添加的任务").font(.caption).foregroundStyle(Cinema.quiet).padding(.bottom, 6)
            }
            Divider()
            row("下载盘", "externaldrive", preview.volume?.label ?? "未配置", .disk)
            if let disk = preview.volume { DownloadDiskUsage(disk: disk) }
            if let free = preview.volume?.free {
                HStack {
                    Text("本次 " + cost)
                    Spacer()
                    Text("当前可用 " + diskSpace(free))
                }.font(.caption).foregroundStyle(Cinema.quiet).padding(.bottom, 12)
            }
            Divider()
            row("完成后", "folder.badge.gearshape", preview.methodTitle, .method)
                .disabled(preview.canOrganize != true)
            Divider()
            if let issue = preview.issue?.filmText {
                issueView(preview, issue: issue).padding(.top, 18)
            } else {
                HStack {
                    Text(preview.method == "link" ? "入库预览" : "下载位置").font(.headline)
                    Spacer()
                    if preview.download?.filmText != nil { pathButton }
                }.padding(.top, 10).frame(minHeight: 52)
                if preview.linksEpisodes {
                    Text("下载完成后按文件名识别每集，保留做种文件，不覆盖已有文件。无法识别或有冲突的文件可在「动态」中核对。")
                        .font(.subheadline).foregroundStyle(Cinema.quiet).fixedSize(horizontal: false, vertical: true)
                    if let root = preview.libraryRoot?.filmText {
                        Label(root, systemImage: "folder")
                            .font(.caption.monospaced()).foregroundStyle(Cinema.quiet)
                            .lineLimit(2).truncationMode(.middle).padding(.top, 5)
                    }
                } else if preview.method == "link" {
                    let layout =
                        typeSize.isAccessibilitySize || store.versions.count > 1
                        ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                    layout {
                        if let file = store.file {
                            versionCard("保留", filmLine(file.source, file.size), file.formats(forList: true), adding: false)
                        }
                        versionCard("新增", filmLine(option.sourceLabel, cost), option.advertisedFormats, adding: true)
                    }.padding(.bottom, 12)
                    if !store.shelfNote.isEmpty {
                        Text(store.shelfNote).font(.caption).foregroundStyle(Cinema.quiet)
                    }
                    if let path = preview.destination?.filmText {
                        Label((path as NSString).lastPathComponent, systemImage: "folder")
                            .font(.caption.monospaced()).foregroundStyle(Cinema.quiet)
                            .lineLimit(2).truncationMode(.middle).padding(.top, 5)
                    }
                } else {
                    Text("只保存下载文件，不自动写入片库。").font(.subheadline).foregroundStyle(Cinema.quiet)
                }
            }
        }
    }

    private func issueView(_ preview: DownloadPreview, issue: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let remaining = preview.remaining, remaining < 0 {
                Text("空间不足，还差 " + diskSpace(-remaining)).font(.headline)
                Button("换一个下载盘") { sheet = .disk }
            } else {
                Text(issue).font(.subheadline.weight(.medium))
                if let path = preview.conflict?.filmText {
                    Text((path as NSString).lastPathComponent).font(.caption).textSelection(.enabled)
                }
                if preview.conflict?.filmText != nil && preview.rename != true {
                    Button("另存为 \(preview.suffix ?? "新") 版本") {
                        Task { await plan.review(changing: "rename", to: true) }
                    }
                } else if preview.linkUnavailable?.filmText != nil || preview.conflict?.filmText != nil {
                    Button("改为仅下载") { Task { await plan.review(changing: "method", to: "save") } }
                } else {
                    Button("刷新确认") { Task { await plan.review() } }
                }
            }
        }.foregroundStyle(Cinema.accent).padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(Cinema.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }

    private func versionCard(_ tag: String, _ heading: String, _ formats: FilmFormats, adding: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(tag, systemImage: adding ? "plus.circle" : "checkmark.circle")
                .font(.caption.weight(.medium)).foregroundStyle(adding ? Cinema.accent : .green)
            Text(heading).font(.subheadline.weight(.semibold))
            if !formats.isEmpty { FilmListFormats(formats: formats) }
        }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(adding ? Cinema.accent.opacity(0.09) : Cinema.wash, in: RoundedRectangle(cornerRadius: 15))
    }

    private var pathButton: some View {
        Button {
            sheet = .paths
        } label: {
            HStack {
                Text("路径详情")
                Image(systemName: "chevron.right")
            }.font(.footnote).frame(minHeight: 44)
        }.foregroundStyle(Cinema.quiet)
    }

    @ViewBuilder private var footer: some View {
        VersionDock {
            if plan.step == .pending {
                Text("暂停重复提交").font(.footnote)
            } else if plan.step == .task {
                Button("查看动态") { Task { await openActivity() } }.frame(minHeight: 44)
            } else if let remaining = plan.preview?.remaining, remaining >= 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text("下载后预计可用").font(.caption).foregroundStyle(Cinema.quiet)
                    Text(diskSpace(remaining)).font(.headline).monospacedDigit()
                }
            } else {
                Button("更换版本") { store.back() }.disabled(plan.busy)
            }
        } action: {
            if plan.step == .preview {
                if plan.error != nil {
                    VersionAction(title: "刷新确认", symbol: "arrow.clockwise") { Task { await plan.review() } }
                        .disabled(plan.busy)
                } else {
                    VersionAction(title: plan.busy && plan.preview != nil ? "处理中…" : "添加下载", symbol: "arrow.down.to.line") {
                        Task { await plan.submit() }
                    }.disabled(!plan.canSubmit).opacity(plan.canSubmit ? 1 : 0.5)
                        .matchedGeometryEffect(id: "delivery", in: movement)
                        .accessibilityIdentifier("versions.submit")
                }
            } else if plan.step == .pending || plan.receipt?.control == nil || plan.error != nil {
                VersionAction(title: "核对任务", symbol: "arrow.clockwise") { Task { await plan.verify() } }
                    .disabled(plan.busy).accessibilityIdentifier("versions.verify")
            } else {
                let pause = plan.receipt?.control == "pause"
                VersionAction(title: pause ? "暂停下载" : "继续下载", symbol: pause ? "pause.fill" : "play.fill") {
                    Task { await plan.control() }
                }.disabled(plan.busy).accessibilityIdentifier("versions.control")
            }
        }
    }

    private var tracking: some View {
        let task = plan.receipt
        let progress = task?.live.map { min(100, max(0, $0.progress)) }
        let state = task?.state ?? "manual"
        let done = ["complete", "sorted", "ready"].contains(state)
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Circle().stroke(Cinema.wash, lineWidth: 7)
                if let progress {
                    Circle().trim(from: 0, to: progress / 100).stroke(
                        Cinema.accent, style: .init(lineWidth: 7, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    Text("\(Int(progress))%").font(.title2.bold()).monospacedDigit().contentTransition(.numericText())
                } else {
                    Image(systemName: done ? "checkmark" : "clock").font(.largeTitle).foregroundStyle(Cinema.accent)
                }
            }.frame(width: 96, height: 96).background(Cinema.paper, in: Circle())
                .matchedGeometryEffect(id: "delivery", in: movement)
                .frame(maxWidth: .infinity).padding(.top, 20).zIndex(1)
            VStack(alignment: .leading, spacing: 12) {
                Text(plan.uncertain ? "提交结果待确认" : InboxItem.label(state))
                    .font(.headline).frame(maxWidth: .infinity).accessibilityIdentifier("versions.status")
                if plan.uncertain {
                    Text("下载器可能已经收到任务，请先核对原任务。")
                } else if let task {
                    if let live = task.live, let progress {
                        let speed = ByteCountFormatter.string(fromByteCount: Int64(live.speed), countStyle: .file)
                        Text(
                            filmLine(
                                diskSpace(Int64(Double(plan.preview?.size ?? 0) * progress / 100)) + " / " + cost,
                                state == "running" ? speed + "/s" : nil)
                        )
                        .font(.subheadline).monospacedDigit().foregroundStyle(Cinema.quiet).frame(maxWidth: .infinity)
                    }
                    Divider()
                    Label(plan.preview?.task != nil ? "已关联原任务，没有重复添加" : "已记录任务", systemImage: "checkmark.circle")
                    Label(
                        filmLine(plan.preview?.downloader ?? task.client, plan.preview?.volume?.label),
                        systemImage: "externaldrive")
                    Label(task.options.methodTitle, systemImage: "folder")
                    if plan.preview?.download?.filmText != nil { pathButton }
                }
            }.modifier(VersionReveal())
        }.font(.subheadline)
    }

    private func openActivity() async {
        guard let id = plan.receipt?.id else { return }
        do {
            let result: InboxPage = try await store.session.api.companion("activity", query: ["item": String(id)])
            activity = result.items.first { $0.id == id }
            activityError = activity == nil ? "暂未找到这条动态" : nil
        } catch { activityError = error.localizedDescription }
    }
}
