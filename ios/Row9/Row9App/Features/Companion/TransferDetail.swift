import SwiftUI

private struct TransferControls: View {
    let job: QueueTransfer
    let queue: ActivityQueue
    let session: CompanionSession

    var body: some View {
        ForEach(job.controls, id: \.self) { control in
            Button {
                Task { await queue.perform(job, session: session, control: control) }
            } label: {
                Label(control.label.title, systemImage: control.label.icon)
            }
            .accessibilityIdentifier("transfer." + control.rawValue)
            .disabled(queue.busy.contains(job.id) || queue.error != nil)
        }
    }
}

struct TransferToggle: View {
    @Environment(\.cinemaMotion) private var motion
    let job: QueueTransfer
    let session: CompanionSession
    let queue: ActivityQueue
    var showBusy = true

    var body: some View {
        if job.action != nil {
            Button {
                Task { await queue.perform(job, session: session) }
            } label: {
                Group {
                    if showBusy && queue.busy.contains(job.id) {
                        CinemaLoading("正在提交操作", iconOnly: true)
                    } else {
                        Image(systemName: job.failed ? "arrow.clockwise" : job.paused ? "play.fill" : "pause.fill")
                            .font(.footnote.weight(.semibold))
                            .contentTransition(motion.text)
                    }
                }
                .foregroundStyle(job.paused || job.failed ? Cinema.accent : Cinema.ink)
                .frame(width: 33, height: 33)
                .background(job.paused || job.failed ? Cinema.accent.opacity(0.12) : Cinema.wash, in: Circle())
                .frame(width: 44, height: 44).contentShape(Circle())
                .animation(motion.change, value: job.action)
            }
            .buttonStyle(CinemaControlPress())
            .disabled(queue.busy.contains(job.id) || queue.error != nil)
            .accessibilityLabel(job.actionTitle + "，" + job.title)
            .accessibilityIdentifier("transfer.toggle.\(job.id)")
        }
    }
}

private struct TransferBar: View {
    @Environment(\.cinemaMotion) private var motion
    let progress: Double
    let muted: Bool

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Cinema.line).overlay(alignment: .leading) {
                Capsule().fill(muted ? Cinema.quiet : Cinema.vermilion)
                    .frame(width: proxy.size.width * min(1, max(0, progress / 100)))
                    .animation(motion.progress, value: progress)
                    .animation(motion.change, value: muted)
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct TransferRow: View {
    @Environment(\.cinemaMotion) private var motion
    let job: QueueTransfer
    let session: CompanionSession
    let queue: ActivityQueue
    let selected: Bool
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(action: open) {
                    HStack(spacing: 13) {
                        ActivityPoster(api: session.api, path: job.task.imagePath, width: 50)
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(job.title).font(.body.weight(.semibold)).lineLimit(2)
                                Spacer(minLength: 2)
                                if job.seeding, let amount = job.amount {
                                    Text(amount).font(.footnote.monospacedDigit()).foregroundStyle(Cinema.quiet)
                                } else if let progress = job.progress {
                                    Text("\(Int(progress))%").font(.footnote.monospacedDigit())
                                        .foregroundStyle(Cinema.quiet).fixedSize()
                                        .contentTransition(motion.digits(Double(Int(progress))))
                                        .animation(motion.progress, value: Int(progress))
                                }
                            }
                            if let progress = job.progress, !job.failed, !job.seeding {
                                TransferBar(progress: progress, muted: job.paused)
                            }
                            Text(filmLine(job.queueStatus, job.summary)).font(.caption.monospacedDigit())
                                .foregroundStyle(job.failed ? Cinema.accent : Cinema.quiet)
                                .lineLimit(2)
                                .contentTransition(motion.text)
                                .animation(motion.change, value: job.detailStatus)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.accessibilityIdentifier("transfer.\(job.id)")
                .contextMenu {
                    if job.action != nil {
                        Button {
                            Task { await queue.perform(job, session: session) }
                        } label: {
                            Label(job.actionTitle, systemImage: job.failed ? "arrow.clockwise" : job.paused ? "play" : "pause")
                        }.disabled(queue.busy.contains(job.id) || queue.error != nil)
                    }
                    if !job.controls.isEmpty {
                        Section("下载调度") {
                            TransferControls(job: job, queue: queue, session: session)
                        }
                    }
                }
                TransferToggle(job: job, session: session, queue: queue, showBusy: !selected)
            }.buttonStyle(.plain)
            if !selected, let error = queue.operationErrors[job.id] {
                Text(error).font(.footnote).foregroundStyle(Cinema.accent)
            }
        }
        .padding(.leading, 14).padding(.trailing, 9).padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 13).fill(Cinema.wash.opacity(selected ? 1 : 0))
                .animation(motion.change, value: selected)
        }
    }
}

