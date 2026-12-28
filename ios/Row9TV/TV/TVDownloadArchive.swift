import SwiftUI

extension TVDownloadView {
    var focusID: String { "archive.\(self)" }
}

struct TVArchiveTabs: View {
    let selection: TVDownloadView
    let compact: Bool
    let focus: FocusState<String?>.Binding
    let select: (TVDownloadView) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(TVDownloadView.allCases, id: \.self) { view in
                let focused = focus.wrappedValue == view.focusID
                let active = selection == view
                Button { select(view) } label: {
                    Text(view.rawValue)
                        .font(.system(size: 28, weight: active ? .semibold : .medium))
                        .foregroundStyle(focused ? Cinema.paper : active ? Cinema.ink : Cinema.ink.opacity(0.74))
                        .padding(.horizontal, compact ? 12 : 19).frame(height: 60)
                        .background(focused ? Cinema.ink : .clear, in: .rect(cornerRadius: 15))
                        .overlay(alignment: .bottom) {
                            Capsule().fill(Cinema.accent).frame(height: 4).padding(.horizontal, compact ? 12 : 19)
                                .opacity(active ? 1 : 0)
                        }
                }
                .buttonStyle(TVMediaButton())
                .focused(focus, equals: view.focusID)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("activity." + view.focusID)
            }
        }
        .fixedSize()
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(.black.opacity(0.51), in: .rect(cornerRadius: 20))
        .focusSection()
    }
}

// A submission describes a release. Its database ID is unrelated to a personal task.
struct TVArchiveItem {
    let job: QueueTransfer
    let view: TVDownloadView

    init?(_ entry: TVActivityEntry, view: TVDownloadView?) {
        guard let view else { return nil }
        switch (view, entry) {
        case (.seed, .transfer(let job)) where job.seeding: self.job = job
        case (.tasks, .history(let job)), (.submissions, .history(let job)): self.job = job
        default: return nil
        }
        self.view = view
    }

    var taskID: Int? {
        guard view != .submissions, let id = job.info?.activity, id > 0 else { return nil }
        return id
    }

    var shared: Bool { view == .seed && taskID == nil }

    var title: String { job.task.title?.filmText ?? job.task.name?.filmText ?? "未识别影片" }

    var ratio: String? {
        guard view == .seed, let ratio = job.info?.ratio, ratio.isFinite, ratio >= 0 else { return nil }
        return String(format: "%.2f", ratio)
    }

    var uploaded: String? {
        guard view == .seed, let bytes = job.info?.uploaded, bytes >= 0 else { return nil }
        return QueueTransfer.bytes(bytes)
    }

    var speed: String? {
        guard job.seeding, job.task.state == "Seeding", let up = job.info?.up, up >= 0 else { return nil }
        return QueueTransfer.speed(up)
    }

    var time: String? {
        if let date = job.info?.date?.filmText {
            // History dates use the server's local clock, unlike the downloader's Unix timestamp.
            if let match = date.wholeMatch(of: /([0-9]{4})[-\/]([0-9]{2})[-\/]([0-9]{2})[ T]([0-9]{2}:[0-9]{2})(?::[0-9]{2})?/) {
                let year = String(match.1)
                let prefix = view == .submissions || Int(year) != Calendar.current.component(.year, from: .now) ? year + "/" : ""
                return "\(prefix)\(match.2)/\(match.3) \(match.4)"
            }
            return date
        }
        guard let added = job.info?.added, added > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(added))
        let style = Date.FormatStyle.dateTime.locale(Locale(identifier: "zh_CN")).month().day()
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return date.formatted(Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? style : style.year())
    }

    var status: String {
        switch view {
        case .seed, .queue: job.detailStatus
        case .tasks: job.info?.stage?.filmText.map(InboxItem.label) ?? "下载历史"
        case .submissions: job.info?.site?.filmText ?? "已提交"
        }
    }

    // History rows have a stage or site, not the live downloader's default state.
    func matchesHistory(_ word: String) -> Bool {
        if word.isEmpty { return true }
        return filmLine(job.title, job.task.name, job.task.year, job.info?.resolution, job.task.resolutionText,
                        job.info?.client, job.info?.site, job.info?.date, time, status)
            .localizedCaseInsensitiveContains(word)
    }

    var trailing: String {
        guard view == .seed, job.task.state == "Seeding" else { return status }
        if (job.info?.up ?? 0) > 0, let speed { return "↑ " + speed }
        return ratio.map { "分享率 " + $0 } ?? status
    }

    var infoPath: String? {
        guard job.info?.backdrop?.filmText == nil,
              let media = job.task.mediaDetailItem, let id = CompanionFilm(home: media).catalogID,
              let kind = job.task.mediaType, kind == "MOV" || kind == "TV" else { return nil }
        return "films/\(kind)/\(id)/info"
    }
}

