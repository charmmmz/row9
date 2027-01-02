import SwiftUI

extension DownloadPreview {
    var canChangeClient: Bool { profiles?.contains { $0.id != setting } == true }
    var canChangeDisk: Bool { disks?.contains { $0.id != disk } == true }
    var fixedDiskWithUsage: Disk? {
        guard !canChangeDisk, let volume, volume.usage != nil else { return nil }
        return volume
    }
}

struct DownloadDiskUsage: View {
    let disk: DownloadPreview.Disk

    var body: some View {
        if let usage = disk.usage {
            let percent = usage.fraction.formatted(.percent.precision(.fractionLength(0...1)))
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: usage.fraction)
                    .tint(Cinema.quiet).accessibilityHidden(true)
                Text("已用 \(percent) · \(diskSpace(usage.used)) / \(diskSpace(usage.total))")
                    .font(.caption.monospacedDigit()).foregroundStyle(Cinema.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.bottom, 6)
        }
    }
}

private struct FixedDiskUsage<Content: View>: View {
    let disk: DownloadPreview.Disk
    @ViewBuilder let content: () -> Content
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button {
            withAnimation(CinemaDisclosure.motion(reduceMotion: reduced)) { expanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                content()
                Image(systemName: "chevron.down").font(.caption).frame(width: 16).foregroundStyle(Cinema.quiet)
                    .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }
        .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
        .accessibilityIdentifier("versions.\(VersionSheet.disk.rawValue)")
        .accessibilityValue(expanded ? "已展开" : "已收起")
        DownloadDiskUsage(disk: disk).cinemaReveal(expanded)
    }
}

