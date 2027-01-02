import SwiftUI

extension InboxItem {
    var tvClient: String? { client == "Qbittorrent" ? "qBittorrent" : client }

    static func tvNeedsAttention(_ state: String) -> Bool {
        ["download_error", "transfer_error", "identify", "conflict", "missing", "unlinked"].contains(state)
    }

    var tvIssueReason: String? {
        guard Self.tvNeedsAttention(state) else { return nil }
        return timeline.first(where: { $0.kind == state })?.detail?.filmText
    }
}

extension TVActivityEntry {
    var needsAttention: Bool {
        switch self {
        case .file: true
        case .release: false
        case .record(let item): InboxItem.tvNeedsAttention(item.state)
        case .transfer(let row), .history(let row): row.tvNeedsAttention
        }
    }

    @MainActor func coverSource(session: CompanionSession) -> CoverSource {
        switch self {
        case .record(let item): .record(item, session: session)
        case .transfer(let job), .history(let job): .job(job, session: session)
        case .release(let alert):
            CoverSource(film: alert.film, path: backdrop, poster: poster, session: session, alternate: alert.film.backdrop)
        case .file: CoverSource(path: nil)
        }
    }

    var coverNote: String {
        switch self {
        case .record(let item): filmLine(item.subtitle, item.tvClient)
        case .transfer(let job): filmLine(job.queueLabel, job.info?.site)
        case .history(let job): filmLine(job.info?.site, job.info?.date, job.info?.client)
        case .release(let alert): filmLine(alert.film.kind, alert.film.released)
        case .file(let file): file.syncMode ?? ""
        }
    }

    var backdrop: String? {
        switch self {
        case .record(let item): item.backdrop?.filmText
        case .transfer(let job), .history(let job): job.info?.backdrop?.filmText
        case .release(let alert): alert.film.art
        case .file: nil
        }
    }

    var symbol: String {
        switch self {
        case .file: return "doc.questionmark"
        case .release: return "calendar"
        case .history: return "clock"
        case .transfer(let row):
            if row.failed { return "exclamationmark.circle" }
            if row.paused { return "pause.circle" }
            return row.seeding ? "arrow.up.circle" : "arrow.down.circle"
        case .record(let item):
            if InboxItem.tvNeedsAttention(item.state) { return "exclamationmark.circle" }
            switch item.state {
            case "ready": return item.watchable == true ? "play.circle.fill" : "checkmark.circle"
            case "sorted", "copying": return "folder"
            case "paused": return "pause.circle"
            case "running", "complete": return "arrow.down.circle"
            case "match": return "calendar"
            default: return "clock"
            }
        }
    }

    var context: String {
        switch self {
        case .file(let file): file.syncMode ?? ""
        case .transfer(let row): filmLine(row.downloadSpeed, row.remaining.map { "剩余 " + $0 }, row.uploadSpeed)
        case .history(let row): filmLine(row.info?.client, row.info?.site)
        case .release: ""
        case .record(let item):
            filmLine(item.episode?.filmText ?? item.year, item.torrentChoices != nil ? "下载识别" : item.shared == true ? "共享订阅" : nil)
        }
    }

    var formats: FilmFormats? {
        switch self {
        case .record(let item): item.listFormats
        case .transfer(let row): row.advertisedFormats(record: nil)
        default: nil
        }
    }
}

struct TVTransferBar: View {
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Cinema.line).overlay(alignment: .leading) {
                Capsule().fill(Cinema.vermilion)
                    .frame(width: proxy.size.width * min(1, max(0, progress / 100)))
                    .animation(TVMotion.change(reduced), value: progress)
            }
        }
        .frame(height: 6).accessibilityHidden(true)
    }
}

extension QueueTransfer {
    var tvNeedsAttention: Bool {
        failed || info?.issue == true || info?.failure?.filmText != nil
            || info?.stage.map(InboxItem.tvNeedsAttention) == true
    }

    var tvAmount: String? {
        Self.tvAmount(size: info?.size, progress: seeding ? nil : progress)
    }

