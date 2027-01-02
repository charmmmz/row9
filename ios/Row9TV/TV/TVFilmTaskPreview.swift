import SwiftUI

private func taskMoment(_ date: Date) -> String? {
    guard date.timeIntervalSince1970 > 0 else { return nil }
    let style = Date.FormatStyle.dateTime.locale(Locale(identifier: "zh_CN")).month().day()
        .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    return date.formatted(Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? style : style.year())
}

private extension TVActivityEntry {
    var episodeCode: String? {
        switch self {
        case .record(let item): item.episode?.filmText
        case .transfer(let row): row.info?.episode?.filmText
        default: nil
        }
    }

    var size: String? {
        switch self {
        case .record(let item): item.size
        case .transfer(let row): row.tvAmount
        default: nil
        }
    }

    var percentage: String? { progress.map { String(format: "%.1f%%", $0) } }

    func note(canOrganize: Bool) -> String? {
        guard case .record(let item) = self else { return nil }
        let file = canOrganize ? item.files?.first?.filmText.map { ($0 as NSString).lastPathComponent } : nil
        let note = item.tvIssueReason ?? file ?? item.timeline.first?.detail?.filmText
        return note == episodeCode || note == item.title ? nil : note
    }
}

struct TVFilmTaskRow: View {
    let group: TVActivityGroup
    let series: Bool
    let current: Bool
    let focused: Bool
    let selected: Bool
    @Environment(CompanionSession.self) private var session

    private var entry: TVActivityEntry { group.first }

    private var title: String {
        guard series else { return entry.status }
        if case .record(let item) = entry, let part = item.singleEpisode {
            if let count = group.episodeCount {
                return "第 \(part.season) 季 · \(count) 集"
            }
            return "第 \(part.season) 季 · 第 \(part.episode) 集"
        }
        if let match = entry.episodeCode?.uppercased().wholeMatch(of: /S([0-9]{1,3})/),
           let season = Int(match.1), season > 0 { return "第 \(season) 季 · 整季" }
        return entry.episodeCode ?? "剧集任务"
    }

    private var subtitle: String {
        switch entry {
        case .record(let item): filmLine(taskMoment(item.date), series ? nil : item.tvClient)
        case .transfer(let row): row.queueLabel
        default: ""
        }
    }

    private var label: String {
        if group.isSeason { return filmLine(group.caption, entry.status, subtitle, "选择单集") }
        return filmLine(current ? "本集" : nil, entry.episodeCode, entry.status, entry.percentage,
                        subtitle, entry.size, entry.note(canOrganize: session.can("媒体整理")))
    }

    var body: some View {
        HStack(spacing: 19) {
            Image(systemName: entry.symbol).font(.system(size: 34, weight: .medium))
                .frame(width: 46).foregroundStyle(focused ? Cinema.paper : entry.needsAttention ? Cinema.accent : Cinema.quiet)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 14) {
                    Text(title).font(.system(size: 32, weight: .semibold))
                    if current && !group.isSeason {
                        Text("本集").font(.system(size: 22, weight: .medium))
                            .foregroundStyle(focused ? Cinema.paper : Cinema.accent)
                            .padding(.horizontal, 12).frame(height: 33)
                            .background((focused ? Cinema.paper : Cinema.accent).opacity(0.11), in: .capsule)
                    }
                }
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 25)).monospacedDigit().opacity(0.71)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 8) {
                if series { Text(entry.status).font(.system(size: 26, weight: .medium)) }
                else if let size = entry.size { Text(size).font(.system(size: 28, weight: .medium)) }
                if !group.isSeason, let amount = entry.percentage {
                    Text(amount).font(.system(size: 25, weight: .semibold)).monospacedDigit()
                }
            }
            Image(systemName: "chevron.right").font(.system(size: 20, weight: .medium)).opacity(0.7)
        }
        .lineLimit(1)
        .padding(.horizontal, 23).frame(height: 113)
        .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
        .background(focused ? Cinema.ink : selected ? .white.opacity(0.17) : .black.opacity(0.59),
                    in: .rect(cornerRadius: 21))
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
    }
}

