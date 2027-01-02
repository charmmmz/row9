import SwiftUI

struct TaskRecord: View {
    let session: CompanionSession
    let initial: InboxItem
    let backTitle: String?
    var opened = true
    var parentFilm: CompanionFilm?
    var onOpenFilm: (() -> Void)?
    var showTransfer: (() -> Void)?
    var coverStage: CoverStage<BannerData>?
    let close: () -> Void
    @State private var presentedFilm: CompanionFilm?
    @State private var update: InboxItem?
    @State private var message: String?
    private enum Operation { case update, refresh, handleMissing }
    @State private var operation: Operation?
    private var busy: Bool { operation != nil }
    @State private var files = false
    @State private var conflict: InboxItem?
    @State private var submitted: Int?
    @Environment(\.scenePhase) private var phase

    private var item: InboxItem {
        if let update, update.id == initial.id, update.revision >= initial.revision,
           (update.ticket?.version ?? 0) >= (initial.ticket?.version ?? 0) { return update }
        return initial
    }

    var body: some View {
        ScrollView {
            if item.state == "watched", let ticket = item.ticket {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        if let backTitle {
                            Button(backTitle, systemImage: "chevron.left", action: close)
                        } else {
                            Text("观影票根").font(Cinema.heading(22))
                        }
                        Spacer()
                        Text(item.summary).font(.caption).foregroundStyle(Cinema.quiet)
                        Button(item.unread ? "标为已读" : "标为未读", systemImage: item.unread ? "envelope.open" : "envelope") {
                            Task { await mark(!item.unread) }
                        }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(busy)
                    }
                    Button {
                        onOpenFilm?()
                        presentedFilm = CompanionFilm(task: item)
                    } label: {
                        MovieTicketFace(session: session, item: item, expanded: true).id(item.id)
                    }
                    .buttonStyle(.plain).accessibilityHint("查看影片详情")
                    .accessibilityIdentifier("activity.film.\(item.id)")
                    .contextMenu { coverActions }
                    if let message { Text(message).font(.footnote).foregroundStyle(Cinema.accent) }
                    MovieTicketEditor(session: session, item: item, ticket: ticket, opened: opened) { await refresh() }
                        .id(item.id)
                }
                .padding(20).foregroundStyle(Cinema.ink)
            } else {
                DetailCard(
                    cover: cover.contextMenu { coverActions }.accessibilityActions { coverActions },
                    backTitle: backTitle, close: backTitle == nil ? nil : close
                ) {
                    details.padding(.bottom, 20)
                }
            }
        }
        .sheet(item: $presentedFilm) { film in
            MovieSheet(session: session, film: film, originTaskID: initial.state == "watched" ? nil : initial.id)
        }
        .task(id: opened) {
            if opened && item.unread { await mark(false) }
        }
        .task(id: phase) {
            guard item.state != "watched" else { return }
            // A late stream analysis changes the formats, not the task revision.
            var checks = [35, 120, 300].makeIterator()
            while phase == .active && !Task.isCancelled {
                var delay = 6
                if item.state == "ready" {
                    guard item.formats != nil, item.listFormats == nil, session.can("我的媒体库"),
                          let next = checks.next() else { return }
                    delay = next
                }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                if !busy { await refresh() }
            }
        }
        .onChange(of: session.revision) { if !busy { Task { await refresh() } } }
        .confirmationDialog(
            "保留原文件并另存新版本？",
            isPresented: Binding(
                get: { conflict != nil }, set: { if !$0 { conflict = nil } }
            ), titleVisibility: .visible, presenting: conflict
        ) { snapshot in
            Button("保留两个版本") { Task { await submit("keep", snapshot: snapshot) } }
            Button("取消", role: .cancel) {}
        } message: { snapshot in
            if let pair = snapshot.conflict {
                Text(
                    "原文件 \(pair.old) · \(Self.bytes(pair.oldSize))\n新文件 \(pair.new) · \(Self.bytes(pair.newSize))"
                )
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            headline
            if let showTransfer {
                Button("查看下载队列", systemImage: "arrow.down.circle", action: showTransfer)
                    .font(.subheadline.weight(.medium)).foregroundStyle(Cinema.accent)
                    .frame(minHeight: 44)
            }
            if session.activityTools, session.can("媒体整理"), let mode = item.review,
                mode == "conflict" || (mode == "identify" && session.can("资源搜索")) {
                ActivityFileReview(session: session, item: item, conflict: mode == "conflict") {
                    await refresh()
                }.id(item.revision)
            }
            if let choices = item.torrentChoices, session.can("下载管理") {
                TorrentConfirmation(choices: choices, initialType: item.type) { [snapshot = item] kind, mid in
                    await identify(snapshot, kind: kind, mid: mid)
                }
                .id(item.revision)
                .disabled(busy)
            }
            if operation == .refresh {
                CinemaLoading("正在刷新任务").padding(.bottom, 8)
            } else if let message {
                Text(message).font(.footnote).foregroundStyle(Cinema.failure).padding(.bottom, 8)
            }
            Divider()
            if item.state == "watched" {
                WatchedRatings(session: session, id: item.id).id(item.id)
            } else if files { fileDetails } else { ActivityTimeline(item: item).id(item.id) }
        }
    }

    @ViewBuilder private var coverActions: some View {
        let unread = item.unread
        Button(unread ? "标为已读" : "标为未读", systemImage: unread ? "envelope.open" : "envelope") {
            Task { await mark(!unread) }
        }.disabled(busy)
        Button("刷新任务", systemImage: "arrow.clockwise") {
            Task {
                guard !busy else { return }
                operation = .refresh
                defer { operation = nil }
                message = nil
                await refresh()
            }
        }.disabled(busy)
    }

    @ViewBuilder private var cover: some View {
        let film = CompanionFilm(task: item)
        let banner = FilmBanner(
            session: session, film: film, image: item.image, backdrop: item.backdrop,
            original: item.original_title, title: item.title, subtitle: item.subtitle, stage: coverStage)
        if let film {
            let returnsToFilm = parentFilm?.type == film.type && parentFilm?.catalogID == film.catalogID
            Button {
                guard !banner.holdingPrevious else { return }
                if returnsToFilm {
                    close()
                } else {
                    onOpenFilm?()
                    presentedFilm = film
                }
            } label: {
                banner.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .coverInteraction(!banner.holdingPrevious)
            .accessibilityLabel("\(item.title)，\(returnsToFilm ? "返回影片详情" : "查看影片详情")")
            .accessibilityValue(item.subtitle)
            .accessibilityIdentifier("activity.film.\(item.id)")
        } else {
            banner.accessibilityElement(children: .combine)
        }
    }

    private var headline: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    StageMark(state: item.state, progress: item.progress).accessibilityHidden(true)
                    Text(item.statusTitle).font(.headline)
                        .foregroundStyle(StageMark.isFailure(item.state) ? Cinema.failure : Cinema.ink)
                }
                if let formats = item.listFormats { FilmListFormats(formats: formats) }
                if item.state != "watched", !item.summary.isEmpty {
                    Text(item.summary).font(.caption).foregroundStyle(Cinema.quiet)
                }
                if item.shared == true { Text("共享订阅").font(.caption).foregroundStyle(Cinema.quiet) }
            }
            Spacer(minLength: 0)
            if item.state == "watched" {
                let date = item.date
                let day = Calendar.current.isDateInToday(date) ? "今天" : Calendar.current.isDateInYesterday(date)
                    ? "昨天" : date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
                let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                Text(filmLine(day + " " + time, item.summary))
                    .font(.caption.monospacedDigit()).foregroundStyle(Cinema.quiet)
            }
            Group {
                if let action = item.action, session.can(action.permission),
                   !(action.code == "keep" && session.activityTools && item.review == "conflict") {
                    Button {
                        let snapshot = item
                        if action.code == "keep" {
                            conflict = snapshot
                        } else {
                            Task { await submit(action.code, snapshot: snapshot) }
                        }
                    } label: {
                        if operation == .handleMissing {
                            CinemaLoading("正在核对任务", iconOnly: true, tint: Cinema.paper)
                        } else {
                            Text(submitted == item.revision ? "已提交" : action.name)
                        }
                    }.disabled(submitted == item.revision)
                } else if let url = item.watchLink, session.can("我的媒体库") {
                    VStack(spacing: 0) {
                        Link("打开 Jellyfin", destination: url)
                        if item.files?.isEmpty == false {
                            Button(files ? "任务记录" : "查看文件") { files.toggle() }
                                .buttonStyle(.plain).foregroundStyle(Cinema.quiet).frame(minHeight: 44)
                        }
                    }
                } else if item.state == "ready" && item.files?.isEmpty == false {
                    Button(files ? "任务记录" : "查看文件") { files.toggle() }
                }
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(Cinema.ink)
                .foregroundStyle(Cinema.paper).font(.footnote.weight(.semibold)).disabled(busy)
        }.padding(.vertical, 17)
    }

    private var fileDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("文件信息").font(.headline)
            Text(item.subtitle)
            if let names = item.files, !names.isEmpty {
                ForEach(Array(Set(names)).sorted(), id: \.self) { name in Text(name).textSelection(.enabled) }
            } else {
                Text("暂无可查看的文件名").foregroundStyle(Cinema.quiet)
            }
            Text(item.date, style: .date)
        }.font(.subheadline).padding(.vertical)
    }


    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func mark(_ unread: Bool) async {
        guard !busy else { return }
        operation = .update
        defer { operation = nil }
        do {
            _ = try await session.mark(unread ? "unread" : "read", item: item)
            await refresh()
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func refresh() async {
        do {
            let page: InboxPage = try await session.api.companion("activity", query: session.activityQuery(["item": String(item.id)]))
            guard !Task.isCancelled, let latest = page.items.first, latest.id == item.id,
                latest.revision >= item.revision, (latest.ticket?.version ?? 0) >= (item.ticket?.version ?? 0)
            else { return }
            let changed = item.revision != latest.revision
            update = latest
            session.observe(page)
            if changed {
                message = nil
                session.changed()
            }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func identify(_ snapshot: InboxItem, kind: String, mid: String) async {
        guard !busy, snapshot.revision == item.revision else { return }
        operation = .update
        message = nil
        defer { operation = nil }
        do {
            let _: CompanionReply = try await session.api.companion(
                "activity/identify",
                body: ["id": snapshot.id, "revision": snapshot.revision, "type": kind, "tmdbid": mid])
            await refresh()
        } catch {
            await refresh()
            message = error.localizedDescription
        }
    }

    private func submit(_ operation: String, snapshot: InboxItem) async {
        guard !busy, snapshot.revision == item.revision else { return }
        self.operation = operation == "handle-missing" ? .handleMissing : .update
        message = nil
        defer { self.operation = nil }
        do {
            let _: CompanionReply = try await session.api.companion(
                "activity/action",
                body: [
                    "id": snapshot.id, "revision": snapshot.revision, "operation": operation,
                ])
            submitted = snapshot.revision
            message = operation == "handle-missing" ? "已处理" : "已提交，等待服务端确认"
            await refresh()
        } catch {
            await refresh()
            message = error.localizedDescription
        }
    }
}

struct WatchedRatings: View {
    let session: CompanionSession
    let id: Int
    var heading = true
    private struct Response: Decodable { let ratings: [HomeMediaRating] }
    @State private var badges: [HomeDetailRatingBadge]?
    @State private var width: CGFloat = 0
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if heading { Text("去评分").font(.headline).accessibilityAddTraits(.isHeader) }
            if let failure {
                ServerNotice(message: failure) { await load() }
            } else if let badges {
                if badges.isEmpty {
                    Button("暂无匹配的评分页面，重新查找") { Task { await load() } }
                        .font(.subheadline).foregroundStyle(Cinema.accent).frame(minHeight: 44)
                } else if width > 0 {
                    DetailRatings(badges: badges, width: width)
                }
            } else {
                CinemaLoading("正在读取平台评分")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.vertical, 18)
        .task { await load() }
    }

    private func load() async {
        failure = nil
        badges = nil
        do {
            let response: Response = try await session.api.companion("activity/watched/\(id)/ratings")
            guard !Task.isCancelled else { return }
            badges = HomeDetailRating.linkedBadges(response.ratings)
        } catch {
            if !Task.isCancelled { failure = error.displayMessage }
        }
    }
}

struct ActivityTimeline: View {
    private let events: [InboxItem.Event]
    private let state: String?
    private let headingDate: Date?

    init(item: InboxItem, showsHeading: Bool = true) {
        events = item.timeline
        state = item.state
        headingDate = showsHeading ? item.date : nil
    }

    init(history: [InboxItem.Event]) {
        events = history
        state = nil
        headingDate = nil
    }

    private struct Step: Identifiable {
        let id: String
        let value: InboxItem.Event
        let last: Bool
    }
    private var steps: [Step] {
        var occurrences = [String: Int]()
        return events.reversed().enumerated().map { index, event in
            let key = "\(event.time)-\(event.kind)"
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            return Step(id: "\(key)-\(occurrence)", value: event, last: index == 0)
        }.reversed()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let headingDate {
                HStack {
                    Text("任务记录").font(.headline)
                    Spacer()
                    Text(headingDate, format: .dateTime.month().day().locale(Locale(identifier: "zh_CN")))
                        .font(.caption).foregroundStyle(Cinema.quiet)
                }.padding(.vertical, 16)
            }
            CinemaHistoryRows(items: steps, id: \.id, preview: headingDate == nil ? nil : 2) { step in
                let event = step.value
                HStack(alignment: .top, spacing: 12) {
                    StageMark(state: event.kind).frame(height: 21)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            event.kind == "running" && event.kind != state
                                ? "开始下载" : event.title
                        )
                        .font(.subheadline)
                        if state == nil {
                            Text(Date(timeIntervalSince1970: event.time), format: .dateTime.year().month().day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                                .font(.footnote.monospacedDigit()).foregroundStyle(Cinema.quiet)
                        }
                        if let detail = event.detail?.filmText {
                            Text(detail).font(.caption).foregroundStyle(Cinema.quiet)
                        }
                    }
                    Spacer()
                    if state != nil {
                        Text(
                            Date(timeIntervalSince1970: event.time),
                            format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                        )
                        .font(.footnote.monospacedDigit()).foregroundStyle(Cinema.quiet).fixedSize()
                    }
                }
                .padding(.bottom, 14).frame(minHeight: 52, alignment: .top)
                .background(alignment: .leading) {
                    if !step.last {
                        Rectangle().fill(Cinema.line).frame(width: 1).padding(.leading, 8).padding(.top, 22)
                    }
                }
            }
        }
    }
}