    static func tvAmount(size: Int64?, progress: Double?) -> String? {
        guard let size, size > 0 else { return nil }
        guard let progress, progress.isFinite, progress >= 0 else { return diskSpace(size) }
        let done = progress >= 100 ? size : Int64(Double(size) * (progress / 100))
        return "\(diskSpace(done)) / \(diskSpace(size))"
    }
}

struct TVTransferMeter: View {
    let value: Double
    let note: String
    var prominent = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("\(value, specifier: "%.1f")%").font(.system(size: prominent ? 52 : 34, weight: .semibold))
                    .foregroundStyle(Cinema.ink).monospacedDigit()
                    .contentTransition(reduced ? .identity : .numericText(value: value))
                    .animation(TVMotion.change(reduced), value: value)
                Spacer()
                Text(note).font(.system(size: prominent ? 28 : 27, weight: .medium))
                    .monospacedDigit().foregroundStyle(prominent ? Cinema.ink : Cinema.quiet)
            }
            TVTransferBar(progress: value)
        }
    }
}

struct TVActivityCaption {
    let entry: TVActivityEntry
    let linked: InboxItem?
    let group: TVActivityGroup?
    let archive: TVDownloadView?
    let episodeTitle: String?

    var note: String {
        guard let episodeTitle, case .record(let item) = entry else { return entry.coverNote }
        return filmLine(item.episode, episodeTitle, item.size, item.tvClient)
    }

    var archiveItem: TVArchiveItem? { TVArchiveItem(entry, view: archive) }

    var formats: FilmFormats? {
        if case .transfer(let job) = entry { return job.advertisedFormats(record: linked) }
        return entry.formats
    }
}

struct TVActivityTitle: View {
    let title: String
    let logo: UIImage?
    let size: CGFloat

    var body: some View {
        TVTitleMark(logo: logo) {
            Text(title).font(Cinema.heading(size)).foregroundStyle(.white)
                .lineLimit(2).minimumScaleFactor(0.58)
                .frame(maxWidth: .infinity, minHeight: 102, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title)).accessibilityAddTraits([.isHeader, .isStaticText])
        .accessibilityIdentifier("activity.preview.title")
    }
}

struct TVActivityDetail: View {
    let frame: CoverFrame<TVActivityCaption>
    private var entry: TVActivityEntry { frame.value.entry }
    private var linked: InboxItem? { frame.value.linked }
    private var group: TVActivityGroup? { frame.value.group }
    let queue: ActivityQueue
    let mark: (TVActivityEntry?) -> Void
    let marking: Bool
    let open: (TVActivityEntry) -> Void
    let listFocus: FocusState<String?>.Binding
    let episodeFocus: FocusState<String?>.Binding
    @Binding var entering: String?
    private enum Action { case film, mark, toggle, archive, queue }
    @FocusState private var action: Action?
    var solo = false
    @State private var timeline: InboxItem?
    @State private var timelineHeight: CGFloat = 590
    @FocusState private var timelineFocused: Bool
    @Environment(TVActivityStore.self) private var activity
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav

    var body: some View {
        GeometryReader { bounds in
            ScrollView {
                VStack(alignment: .leading, spacing: solo ? 28 : 22) {
                    if solo {
                        taskCover(note: entry.coverNote, formats: frame.value.formats)
                    } else if let item = frame.value.archiveItem {
                        TVArchiveCaption(item: item, logo: frame.logo, readOnly: !session.activityTools || queue.readOnly)
                    } else {
                        caption(entry, note: frame.value.note, formats: frame.value.formats)
                    }
                    if let archiveItem = frame.value.archiveItem {
                        archiveActions(archiveItem)
                    } else {
                        content
                    }
                }
                .buttonStyle(TVButton(zoom: false))
                .font(.system(size: 26))
                .frame(maxWidth: solo ? 1280 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity, minHeight: solo ? 0 : max(0, bounds.size.height - 62),
                       alignment: solo ? .top : .bottomLeading)
                .padding(10)
                .padding(.bottom, solo ? 0 : 38)
            }
            .focusSection()
        }
        .tvHorizontalMove { direction in
            guard direction == .left, !solo, let group, listFocus.wrappedValue == "preview",
                  atLeadingEdge else { return nil }
            return { listFocus.wrappedValue = group.id }
        }
        .tvVerticalMove { direction in
            guard direction == .up, !solo, group?.isSeason == true,
                  action == .film || action == .mark || timelineFocused else { return nil }
            return { episodeFocus.wrappedValue = entry.id }
        }
        .onChange(of: entering, initial: true) { _, requested in
            guard requested == entry.id else { return }
            entering = nil
            guard !solo, listFocus.wrappedValue == group?.id else { return }
            if group?.isSeason == true { episodeFocus.wrappedValue = entry.id }
            else if let archive = frame.value.archiveItem { action = archive.taskID == nil ? .toggle : .archive }
            else {
                switch entry {
                case .record(let item): action = showsFilm(item) ? .film : .mark
                case .release: action = .film
                case .transfer(let job): action = job.action == nil && linked != nil ? .film : .toggle
                default: break
                }
            }
        }
        .fullScreenCover(item: $timeline, onDismiss: { timelineFocused = true }) { item in
            timelineDialog(item)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.66), ignoresSafeAreaEdges: .all)
                .presentationBackground(.clear).preferredColorScheme(.dark)
        }
    }

    // Only the leading control may leave the preview. In particular Left must
    // still traverse episode chips and the queue's action buttons.
    private var atLeadingEdge: Bool {
        if let episode = episodeFocus.wrappedValue { return episode == group?.members.first?.id }
        if action == .archive || action == .queue { return true }
        if action == .toggle { return frame.value.archiveItem?.taskID == nil }
        switch entry {
        case .file: return true
        case .release: return action == .film
        case .record(let item):
            if showsFilm(item) { return action == .film }
            return timelineFocused || (action == .mark && !hasTimeline(item))
        case .transfer(let job):
            if timelineFocused && session.activityTools && !queue.readOnly && job.action != nil { return true }
            return !canControl(job) && (action == .film || (timelineFocused && linked.map(showsFilm) != true))
        case .history: return false
        }
    }

    @ViewBuilder private var content: some View {
        switch entry {
        case .transfer(let job):
            transfer(job)
        case .history: EmptyView()
        case .record(let item):
            if let value = entry.progress {
                TVTransferMeter(value: value, note: speed(item))
            }
            if let reason = item.tvIssueReason {
                failure(reason)
            }
            if let group, group.isSeason {
                TVActivityEpisodes(group: group, entry: entry, episodeFocus: episodeFocus, open: open)
            }
            actions(item)
            if solo { record(item) }
        case .release:
            Button("查看作品", systemImage: "film") { open(entry) }
                .focused($action, equals: .film).accessibilityIdentifier("activity.alert.open")
        case .file(let file):
            Text("来源").font(Cinema.heading(32))
            textBlock(file.path)
            if let path = file.to?.filmText {
                Text("目标目录").font(Cinema.heading(32))
                textBlock(path)
            }
            Text("手机或网页 · 动态 → 待处理").foregroundStyle(Cinema.quiet)
        }
    }

    private func caption(_ entry: TVActivityEntry, note: String, formats: FilmFormats?) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Label(entry.status, systemImage: entry.symbol)
                    .foregroundStyle(entry.needsAttention ? Cinema.accent : Cinema.ink)
                if case .record(let item) = entry, item.date.timeIntervalSince1970 > 0 {
                    Text(item.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                        .monospacedDigit().foregroundStyle(Cinema.ink.opacity(0.88))
                }
                if case .transfer = entry, !session.activityTools || queue.readOnly {
                    Label("只读", systemImage: "lock").foregroundStyle(Cinema.quiet)
                        .accessibilityLabel("当前下载队列只读")
                }
            }.font(.system(size: 28, weight: .medium)).shadow(color: .black, radius: 6)
            TVActivityTitle(title: entry.title, logo: frame.logo, size: group?.isSeason == true ? 68 : 74)
                .shadow(color: .black.opacity(0.7), radius: 5)
            if !note.isEmpty || formats?.isEmpty == false {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 21) { facts(note, formats) }.fixedSize()
                    VStack(alignment: .leading, spacing: 12) { facts(note, formats) }
                }.shadow(color: .black, radius: 5)
            }
        }
    }

    @ViewBuilder private func facts(_ note: String, _ formats: FilmFormats?) -> some View {
        if !note.isEmpty {
            Text(note).font(.system(size: 28, weight: .medium)).lineLimit(2)
                .accessibilityIdentifier("activity.preview.info")
        }
        if let formats, !formats.isEmpty {
            FilmListFormats(formats: formats, detail: true, singleLine: true)
        }
    }

    private func taskCover(note: String, formats: FilmFormats?) -> some View {
        ZStack(alignment: .bottomLeading) {
            TVPreparedStill(frame: TVBackdropFrame(frame))
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.80)], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.black.opacity(0.62), .clear], startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 12) {
                    Image(systemName: entry.symbol)
                    Text(entry.status).font(.system(size: 27, weight: .medium))
                }.foregroundStyle(entry.needsAttention ? Cinema.accent : Cinema.ink)
                TVActivityTitle(title: entry.title, logo: frame.logo, size: 55)
                if !note.isEmpty { Text(note).font(.system(size: 26)).lineLimit(2) }
                if let formats, !formats.isEmpty { FilmListFormats(formats: formats, detail: true) }
            }
            .foregroundStyle(.white).padding(34)
        }
        .frame(height: 425)
        .clipShape(.rect(cornerRadius: 28))
    }

    private func speed(_ item: InboxItem) -> String {
        guard item.state == "running", let live = item.live else { return item.statusTitle }
        if let at = live.at, Date().timeIntervalSince1970 - at > 60 { return "等待下载器更新" }
        guard live.speed >= 0, live.speed < Double(Int64.max) else { return item.statusTitle }
        return QueueTransfer.speed(Int64(live.speed))
    }

    @ViewBuilder private func transfer(_ job: QueueTransfer) -> some View {
        let separateTimeline = session.activityTools && !queue.readOnly && job.action != nil
        let note = filmLine(job.tvAmount, job.downloadSpeed, job.remaining.map { "剩余 " + $0 }, job.uploadSpeed,
                            job.info?.ratio.map { "分享率 \($0)" })
        if let value = entry.progress { TVTransferMeter(value: value, note: note, prominent: !solo) }
        else if !note.isEmpty { Text(note) }
        if solo && (!session.activityTools || queue.readOnly) {
            Text("当前下载队列只读").foregroundStyle(Cinema.quiet)
        }
        if let error = queue.operationErrors[job.id] {
            Text(error).foregroundStyle(Cinema.accent)
        } else if let reason = job.info?.failure?.filmText ?? linked?.tvIssueReason {
            failure(reason)
        }
        HStack(spacing: 16) {
            queueButton
            transferButtons(job)
            if let linked { filmButton(linked) }
            if let linked, !solo && !separateTimeline { timelineButton(linked) }
        }
        if let linked, !solo && separateTimeline { timelineButton(linked) }
        if let name = job.releaseName { textBlock(name) }
        if let linked, solo { record(linked) }
    }

    private func canControl(_ job: QueueTransfer) -> Bool {
        session.can("下载管理") && session.activityTools && !queue.readOnly && queue.error == nil
            && job.info?.client?.filmText != nil && ["pause", "resume", "retry"].contains(job.action ?? "")
    }

    @ViewBuilder private func transferButtons(_ job: QueueTransfer) -> some View {
        if canControl(job) {
            Button(queue.busy.contains(job.id) ? "正在更新…" : job.actionTitle,
                   systemImage: job.failed ? "arrow.clockwise" : job.paused ? "play.fill" : "pause.fill") {
                Task { await queue.perform(job, session: session) }
            }.focused($action, equals: .toggle).accessibilityIdentifier("transfer.toggle")
            if !job.controls.isEmpty {
                Menu {
                    ForEach(job.controls, id: \.rawValue) { control in
                        Button(control.label.title, systemImage: control.label.icon) {
                            Task { await queue.perform(job, session: session, control: control) }
                        }
                    }
                } label: { Label("队列操作", systemImage: "arrow.up.arrow.down") }
            }
        }
    }

    @ViewBuilder private func archiveActions(_ item: TVArchiveItem) -> some View {
        if let name = item.job.releaseName {
            Text(name).font(.system(size: 28, weight: .medium)).lineSpacing(6)
                .foregroundStyle(Cinema.ink.opacity(0.84))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("activity.archive.release")
        }
        if item.view == .seed {
            if let error = queue.operationErrors[item.job.id] {
                Text(error).foregroundStyle(Cinema.accent)
            } else if let reason = item.job.info?.failure?.filmText ?? linked?.tvIssueReason {
                failure(reason)
            }
        }
        HStack(spacing: 16) {
            if item.taskID != nil {
                Button("查看任务", systemImage: "arrow.up.right") { open(entry) }
                    .focused($action, equals: .archive).accessibilityIdentifier("activity.archive.open")
            }
            if item.view == .seed { transferButtons(item.job) }
        }
    }

    private func failure(_ reason: String) -> some View {
        Label(reason, systemImage: "exclamationmark.circle").lineLimit(2).foregroundStyle(Cinema.accent)
    }

    @ViewBuilder private var queueButton: some View {
        if solo, session.can("下载管理") {
            Button("打开下载队列", systemImage: "list.bullet") {
                activity.openDownloads()
                nav.activity()
            }.accessibilityIdentifier("task.queue")
        }
    }

    private func showsFilm(_ item: InboxItem) -> Bool {
        CompanionFilm(task: item) != nil && (session.can("我的媒体库") || session.can("探索"))
    }

    @ViewBuilder private func filmButton(_ item: InboxItem) -> some View {
        if showsFilm(item) {
            Button("查看作品", systemImage: "film") { open(.record(item)) }
                .focused($action, equals: .film).accessibilityIdentifier("activity.film")
        }
    }

    private func actions(_ item: InboxItem) -> some View {
        let grouped = group?.isSeason == true
        let label = grouped ? (item.unread ? "标记本集已读" : "标记本集未读") : (item.unread ? "标为已读" : "标为未读")
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                filmButton(item)
                if !solo { timelineButton(item) }
                Button(label, systemImage: item.unread ? "envelope.open" : "envelope") {
                    if !marking { mark(.record(item)) }
                }.focused($action, equals: .mark).accessibilityIdentifier("activity.mark")
            }
            if !solo, session.can("下载管理"), queue.entries.contains(where: { $0.info?.activity == item.id }) {
                Button("下载队列", systemImage: "arrow.down.circle") { nav.push(.activity(item.id)) }
                    .focused($action, equals: .queue)
                    .accessibilityIdentifier("activity.transfer")
            }
        }
    }

    private func hasTimeline(_ item: InboxItem) -> Bool {
        !item.timeline.isEmpty || (session.can("媒体整理") && (item.conflict != nil || item.files?.isEmpty == false))
    }

    @ViewBuilder private func timelineButton(_ item: InboxItem) -> some View {
        if hasTimeline(item) {
            let count = item.timeline.count
            Button(count == 0 ? "任务记录" : "时间线 · \(count)", systemImage: "clock.arrow.circlepath") {
                timeline = item
            }
            .focused($timelineFocused)
            .accessibilityIdentifier("activity.timeline")
        }
    }

    private func timelineDialog(_ item: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 34) {
                Text(filmLine(item.title, item.episode)).font(Cinema.heading(46))
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("activity.timeline.title")
                Button("关闭") { timeline = nil }
                    .buttonStyle(TVButton(zoom: false))
                    .accessibilityIdentifier("activity.timeline.close")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { record(item) }
                    .font(.system(size: 26))
                    .buttonStyle(TVButton(zoom: false))
                    .padding(8)
                    .onGeometryChange(for: CGFloat.self) { min(590, $0.size.height) } action: { timelineHeight = $0 }
            }.frame(height: timelineHeight)
        }
        .foregroundStyle(Cinema.ink)
        .frame(width: 1060).padding(.horizontal, 60).padding(.vertical, 48)
        .background(Cinema.surface, in: .rect(cornerRadius: 42))
        .overlay { RoundedRectangle(cornerRadius: 42).strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        .shadow(color: .black.opacity(0.4), radius: 42, y: 16)
        .onExitCommand { timeline = nil }
    }

    @ViewBuilder private func record(_ item: InboxItem) -> some View {
        if let pair = item.conflict, session.can("媒体整理") {
            textBlock("原文件  " + filmLine(pair.old, QueueTransfer.bytes(pair.oldSize)))
            textBlock("新文件  " + filmLine(pair.new, QueueTransfer.bytes(pair.newSize)))
        }
        if !item.timeline.isEmpty {
            TVTaskTimeline(events: item.timeline).id(item.id)
        }
        if session.can("媒体整理"), let files = item.files, !files.isEmpty {
            Text("文件 · \(files.count)").font(Cinema.heading(32))
            ForEach(files.indices, id: \.self) { i in textBlock(files[i]) }
        }
    }

    private func textBlock(_ content: String) -> some View {
        TVActivityText(text: content)
    }
}