struct TVFilmTaskPreview: View {
    let group: TVActivityGroup
    let entry: TVActivityEntry
    let series: Bool
    let current: Bool
    let returns: Bool
    let episodeFocus: FocusState<String?>.Binding
    let openFocus: FocusState<Bool>.Binding
    let open: (TVActivityEntry) -> Void
    @Environment(CompanionSession.self) private var session

    private var events: [InboxItem.Event] {
        if case .record(let item) = entry { return item.timeline }
        return []
    }

    private var summary: String {
        switch entry {
        case .record(let item): filmLine(entry.size, item.tvClient, group.isSeason ? entry.percentage : nil)
        case .transfer(let row): filmLine(row.tvAmount, row.queueLabel)
        default: ""
        }
    }

    var body: some View {
        let note = entry.note(canOrganize: session.can("媒体整理"))
        let capacity = group.isSeason ? 4 - (note == nil ? 0 : 1) - (entry.progress == nil ? 0 : 1) : 4
        let limit = events.count > 3 ? 2 : capacity
        VStack(alignment: .leading, spacing: 17) {
            if group.isSeason {
                TVActivityEpisodes(group: group, entry: entry, episodeFocus: episodeFocus, inFilm: true, open: open)
                    .id(group.id)
            }
            header(total: events.count, limit: limit)
            if let progress = entry.progress { TVTransferBar(progress: progress) }
            if let note {
                Text(note).font(.system(size: 25)).lineLimit(1).truncationMode(.middle).foregroundStyle(Cinema.quiet)
            }
            if !events.isEmpty {
                timeline(Array(events.prefix(limit)))
            } else if case .transfer(let row) = entry {
                Text(filmLine(row.detailStatus, row.downloadSpeed, row.remaining.map { "剩余 " + $0 }))
                    .font(.system(size: 27)).foregroundStyle(Cinema.quiet)
            }
        }
        .padding(.horizontal, 30).padding(.vertical, 22)
        .background(.black.opacity(0.56), in: .rect(cornerRadius: 25))
    }

    private func header(total: Int, limit: Int) -> some View {
        HStack(spacing: 16) {
            if series {
                if let code = entry.episodeCode {
                    Text(filmLine(current ? "本集" : group.isSeason ? "预览" : nil, code))
                        .foregroundStyle(Cinema.accent).layoutPriority(1)
                        .accessibilityIdentifier("task.preview.episode")
                }
                if !summary.isEmpty { Text(summary) }
            } else {
                Text("任务进度").font(Cinema.heading(38))
            }
            if let formats = entry.formats, !formats.isEmpty {
                FilmListFormats(formats: formats, detail: true, singleLine: true)
            }
            Spacer(minLength: 0)
            if !group.isSeason || total > limit {
                Button(returns ? "返回任务" : total > limit ? "全部 \(total) 条" : "查看任务",
                       systemImage: returns ? "chevron.left" : "arrow.up.right") { open(entry) }
                    .buttonStyle(TVButton(zoom: false)).fixedSize()
                    .focused(openFocus)
                    .accessibilityIdentifier("task.preview.open")
            }
        }.font(.system(size: 27, weight: .medium)).lineLimit(1)
    }

    private func timeline(_ items: [InboxItem.Event]) -> some View {
        let moments = items.map { taskMoment(Date(timeIntervalSince1970: $0.time)) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                HStack(spacing: 23) {
                    ZStack {
                        Rectangle().fill(Cinema.ink.opacity(0.22)).frame(width: 2, height: 28)
                            .offset(y: -14).opacity(index > 0 ? 1 : 0)
                        Rectangle().fill(Cinema.ink.opacity(0.22)).frame(width: 2, height: 28)
                            .offset(y: 14).opacity(index + 1 < items.count ? 1 : 0)
                        Circle().fill(index == 0 ? Cinema.vermilion : Cinema.quiet).frame(width: 13, height: 13)
                    }.frame(width: 28)
                    Text(items[index].title).font(.system(size: 28, weight: .medium))
                        .foregroundStyle(index == 0 ? Cinema.ink : Cinema.ink.opacity(0.8))
                        .accessibilityIdentifier("task.preview.event.\(index)")
                    Spacer()
                    if let time = moments[index], index == 0 || time != moments[index - 1] {
                        Text(time).monospacedDigit().font(.system(size: 25)).foregroundStyle(Cinema.quiet)
                    }
                }.frame(height: 56).lineLimit(1)
            }
        }
    }
}