struct TransferDetail: View {
    let session: CompanionSession
    let queue: ActivityQueue
    let id: String
    var coverStage: CoverStage<BannerData>?
    let close: () -> Void
    @State private var record: InboxItem?
    @State private var film: CompanionFilm?
    @State private var ticket: String?
    @State private var preparing = false
    @State private var tracking = false
    @State private var trackingBusy = false
    @State private var notice: String?
    @State private var live: LiveActivityController?
    @State private var showRelease = false
    @State private var showHistory = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var job: QueueTransfer? { queue.entries.first { $0.id == id } }

    var body: some View {
        ScrollView {
            if let job {
                DetailCard(cover: banner(job)) {
                    VStack(alignment: .leading, spacing: 0) {
                        TransferProgress(job: job).padding(.vertical, 22)
                        actions(job)
                        if let error = queue.operationErrors[id] {
                            Text(error).font(.footnote).foregroundStyle(Cinema.accent).padding(.bottom, 14)
                        }
                        if let notice { Text(notice).font(.footnote).foregroundStyle(Cinema.quiet).padding(.bottom, 14) }
                        facts(job)
                    }.padding(.bottom, 24)
                }
            }
        }
        .background(Cinema.paper).foregroundStyle(Cinema.ink)
        .task(id: job?.id) {
            guard let task = job else { return }
            let controller = LiveActivityController(mobilePushAPI: session.api)
            live = controller
            tracking = controller.isTracking(task)
        }
        .task(id: job?.info?.activity) {
            if record?.id != job?.info?.activity { record = nil }
            await loadRecord()
        }
        .onChange(of: job?.task.state) { Task { await loadRecord() } }
        .sheet(item: $film) { film in
            let origin = record?.id ?? job?.info?.activity
            MovieSheet(session: session, film: film, originTaskID: origin,
                       initialSection: .download(origin: origin), sourceTransfer: job)
        }
        .alert("移除下载任务？", isPresented: Binding(
            get: { ticket != nil }, set: { if !$0 { ticket = nil } }
        ), presenting: ticket) { receipt in
            Button("移除任务", role: .destructive) {
                guard let job else { return }
                Task {
                    if await queue.perform(job, session: session, ticket: receipt) {
                        if tracking { await live?.end(job) }
                        close()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("仅移除「\(job?.title ?? "")」的下载任务，保留已下载的文件。")
        }
    }

    private func banner(_ job: QueueTransfer) -> some View {
        let movie = record.flatMap(CompanionFilm.init(task:)) ?? job.task.mediaDetailItem.map(CompanionFilm.init(home:))
        let formats = job.advertisedFormats(record: record)
        let year = job.task.year?.filmText ?? record?.year ?? ""
        let episode = job.info?.episode?.filmText ?? record?.episode
        let cover = FilmBanner(session: session, film: movie, image: job.task.imagePath?.filmText ?? record?.image,
                               backdrop: job.info?.backdrop?.filmText ?? record?.backdrop, original: record?.original_title,
                               title: job.task.displayTitle, subtitle: filmLine(year, episode), formats: formats, stage: coverStage)
        return Group {
            if let movie {
                Button { if !cover.holdingPrevious { film = movie } } label: { cover.contentShape(Rectangle()) }
                    .buttonStyle(.plain).coverInteraction(!cover.holdingPrevious)
                    .accessibilityLabel("\(job.title)，查看影片详情")
                    .accessibilityValue(filmLine(movie.kind, year, formats.resolution?.label, formats.range?.label,
                                                 formats.secondaryRange?.label, formats.audio?.label ?? formats.codec, formats.channels))
                    .accessibilityIdentifier("transfer.film.\(job.id)")
            } else { cover.accessibilityElement(children: .combine) }
        }
    }

    @ViewBuilder private func actions(_ job: QueueTransfer) -> some View {
        let manage = job.manageable && !queue.readOnly
        let toggle = manage && job.action != nil
        let schedule = manage && !job.controls.isEmpty
        let followable = !job.seeding && (tracking || (!job.failed && job.progress != nil))
        let remove = manage && job.info != nil
        let pending = queue.pending[id]
        let disabled = queue.error != nil
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))

        if toggle || schedule || followable || remove {
            layout {
                if toggle {
                    Button {
                        Task { await queue.perform(job, session: session) }
                    } label: {
                        actionLabel(job.failed ? "重试" : job.paused ? "继续" : "暂停",
                                    icon: job.failed ? "arrow.clockwise" : job.paused ? "play" : "pause",
                                    loading: pending == job.action)
                    }
                    .disabled(disabled)
                    .accessibilityLabel(job.actionTitle)
                    .accessibilityIdentifier("transfer.action")
                }
                if schedule {
                    if toggle { actionDivider }
                    Menu {
                        Section(job.queueLabel) {
                            TransferControls(job: job, queue: queue, session: session)
                        }
                    } label: {
                        actionLabel("下载调度", icon: "arrow.up.arrow.down",
                                    loading: pending.flatMap(TransferControl.init(rawValue:)) != nil,
                                    selected: job.info?.forced == true)
                    }
                    .disabled(disabled)
                    .accessibilityLabel("下载调度")
                    .accessibilityValue(job.queueStatus)
                    .accessibilityIdentifier("transfer.schedule")
                }
                if followable {
                    if toggle || schedule { actionDivider }
                    Button {
                        Task { await follow(job) }
                    } label: {
                        actionLabel(tracking ? "跟踪中" : "锁屏跟踪", icon: tracking ? "checkmark" : "livephoto",
                                    loading: trackingBusy, selected: tracking)
                    }
                    .disabled(live == nil)
                    .accessibilityLabel(tracking ? "停止锁屏跟踪" : "在锁屏跟踪")
                    .accessibilityIdentifier("transfer.track")
                }
                if remove {
                    if toggle || schedule || followable { actionDivider }
                    Button {
                        preparing = true
                        notice = nil
                        Task {
                            defer { preparing = false }
                            do { ticket = try await queue.removalTicket(job, session: session) }
                            catch { notice = error.localizedDescription }
                        }
                    } label: {
                        actionLabel("移除", icon: "trash", loading: preparing || pending == "remove")
                    }
                    .disabled(disabled)
                    .accessibilityLabel("移除下载任务")
                    .accessibilityHint("确认后移除任务，保留已下载的文件")
                    .accessibilityIdentifier("transfer.remove")
                }
            }
            .buttonStyle(.plain)
            .disabled(preparing || trackingBusy || pending != nil)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder private var actionDivider: some View {
        if typeSize.isAccessibilitySize { Divider() }
        else { Rectangle().fill(Cinema.line).frame(width: 1, height: 27).accessibilityHidden(true) }
    }

    private func actionLabel(_ title: String, icon: String, loading: Bool, selected: Bool = false) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 7))
        return layout {
            Group {
                if loading { CinemaLoading("正在处理" + title, iconOnly: true) }
                else { Image(systemName: icon).font(.title3).accessibilityHidden(true) }
            }.frame(minHeight: 24)
            Text(title).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(selected ? Cinema.accent : Cinema.ink)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: stacked ? .leading : .center)
        .contentShape(Rectangle())
    }