struct VersionConfirmation: View {
    let store: VersionStore
    let plan: DownloadPlan
    @Binding var sheet: VersionSheet?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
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
                    if !option.advertisedFormats.isEmpty {
                        FilmListFormats(formats: option.advertisedFormats)
                    }
                }
                Spacer()
                Text(cost).font(.title3.weight(.semibold)).monospacedDigit().fixedSize()
            }.padding(.vertical, 15).zIndex(1)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if plan.step == .preview {
                        if let review = plan.preview {
                            settings(review).disabled(plan.busy)
                        } else if plan.busy {
                            CinemaLoading("正在核对空间和路径").padding()
                        }
                    } else {
                        tracking
                    }
                    if let message = plan.error ?? activityError {
                        Text(message).foregroundStyle(Cinema.failure).font(.subheadline)
                    }
                }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .task { if plan.preview == nil { await plan.review() } }
        .task(id: phase == .active && plan.step == .task) {
            if phase == .active && plan.step == .task { await plan.monitor() }
        }
        .sheet(item: $activity, onDismiss: { Task { await plan.verify() } }) { item in
            TaskRecord(session: store.session, initial: item, backTitle: "下载任务") { activity = nil }
                .detailSheet()
        }
    }

    @ViewBuilder private func row(
        _ name: String, _ value: String, _ target: VersionSheet, opensPanel: Bool, note: String? = nil,
        fixedDisk: DownloadPreview.Disk? = nil
    ) -> some View {
        let content = HStack(spacing: 8) {
            Text(name).foregroundStyle(Cinema.quiet)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(value).fontWeight(.medium).multilineTextAlignment(.trailing).lineLimit(3)
                if let note { Text(note).font(.footnote.monospacedDigit()).foregroundStyle(Cinema.quiet) }
            }
            if fixedDisk == nil {
                let arrow = Image(systemName: "chevron.right").font(.caption).frame(width: 16)
                    .foregroundStyle(Cinema.quiet).accessibilityHidden(true)
                if opensPanel { arrow } else { arrow.hidden() }
            }
        }.font(.body).frame(minHeight: 50).contentShape(Rectangle())
        if let fixedDisk {
            FixedDiskUsage(disk: fixedDisk) { content }
        } else if opensPanel {
            Button { sheet = target } label: { content }
                .buttonStyle(.plain).accessibilityIdentifier("versions.\(target.rawValue)")
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private func settings(_ preview: DownloadPreview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            row("下载器", preview.downloader ?? "未配置", .client, opensPanel: preview.canChangeClient)
            if preview.paused == true {
                Text("此设置会暂停添加的任务").font(.caption).foregroundStyle(Cinema.quiet).padding(.bottom, 6)
            }
            row("下载盘", preview.volume?.label ?? "未配置", .disk,
                opensPanel: preview.canChangeDisk, note: preview.volume?.free.map { "当前可用 " + diskSpace($0) },
                fixedDisk: preview.fixedDiskWithUsage)
                .id([preview.reference, preview.setting, preview.disk])
            row("完成后", preview.methodTitle, .method, opensPanel: preview.canOrganize == true)
            Divider().padding(.top, 6)
            if let issue = preview.issue?.filmText {
                issueView(preview, issue: issue).padding(.top, 18)
            } else {
                HStack {
                    Text(preview.method == "link" ? "入库预览" : "下载位置").font(.headline)
                    Spacer()
                    if preview.download?.filmText != nil { pathButton }
                }.padding(.top, 10).frame(minHeight: 52)
                if preview.linksEpisodes {
                    Text("按文件名识别单集，保留做种文件，不覆盖已有文件。")
                        .font(.subheadline).foregroundStyle(Cinema.quiet).fixedSize(horizontal: false, vertical: true)
                    if let root = preview.libraryRoot?.filmText {
                        Label(root, systemImage: "folder")
                            .font(.caption.monospaced()).foregroundStyle(Cinema.quiet)
                            .lineLimit(2).truncationMode(.middle).padding(.top, 5)
                    }
                } else if preview.method == "link" {
                    VStack(alignment: .leading, spacing: 14) {
                        if let file = store.file {
                            versionLine("保留", filmLine(file.source, file.size), file.formats(forList: true), adding: false)
                        }
                        versionLine("新增", filmLine(option.sourceLabel, cost), option.advertisedFormats, adding: true)
                    }.padding(.vertical, 8)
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
        VStack(alignment: .leading, spacing: 4) {
            if let remaining = preview.remaining, remaining < 0 {
                Text("空间不足，还差 " + diskSpace(-remaining)).font(.headline).foregroundStyle(Cinema.failure)
                if preview.canChangeDisk {
                    issueAction("换一个下载盘") { sheet = .disk }
                } else {
                    issueAction("刷新确认") { Task { await plan.review() } }
                }
            } else {
                Text(issue).font(.subheadline.weight(.semibold)).foregroundStyle(Cinema.failure)
                if let path = preview.conflict?.filmText {
                    Text((path as NSString).lastPathComponent).font(.caption).textSelection(.enabled)
                }
                if preview.conflict?.filmText != nil && preview.rename != true {
                    issueAction("另存为 \(preview.suffix ?? "新") 版本") {
                        Task { await plan.review(changing: "rename", to: true) }
                    }
                } else if preview.linkUnavailable?.filmText != nil || preview.conflict?.filmText != nil {
                    issueAction("改为仅下载") { Task { await plan.review(changing: "method", to: "save") } }
                } else {
                    issueAction("刷新确认") { Task { await plan.review() } }
                }
            }
        }.padding(.horizontal, 15).padding(.top, 14).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading)
            .background(Cinema.failure.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }

    private func issueAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).underline().font(.subheadline.weight(.medium)).foregroundStyle(Cinema.ink)
                .multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func versionLine(_ tag: String, _ heading: String, _ formats: FilmFormats, adding: Bool) -> some View {
        let label = Text(tag).font(.subheadline.weight(.medium)).foregroundStyle(adding ? Cinema.accent : Cinema.quiet)
        let summary = VStack(alignment: .leading, spacing: 3) {
            Text(heading).font(.subheadline.weight(.semibold))
            if !formats.isEmpty { FilmListFormats(formats: formats) }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) { label; summary }
            VStack(alignment: .leading, spacing: 4) { label; summary }
        }.accessibilityElement(children: .combine)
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
            if plan.step == .task {
                Button("查看动态") { Task { await openActivity() } }.frame(minHeight: 44)
            } else if plan.step == .preview {
                if let remaining = plan.preview?.remaining, remaining >= 0 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("下载后预计可用").font(.footnote).foregroundStyle(Cinema.quiet)
                        Text(diskSpace(remaining)).font(.title3.weight(.semibold)).monospacedDigit()
                    }
                } else {
                    Button("更换版本") { store.back() }.disabled(plan.busy)
                }
            }
        } action: {
            if plan.step == .preview {
                if plan.error != nil {
                    VersionAction(title: "刷新确认", symbol: "arrow.clockwise") { Task { await plan.review() } }
                        .disabled(plan.busy)
                } else {
                    VersionAction(title: plan.busy && plan.preview != nil ? "处理中…" : "添加下载", symbol: "arrow.down.to.line") {
                        Task { await plan.submit() }
                    }.disabled(!plan.canSubmit)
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
        let status = state == "submitted" && progress == nil ? "等待下载器更新" : InboxItem.label(state)
        let done = ["complete", "sorted", "ready"].contains(state)
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Circle().stroke(Cinema.wash, lineWidth: 7)
                if let progress {
                    Circle().trim(from: 0, to: progress / 100).stroke(
                        Cinema.mark, style: .init(lineWidth: 7, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    Text("\(Int(progress))%").font(.title2.bold()).monospacedDigit()
                        .contentTransition(reduced ? .identity : .numericText())
                } else {
                    Image(systemName: done ? "checkmark" : "clock").font(.largeTitle).foregroundStyle(Cinema.mark)
                }
            }.frame(width: 96, height: 96).background(Cinema.paper, in: Circle())
                .frame(maxWidth: .infinity).padding(.top, 20).zIndex(1)
            VStack(alignment: .leading, spacing: 12) {
                Text(plan.uncertain ? "可能已提交，请勿重复添加" : status)
                    .foregroundStyle(plan.uncertain || StageMark.isFailure(state) ? Cinema.failure : Cinema.ink)
                    .font(.headline).frame(maxWidth: .infinity).accessibilityIdentifier("versions.status")
                if !plan.uncertain, let task {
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
                    if plan.preview?.task != nil {
                        Label("已有任务", systemImage: "checkmark.circle")
                    }
                    Label(
                        filmLine(plan.preview?.downloader ?? task.client, plan.preview?.volume?.label),
                        systemImage: "externaldrive")
                    Label(task.options.methodTitle, systemImage: "folder")
                    if plan.preview?.download?.filmText != nil { pathButton }
                }
            }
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
