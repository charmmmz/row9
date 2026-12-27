import SwiftUI

private extension TVActivityEntry {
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
            switch item.state {
            case "ready": return item.watchable == true ? "play.circle.fill" : "checkmark.circle"
            case "sorted", "copying": return "folder"
            case "paused": return "pause.circle"
            case "running", "complete": return "arrow.down.circle"
            case "match": return "calendar"
            case "identify", "conflict", "download_error", "transfer_error", "missing", "unlinked":
                return "exclamationmark.circle"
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

private struct TVTransferBar: View {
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

struct TVActivityRow: View {
    let entry: TVActivityEntry
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 20) {
            TVArtwork(path: entry.poster, size: .thumbnail, initials: String(entry.title.prefix(1)))
                .frame(width: 72, height: 102).clipShape(.rect(cornerRadius: 11))
                .overlay(alignment: .topLeading) {
                    if entry.unread {
                        Circle().fill(Cinema.vermilion).frame(width: 17, height: 17)
                            .overlay(Circle().stroke(Cinema.paper, lineWidth: 3)).offset(x: -5, y: -4)
                    }
                }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text(entry.title).font(.system(size: 30, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let value = entry.progress {
                        Text("\(value, specifier: "%.1f")%").font(.system(size: 25, weight: .medium))
                            .foregroundStyle(Cinema.accent)
                            .contentTransition(reduced ? .identity : .numericText(value: value))
                            .animation(TVMotion.change(reduced), value: value)
                    } else if case .record(let item) = entry, item.date.timeIntervalSince1970 > 0 {
                        Text(item.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                            .font(.system(size: 23)).foregroundStyle(Cinema.quiet)
                    }
                }.monospacedDigit()
                HStack(spacing: 11) {
                    Image(systemName: entry.symbol).accessibilityHidden(true)
                    Text(entry.status).fixedSize()
                    if !entry.context.isEmpty {
                        Text(entry.context).foregroundStyle(Cinema.quiet).lineLimit(1)
                    }
                }.font(.system(size: 23))
                    .foregroundStyle(selected ? Cinema.accent : Cinema.quiet)
                if let value = entry.progress { TVTransferBar(progress: value) }
                else if let formats = entry.formats, !formats.isEmpty {
                    FilmListFormats(formats: formats, singleLine: true)
                }
            }
            Image(systemName: "chevron.right").font(.system(size: 22, weight: .medium))
                .foregroundStyle(Cinema.quiet)
                .offset(x: selected && !reduced ? 4 : 0)
        }
        .foregroundStyle(Cinema.ink)
        .animation(TVMotion.focus(reduced), value: selected)
        .padding(.vertical, 15).padding(.horizontal, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TVActivityDetail: View {
    let entry: TVActivityEntry
    let linked: InboxItem?
    let queue: ActivityQueue
    let mark: (TVActivityEntry?) -> Void
    let marking: Bool
    let open: (TVActivityEntry) -> Void
    @State private var presented = false
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                switch entry {
                case .transfer(let job):
                    transfer(job)
                case .history(let job):
                    cover(job.info?.backdrop, note: filmLine(job.info?.site, job.info?.date, job.info?.client))
                    if let name = job.releaseName { textBlock(name) }
                    if let id = job.info?.activity, id > 0 {
                        Button("查看任务记录", systemImage: "clock") { open(entry) }
                    }
                case .record(let item):
                    cover(item.backdrop, note: filmLine(item.subtitle, item.client), formats: item.listFormats)
                    if let value = entry.progress {
                        meter(value, note: speed(item))
                    }
                    actions(item)
                    record(item)
                case .release(let alert):
                    cover(alert.film.art, note: filmLine(alert.film.kind, alert.film.released))
                    Button("查看作品", systemImage: "film") { open(entry) }
                        .accessibilityIdentifier("activity.alert.open")
                case .file(let file):
                    cover(nil, note: file.syncMode ?? "")
                    Text("来源").font(Cinema.heading(32))
                    textBlock(file.path)
                    if let path = file.to?.filmText {
                        Text("目标目录").font(Cinema.heading(32))
                        textBlock(path)
                    }
                    Text("请在手机或网页上核对文件和整理方式。").foregroundStyle(Cinema.quiet)
                }
            }
            .buttonStyle(TVButton(zoom: false))
            .font(.system(size: 26))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .focusSection()
    }

    private func cover(_ art: String?, note: String, formats: FilmFormats? = nil) -> some View {
        ZStack(alignment: .bottomLeading) {
            TVArtwork(path: art?.filmText ?? entry.poster, size: .large, previewPath: entry.poster)
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.80)], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.black.opacity(0.62), .clear], startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 12) {
                    Image(systemName: entry.symbol)
                    Text(entry.status).font(.system(size: 27, weight: .medium))
                }.foregroundStyle(Color(red: 1, green: 0.67, blue: 0.52))
                Text(entry.title).font(Cinema.heading(55)).lineLimit(2).minimumScaleFactor(0.72)
                if !note.isEmpty { Text(note).font(.system(size: 26)).lineLimit(2) }
                if let formats, !formats.isEmpty { FilmListFormats(formats: formats, detail: true) }
            }
            .foregroundStyle(.white).padding(34)
        }
        .frame(height: 308)
        .clipShape(.rect(cornerRadius: 28))
        .opacity(presented || reduced ? 1 : 0.72)
        .offset(y: presented || reduced ? 0 : 9)
        .onAppear { withAnimation(TVMotion.focus(reduced)) { presented = true } }
    }

    private func speed(_ item: InboxItem) -> String {
        guard item.state == "running", let live = item.live else { return item.statusTitle }
        if let at = live.at, Date().timeIntervalSince1970 - at > 60 { return "等待下载器更新" }
        guard live.speed >= 0, live.speed < Double(Int64.max) else { return item.statusTitle }
        return QueueTransfer.speed(Int64(live.speed))
    }

    private func meter(_ value: Double, note: String) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                Text("\(value, specifier: "%.1f")%").font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Cinema.accent).monospacedDigit()
                    .contentTransition(reduced ? .identity : .numericText(value: value))
                    .animation(TVMotion.change(reduced), value: value)
                Spacer()
                Text(note).font(.system(size: 25)).foregroundStyle(Cinema.quiet)
            }
            TVTransferBar(progress: value)
        }
    }

    @ViewBuilder private func transfer(_ job: QueueTransfer) -> some View {
        cover(job.info?.backdrop, note: filmLine(job.queueLabel, job.info?.site),
              formats: job.advertisedFormats(record: linked))
        let note = filmLine(job.amount, job.downloadSpeed, job.remaining.map { "剩余 " + $0 }, job.uploadSpeed,
                            job.info?.ratio.map { "分享率 \($0)" })
        if let value = entry.progress { meter(value, note: note) }
        else if !note.isEmpty { Text(note) }
        if !session.activityTools || queue.readOnly {
            Text("当前下载队列只读").foregroundStyle(Cinema.quiet)
        }
        if let error = queue.operationErrors[job.id] ?? job.info?.failure?.filmText {
            Text(error).foregroundStyle(Cinema.accent)
        }
        HStack(spacing: 16) {
            if session.can("下载管理"), session.activityTools, !queue.readOnly, queue.error == nil,
               job.info?.client?.filmText != nil, let action = job.action,
               ["pause", "resume", "retry"].contains(action) {
                Button(queue.busy.contains(job.id) ? "正在更新…" : job.actionTitle,
                       systemImage: job.failed ? "arrow.clockwise" : job.paused ? "play.fill" : "pause.fill") {
                    Task { await queue.perform(job, session: session) }
                }.accessibilityIdentifier("transfer.toggle")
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
            if let linked { filmButton(linked) }
        }
        if let name = job.releaseName { textBlock(name) }
        if let linked { record(linked) }
    }

    @ViewBuilder private func filmButton(_ item: InboxItem) -> some View {
        if CompanionFilm(task: item) != nil, session.can("我的媒体库") || session.can("探索") {
            Button("查看作品", systemImage: "film") { open(.record(item)) }
                .accessibilityIdentifier("activity.film")
        }
    }

    private func actions(_ item: InboxItem) -> some View {
        HStack(spacing: 16) {
            filmButton(item)
            if session.can("下载管理"), queue.entries.contains(where: { $0.info?.activity == item.id }) {
                Button("下载队列", systemImage: "arrow.down.circle") { nav.push(.activity(item.id)) }
                    .accessibilityIdentifier("activity.transfer")
            }
            Button(item.unread ? "标为已读" : "标为未读", systemImage: item.unread ? "envelope.open" : "envelope") {
                if !marking { mark(.record(item)) }
            }.accessibilityIdentifier("activity.mark")
        }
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

struct TVActivityTab: ButtonStyle {
    let active: Bool
    let namespace: Namespace.ID

    func makeBody(configuration: Configuration) -> some View {
        TVActivityFocus(selected: active, pressed: configuration.isPressed, underline: namespace) {
            configuration.label.font(.system(size: 29, weight: active ? .semibold : .regular))
                .padding(.horizontal, 26).frame(height: 64)
        }
    }
}

struct TVActivityRowStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        TVActivityFocus(selected: selected, pressed: configuration.isPressed) { configuration.label }
    }
}