    private func follow(_ job: QueueTransfer) async {
        guard let live, !trackingBusy else { return }
        trackingBusy = true
        notice = nil
        defer { trackingBusy = false }
        if tracking { await live.end(job) }
        else {
            switch await live.startOrUpdate(task: job.liveTask, imageBaseURL: session.api.baseURL,
                                            ticket: job.ticket(api: session.api, readOnly: queue.readOnly)) {
            case .activitiesDisabled: notice = "请先在系统设置里允许 Row 9 使用实时活动。"
            case .startFailed: notice = "未能启动实时活动，请稍后重试。"
            case .registrationFailed, .localOnly, .registrationUnavailable: notice = "已在本机启动，服务器暂时无法推送进度。"
            default: break
            }
        }
        tracking = live.isTracking(job)
    }

    @ViewBuilder private func facts(_ job: QueueTransfer) -> some View {
        let added = job.info?.added ?? 0
        if !job.queueLabel.isEmpty || added > 0 {
            Divider()
            VStack(spacing: 12) {
                if !job.queueLabel.isEmpty { fact("下载队列", job.queueLabel) }
                if job.seeding {
                    if let speed = job.uploadSpeed { fact("上传速度", speed) }
                    if let uploaded = job.info?.uploaded { fact("已上传", QueueTransfer.bytes(uploaded)) }
                    if let ratio = job.info?.ratio { fact("分享率", String(ratio)) }
                }
                if added > 0 {
                    let date = Date(timeIntervalSince1970: Double(added))
                    let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                    let day = Calendar.current.isDateInToday(date)
                        ? "今天" : date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
                    fact("添加时间", day + " " + time)
                }
            }.padding(.vertical, 16)
        }
        if let name = job.releaseName {
            Divider()
            StreamHeader(title: "发布名", icon: "doc.text", summary: nil, expanded: $showRelease)
                .padding(.vertical, 3)
                .accessibilityIdentifier("transfer.release")
            Text(name)
                .font(.footnote.monospaced()).foregroundStyle(Cinema.quiet)
                .textSelection(.enabled).padding(.leading, 29).padding(.bottom, 16)
                .cinemaReveal(showRelease)
        }
        if let record, !record.timeline.isEmpty {
            Divider()
            StreamHeader(title: "任务记录", icon: "clock.arrow.circlepath", summary: "\(record.timeline.count) 条",
                         expanded: $showHistory)
                .padding(.vertical, 3)
                .accessibilityIdentifier("transfer.history")
            ActivityTimeline(item: record, showsHeading: false)
                .padding(.top, 4).cinemaReveal(showHistory)
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).foregroundStyle(Cinema.quiet)
                Spacer(minLength: 12)
                Text(value)
            }.fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(Cinema.quiet)
                Text(value)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).font(.subheadline.monospacedDigit())
    }

    private func loadRecord() async {
        guard let activity = job?.info?.activity else { return }
        let page: InboxPage? = try? await session.api.companion("activity", query: ["item": String(activity)])
        guard !Task.isCancelled, job?.info?.activity == activity, let next = page?.items.first, next.id == activity,
              next.revision >= (record?.revision ?? 0) else { return }
        record = next
    }
}