private struct TVActivityText: View {
    let text: String
    @FocusState private var focused: Bool
    var body: some View {
        Text(text).foregroundStyle(Cinema.quiet)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(focused ? Cinema.ink : Cinema.line,
                                                                     lineWidth: focused ? 4 : 1))
            .focusable().focused($focused)
    }
}

struct TVActivityEpisodes: View {
    let group: TVActivityGroup
    let entry: TVActivityEntry
    let episodeFocus: FocusState<String?>.Binding
    var inFilm = false
    let open: (TVActivityEntry) -> Void

    var body: some View {
        let options = TVActivityEpisode.options(group.members)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(options) { episode in
                        let current = entry.id == episode.id
                        let unread = !inFilm && episode.entry.unread
                        let focused = episodeFocus.wrappedValue == episode.id
                        Button { open(episode.entry) } label: {
                            Text(episode.label).font(.system(size: 25, weight: .medium))
                                .padding(.horizontal, 19).frame(minWidth: 127, minHeight: 64)
                                .foregroundStyle(focused ? Cinema.paper : current ? Cinema.accent : Cinema.ink)
                                .background(focused ? Cinema.ink : current ? Cinema.accent.opacity(0.19) : Cinema.surface,
                                            in: .rect(cornerRadius: 17))
                                .overlay(alignment: .bottom) {
                                    Capsule().fill(Cinema.accent).frame(width: 52, height: 4)
                                        .opacity(current ? 1 : 0).offset(y: 5)
                                }
                                .overlay(alignment: .topTrailing) {
                                    Circle().fill(Cinema.vermilion).frame(width: 11, height: 11)
                                        .padding(6).opacity(unread ? 1 : 0)
                                }
                        }
                        .buttonStyle(TVMediaButton())
                        .focused(episodeFocus, equals: episode.id)
                        .accessibilityAddTraits(current ? .isSelected : [])
                        .accessibilityValue(unread ? "未读" : "")
                        .accessibilityIdentifier((inFilm ? "task.episode." : "activity.episode.") + episode.id)
                    }
                }.padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(entry.id, anchor: .center) }
            .onChange(of: entry.id) { _, id in
                // A turn on the left keeps focus there, so tvOS won't reveal the new chip for us.
                if episodeFocus.wrappedValue == nil { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .frame(height: 76).focusSection()
    }
}

private struct TVActivityEpisode: Identifiable {
    let entry: TVActivityEntry
    let label: String
    var id: String { entry.id }

    // Multiple versions can have the same episode number but different histories.
    static func options(_ members: [TVActivityEntry]) -> [Self] {
        let numbered = members.compactMap { entry -> (TVActivityEntry, Int)? in
            guard case .record(let item) = entry, let episode = item.singleEpisode else { return nil }
            return (entry, episode.episode)
        }
        let counts = Dictionary(grouping: numbered, by: { $0.1 })
        var positions: [Int: Int] = [:]
        return numbered.map { entry, number in
            positions[number, default: 0] += 1
            let suffix = (counts[number]?.count ?? 0) > 1 ? " · \(positions[number, default: 0])" : ""
            return Self(entry: entry, label: "第 \(number) 集" + suffix)
        }
    }
}