private struct TVActivityFocus<Content: View>: View {
    let selected: Bool
    let pressed: Bool
    var underline: Namespace.ID?
    @ViewBuilder let content: () -> Content
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let tab = underline != nil
        let shape = RoundedRectangle(cornerRadius: tab ? 36 : 21, style: .continuous)
        content()
            .foregroundStyle(tab && focused ? Cinema.paper : selected ? Cinema.ink : Cinema.quiet)
            .background {
                if tab { shape.fill(focused ? Cinema.ink : Color.clear) }
                else { shape.fill(Cinema.accent.opacity(selected ? 0.12 : 0)) }
            }
            .overlay(alignment: .bottom) {
                if let underline, selected {
                    Capsule().fill(Cinema.vermilion).frame(width: 42, height: 5)
                        .matchedGeometryEffect(id: "section", in: underline)
                        .padding(.bottom, 3)
                }
            }
            .overlay(shape.strokeBorder(focused && !tab ? Cinema.ink : Color.clear, lineWidth: 4))
            .contentShape(shape)
            .animation(TVMotion.focus(reduced), value: focused)
            .animation(TVMotion.change(reduced), value: selected)
            .scaleEffect(pressed && !reduced ? 0.98 : 1)
            .opacity(pressed ? 0.82 : 1)
            .animation(TVMotion.press(reduced), value: pressed)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