private struct TorrentConfirmation: View {
    let choices: [InboxItem.TorrentChoice]
    let initialType: String?
    let confirm: (String, String) async -> Void
    @State private var selectedType: String?
    @State private var mid = ""
    @State private var saving = false

    private var kind: String { selectedType ?? initialType ?? "MOV" }
    private var valid: Bool {
        !mid.isEmpty && mid.count <= 16 && mid.first != "0" && mid.utf8.allSatisfy { (48...57).contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(choices) { choice in
                let selected = choice.type == kind && choice.tmdbid == mid
                Button {
                    selectedType = choice.type
                    mid = choice.tmdbid
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(filmLine(choice.title, choice.year))
                            Text("TMDB " + choice.tmdbid).font(.caption).foregroundStyle(Cinema.quiet)
                        }
                        Spacer()
                        if selected { Image(systemName: "checkmark").foregroundStyle(Cinema.accent) }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            HStack {
                Picker("影片类型", selection: Binding(get: { kind }, set: { selectedType = $0 })) {
                    Text("电影").tag("MOV")
                    Text("剧集").tag("TV")
                }.pickerStyle(.menu)
                TextField("TMDB 编号", text: $mid)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
            }
            Button(saving ? "正在关联…" : "确认关联") {
                saving = true
                Task {
                    await confirm(kind, mid)
                    saving = false
                }
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .tint(Cinema.ink).foregroundStyle(Cinema.paper)
            .disabled(!valid || saving)
        }
        .font(.subheadline)
        .padding(.bottom, 16)
    }
}