private struct TransferProgress: View {
    @Environment(\.cinemaMotion) private var motion
    let job: QueueTransfer

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    percent
                    status
                    Spacer(minLength: 0)
                    remaining
                }
                VStack(alignment: .leading, spacing: 6) {
                    percent
                    status
                    remaining
                }
            }
            if let progress = job.progress {
                TransferBar(progress: progress, muted: job.paused || job.failed)
            }
            if job.failed {
                if let failure = job.info?.failure?.filmText {
                    Text(failure).font(.footnote).foregroundStyle(Cinema.quiet)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        amount
                        Spacer(minLength: 12)
                        speed
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        amount
                        speed
                    }
                }.font(.subheadline.monospacedDigit())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transfer.progress")
    }

    @ViewBuilder private var percent: some View {
        if let value = job.progress {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value, format: .number.precision(.fractionLength(0...1))).font(Cinema.heading(46))
                    .monospacedDigit()
                    .contentTransition(motion.digits(value))
                    .animation(motion.progress, value: value)
                Text("%").font(Cinema.heading(28))
            }.lineLimit(1).minimumScaleFactor(0.65)
        }
    }

    private var status: some View {
        Text(job.detailStatus)
            .font(job.progress == nil ? .headline : .subheadline.weight(.semibold))
            .foregroundStyle(job.paused ? Cinema.quiet : Cinema.accent)
            .contentTransition(motion.text)
            .animation(motion.change, value: job.detailStatus)
    }

    @ViewBuilder private var remaining: some View {
        if let remaining = job.remaining {
            Text("剩余 " + remaining).font(.subheadline.monospacedDigit()).foregroundStyle(Cinema.quiet)
        }
    }

    @ViewBuilder private var amount: some View {
        if let amount = job.amount { Text(amount).foregroundStyle(Cinema.quiet) }
    }

    @ViewBuilder private var speed: some View {
        if let speed = job.downloadSpeed {
            HStack(spacing: 4) {
                if job.info != nil {
                    Image(systemName: "arrow.down").font(.caption.weight(.bold))
                        .foregroundStyle(Cinema.accent).accessibilityHidden(true)
                }
                Text(speed).fontWeight(.medium)
            }.accessibilityLabel("下载速度 " + speed)
        }
    }
}