struct TVArchiveRow: View {
    let item: TVArchiveItem
    let focused: Bool
    let selected: Bool
    let open: () -> Void

    var body: some View {
        if item.taskID != nil {
            Button(action: open) { content }
                .buttonStyle(TVMediaButton())
                .accessibilityHint("查看任务")
        } else {
            content.accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText).focusable()
        }
    }

    private var content: some View {
        let note = filmLine(item.time, item.shared ? "共享" : nil)
        return HStack(spacing: 22) {
            TVArtwork(path: item.job.task.imagePath?.filmText ?? item.job.info?.backdrop,
                      size: .thumbnail, initials: String(item.title.prefix(1)))
                .frame(width: 65, height: 97).clipShape(.rect(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 11) {
                Text(filmLine(item.title, item.job.info?.episode))
                    .font(.system(size: 32, weight: .semibold)).minimumScaleFactor(0.83)
                if !note.isEmpty {
                    Text(note).font(.system(size: 25, weight: .medium)).monospacedDigit().opacity(0.71)
                }
            }
            Spacer(minLength: 8)
            Text(item.trailing).font(.system(size: 27, weight: .medium)).monospacedDigit()
                .minimumScaleFactor(0.82).lineLimit(1)
                .frame(maxWidth: 235, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
        }
        .lineLimit(1)
        .padding(.leading, 17).padding(.trailing, 26).frame(height: 121)
        .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
        .background(focused ? Cinema.ink : selected ? Cinema.ink.opacity(0.15) : .black.opacity(0.59),
                    in: .rect(cornerRadius: 20))
    }
}

struct TVArchiveCaption: View {
    let item: TVArchiveItem
    let logo: UIImage?
    let readOnly: Bool

    private var symbol: String {
        switch item.view {
        case .submissions: "globe"
        case .seed, .queue: TVActivityEntry.transfer(item.job).symbol
        case .tasks: "clock"
        }
    }

    var body: some View {
        let job = item.job
        let formats = job.advertisedFormats(record: nil)
        let note = item.view == .submissions ? item.time.map { $0 + " 提交" } : filmLine(job.task.year, job.info?.episode)
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 13) {
                Label(filmLine(item.status, job.queueLabel, item.shared ? "共享任务" : nil), systemImage: symbol)
                    .foregroundStyle(Cinema.accent)
                if item.view == .seed && readOnly {
                    Image(systemName: "lock").accessibilityLabel("只读")
                        .foregroundStyle(Cinema.quiet)
                }
            }.font(.system(size: 29, weight: .medium)).lineLimit(2)
            Text(item.title).font(Cinema.heading(68)).lineLimit(2).minimumScaleFactor(0.6)
                .foregroundStyle(logo == nil ? Cinema.ink : .clear)
                .overlay(alignment: .leading) {
                    if let logo { Image(uiImage: logo).resizable().scaledToFit().accessibilityHidden(true) }
                }
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("activity.preview.title")
            if note?.filmText != nil || !formats.isEmpty {
                HStack(spacing: 22) {
                    if let note = note?.filmText { Text(note) }
                    if !formats.isEmpty { FilmListFormats(formats: formats, detail: true, singleLine: true) }
                }.font(.system(size: 29, weight: .medium))
            }
            if item.view == .seed && (item.speed != nil || item.uploaded != nil || item.ratio != nil) {
                HStack(spacing: 50) {
                    if let speed = item.speed { metric("上传速度", speed) }
                    if let uploaded = item.uploaded { metric("已上传", uploaded) }
                    if let ratio = item.ratio { metric("分享率", ratio) }
                }
            }
        }
        .shadow(color: .black.opacity(0.65), radius: 8)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(label).font(.system(size: 25)).foregroundStyle(Cinema.ink.opacity(0.83))
            Text(value).font(.system(size: 36, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.72)
        }.accessibilityElement(children: .combine)
    }
}
