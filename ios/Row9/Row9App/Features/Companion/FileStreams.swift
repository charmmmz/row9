import SwiftUI

struct FileStreams: View {
    let file: FilmHoldings.Version
    let movie: Bool
    let session: CompanionSession
    let title: String
    let target: SubtitleTarget?
    let update: (SubtitleTarget, SubtitleListing) -> Void
    @State private var managing: SubtitleTarget?
    @State private var inspection: FilmHoldings.Version.Inspection?
    @AppStorage("row9.streams.video") private var videoOpen = false
    @AppStorage("row9.streams.audio") private var audioOpen = true
    @AppStorage("row9.streams.subtitles") private var subtitleOpen = true
    @AppStorage("row9.streams.file") private var fileOpen = false
    @AppStorage("row9.streams.audioComments") private var commentsOpen = false

    private var details: FilmHoldings.Version.StreamDetails? {
        if let inspection, inspection.key == file.stream_probe?.key, let result = inspection.details {
            return result
        }
        return file.stream_details
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if movie {
                MovieFileName(file: file, canRead: session.can("媒体整理"), expanded: $fileOpen)
            }
            Divider()
            let fields = file.videoFields(details)
            let picture = file.videoFormats
            StreamHeader(title: "视频", icon: "viewfinder",
                         summary: file.codec?.filmText ?? (!picture.hasPicture && fields.isEmpty ? "暂无信息" : nil),
                         expanded: fields.isEmpty ? nil : $videoOpen, picture: picture)
            if !fields.isEmpty {
                StreamList {
                    StreamFields(fields: fields).padding(.horizontal, 14)
                }.cinemaReveal(videoOpen)
            }
            audio
            subtitles
            if !movie {
                Divider()
                StreamHeader(title: "文件", icon: "doc", summary: file.containerLabel, expanded: $fileOpen)
                VStack(alignment: .leading, spacing: 6) {
                    Text(file.file?.filmText ?? "未提供文件名")
                    if session.can("媒体整理"), let folder = file.folder?.filmText {
                        Text(folder).foregroundStyle(Cinema.quiet)
                    }
                }
                .font(.footnote).textSelection(.enabled).padding(.bottom, 12)
                .cinemaReveal(fileOpen)
            }
        }
        .task(id: file.stream_probe) {
            guard let target = file.stream_probe else { return }
            let result = try? await session.api.streamDetails(target)
            guard !Task.isCancelled, result?.key == target.key else { return }
            inspection = result
        }
        .sheet(item: $managing) { selected in
            SubtitleManager(session: session, target: selected, title: title, file: file) { listing in
                update(selected, listing)
            }
        }
        .onChange(of: session.subtitleManagement) { if !session.subtitleManagement { managing = nil } }
    }

    @ViewBuilder private var audio: some View {
        let audio = FilmAudioGroups(file)
        if !audio.sections.isEmpty {
            let compact = audioOpen ? nil : audio.primary
            StreamHeader(title: "音轨", icon: "waveform", summary: compact == nil ? audio.countLabel : nil,
                         expanded: $audioOpen, audio: compact)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(audio.sections) { section in
                    StreamList {
                        VStack(alignment: .leading, spacing: 0) {
                            if let title = section.title, audio.groupedLanguage == nil {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(title).font(.subheadline.weight(.semibold))
                                    Text("\(section.rows.count) 条").font(.caption).foregroundStyle(Cinema.quiet)
                                }
                                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                                .padding(.top, 12).padding(.bottom, 3)
                            }
                            ForEach(section.rows) { row in
                                let initiallyOpen = row.id == audio.primary?.id ||
                                    ((file.audio_tracks?.count ?? 0) <= 2 && !row.isCommentary && !row.isScore)
                                AudioMix(row: row, single: section.title == nil, fields: row.fields(details),
                                         initiallyOpen: initiallyOpen)
                                    .overlay(alignment: .top) {
                                        if row.id != section.id { Divider() }
                                    }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }
            }.cinemaReveal(audioOpen)
        } else if let tracks = file.audio, !tracks.isEmpty {
            // Older servers supply titles only. A file-level badge cannot describe multiple tracks.
            let byCommentary = Dictionary(grouping: tracks, by: FilmAudioGroups.isCommentaryTitle)
            StreamHeader(title: "音轨", icon: "waveform", summary: "\(tracks.count) 条", expanded: $audioOpen,
                         mark: tracks.count == 1 ? file.formats(forList: true).audio : nil)
            StreamList {
                if let main = byCommentary[false] { legacyTracks(main) }
                if let comments = byCommentary[true] {
                    if byCommentary[false] != nil { Divider() }
                    StreamHeader(title: "评论音轨", icon: "mic", summary: "\(comments.count) 条",
                                 expanded: $commentsOpen)
                        .padding(.horizontal, 12)
                    legacyTracks(comments).cinemaReveal(commentsOpen)
                }
            }
            .cinemaReveal(audioOpen)
        } else {
            let mark = file.formats(forList: true).audio
            StreamHeader(title: "音轨", icon: "waveform", summary: mark == nil ? "暂无信息" : nil,
                         expanded: nil, mark: mark)
        }
    }

    private func legacyTracks(_ tracks: [String]) -> some View {
        Text(tracks.joined(separator: "\n")).font(.footnote).lineSpacing(6)
            .textSelection(.enabled).padding(12)
    }

    @ViewBuilder private var subtitles: some View {
        if let tracks = file.subtitles, !tracks.isEmpty {
            let groups = FilmSubtitleGroups(tracks)
            StreamHeader(title: "字幕", icon: "captions.bubble",
                         summary: subtitleOpen ? nil : groups.preview, expanded: $subtitleOpen)
            SubtitleList(groups: groups).cinemaReveal(subtitleOpen)
        } else {
            StreamHeader(title: "字幕", icon: "captions.bubble",
                         summary: file.subtitles == nil ? "暂无信息" : "未发现字幕", expanded: nil)
        }
        if session.subtitleManagement, let target {
            if file.subtitles?.contains(where: { $0.external && $0.indexed == false }) == true {
                Label("已保存，等待媒体库更新", systemImage: "clock")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
            }
            Button {
                managing = target
            } label: {
                HStack {
                    Label("字幕管理", systemImage: "captions.bubble")
                    Spacer()
                    if session.can("下载管理") {
                        Text("搜索与下载").font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
            }
            .tint(Cinema.accent).accessibilityIdentifier("subtitles.manage")
        }
    }
}

private struct StreamFields: View {
    typealias Field = FilmHoldings.Version.StreamField
    let fields: [Field]
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var columnWidth: CGFloat = 96

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize { grid(columns: 3).frame(minWidth: columnWidth * 3) }
            grid(columns: 2).frame(minWidth: columnWidth * 2)
            grid(columns: 1)
        }
        .textSelection(.enabled)
        .padding(.vertical, 16)
    }

    private func grid(columns: Int) -> some View {
        let rows = stride(from: 0, to: fields.count, by: columns).map { fields[$0...].prefix(columns) }
        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 16) {
            ForEach(rows, id: \.first?.id) { row in
                GridRow {
                    ForEach(row) { field in
                        let first = field.id == row.first?.id
                        VStack(alignment: .leading, spacing: 5) {
                            Text(field.label).font(.caption).foregroundStyle(Cinema.quiet)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(field.value).font(.subheadline.weight(.medium)).monospacedDigit()
                                if let unit = field.unit {
                                    Text(unit).font(.caption).foregroundStyle(Cinema.quiet)
                                }
                            }
                        }
                        .fixedSize(horizontal: columns > 1, vertical: true)
                        .padding(.leading, first ? 0 : 12)
                        .padding(.trailing, field.id == row.last?.id ? 0 : 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .leading) {
                            if !first { Rectangle().fill(Cinema.line).frame(width: 1) }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

private struct StreamList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 14))
            .padding(.bottom, 8)
    }
}

struct MovieFileName: View {
    let file: FilmHoldings.Version
    let canRead: Bool
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canExpand: Bool {
        canRead && (file.original_file != nil || file.folder?.filmText != nil)
    }

    var body: some View {
        if canExpand {
            Button {
                withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded.toggle() }
            } label: {
                name.contentShape(Rectangle())
            }
            .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.quiet))
            .accessibilityIdentifier("detail.filename")
            .accessibilityValue(expanded ? "已展开" : "已收起")
            VStack(alignment: .leading, spacing: 5) {
                if let source = file.original_file {
                    Text("整理前文件名").font(.caption).foregroundStyle(Cinema.quiet)
                    Text(releaseName(source))
                }
                if let folder = file.folder?.filmText {
                    Text("所在目录").font(.caption).foregroundStyle(Cinema.quiet)
                        .padding(.top, file.original_file == nil ? 0 : 5)
                    Text(folder)
                }
            }
            .font(.footnote).textSelection(.enabled)
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 10))
            .padding(.bottom, 13).cinemaReveal(expanded)
        } else {
            name.foregroundStyle(Cinema.quiet).textSelection(.enabled)
        }
    }

    private var name: some View {
        HStack(spacing: 9) {
            Image(systemName: "doc").accessibilityHidden(true)
            Text(file.file?.filmText ?? "未提供文件名")
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if canExpand {
                Image(systemName: "chevron.down").font(.caption2.bold())
                    .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
            }
        }
        .font(.footnote).padding(.vertical, 7).frame(minHeight: 44)
    }

    private func releaseName(_ source: String) -> AttributedString {
        var text = AttributedString(source.filmText ?? "未找到可核对的整理记录")
        if let marker = file.cut?.matched?.filmText, let range = text.range(of: marker, options: .backwards) {
            text[range].foregroundColor = Cinema.accent
            text[range].font = .footnote.weight(.semibold)
        }
        return text
    }
}

struct StreamHeader: View {
    let title: String
    let icon: String
    let summary: String?
    let expanded: Binding<Bool>?
    var mark: FilmFormat?
    var picture: FilmFormats?
    var audio: FilmAudioGroups.Track?
    @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 13
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let expanded {
            Button {
                withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded.wrappedValue.toggle() }
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
            .accessibilityValue(expanded.wrappedValue ? "已展开" : "已收起")
        } else {
            label.accessibilityElement(children: .combine)
        }
    }

    private var label: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) {
                heading
                Spacer(minLength: 0)
                value.fixedSize()
                chevron
            }
            VStack(alignment: .trailing, spacing: 3) {
                HStack {
                    heading
                    Spacer()
                    chevron
                }
                value
            }
            .padding(.vertical, 9)
        }
        .frame(minHeight: 48)
    }

    private var heading: some View {
        HStack(spacing: 9) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(Cinema.quiet).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold))
        }
    }

    @ViewBuilder private var chevron: some View {
        if let expanded {
            Image(systemName: "chevron.down").font(.caption2.bold())
                .foregroundStyle(expanded.wrappedValue ? Cinema.accent : Cinema.quiet)
                .rotationEffect(.degrees(expanded.wrappedValue ? 180 : 0)).accessibilityHidden(true)
        }
    }

    private var value: some View {
        HStack(spacing: 8) {
            if let picture, picture.hasPicture { FilmListFormats(formats: picture, detail: true) }
            if let audio {
                if let mark = audio.mark {
                    FilmFormatMark(mark: mark, scale: min(scale, 13))
                } else if !audio.formatLabel.isEmpty {
                    FilmCodecMark(codec: audio.formatLabel, scale: min(scale, 13))
                } else {
                    Text(audio.languageNameOrIndex).font(.footnote)
                }
                if !audio.channelText.isEmpty { Text(audio.channelText).font(.footnote).monospacedDigit() }
            }
            if let mark { FilmFormatMark(mark: mark, scale: min(scale, 15)) }
            if let summary {
                Text(summary).font(.footnote).monospacedDigit().foregroundStyle(Cinema.quiet)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

private struct AudioMix: View {
    let row: FilmAudioGroups.Row
    let single: Bool
    let fields: [FilmHoldings.Version.StreamField]
    private var canExpand: Bool { !fields.isEmpty || row.originalTitle != nil }
    @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 13
    @ScaledMetric(relativeTo: .footnote) private var waveSize: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage private var expanded: Bool

    init(row: FilmAudioGroups.Row, single: Bool, fields: [FilmHoldings.Version.StreamField], initiallyOpen: Bool) {
        self.row = row
        self.single = single
        self.fields = fields
        _expanded = AppStorage(wrappedValue: initiallyOpen, "row9.streams.\(row.disclosureKey)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded.toggle() }
            } label: {
                ViewThatFits(in: .horizontal) {
                    line(compact: false)
                    line(compact: true)
                    VStack(alignment: .leading, spacing: 5) {
                        if single { language }
                        artwork(size: min(scale, 12))
                        trailing.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(.vertical, 7)
                }
                .frame(minHeight: 46).contentShape(Rectangle())
            }
            .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
            .disabled(!canExpand)
            .accessibilityLabel(filmLine(row.isCommentary ? nil : row.name, row.mix,
                                         row.track.formatLabel, row.track.channelText, row.quality(in: fields)))
            .accessibilityHint(canExpand ? "查看音轨明细" : "")
            .accessibilityValue(canExpand ? (expanded ? "已展开" : "已收起") : "")
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                if !fields.isEmpty {
                    StreamFields(fields: fields)
                }
                if let title = row.originalTitle {
                    Text(title).font(.caption).foregroundStyle(Cinema.quiet).textSelection(.enabled)
                        .padding(.top, fields.isEmpty ? 12 : 0).padding(.bottom, 12)
                }
            }
            .cinemaReveal(expanded && canExpand)
        }
    }

    private var language: some View {
        Text(row.name).font(.footnote.weight(.medium))
    }

    private func line(compact: Bool) -> some View {
        let gap: CGFloat = compact ? 5 : 9
        return HStack(spacing: 0) {
            if single {
                language.fixedSize()
                Spacer(minLength: gap)
            }
            artwork(size: min(scale, compact ? 11 : 15)).fixedSize()
            if !single { Spacer(minLength: gap) }
            trailing.fixedSize()
                .padding(.leading, single ? gap : 0)
        }
    }

    private func artwork(size: CGFloat) -> some View {
        HStack(spacing: 8) {
            if let mark = row.track.mark {
                FilmFormatMark(mark: mark, scale: size)
            } else if !row.track.formatLabel.isEmpty {
                FilmCodecMark(codec: row.track.formatLabel, scale: size)
                    .padding(.leading, row.track.formatLabel.lowercased() == "flac" ? -0.32 * size : 0)
            }
            if !single {
                if let mix = row.mix {
                    Text(mix).font(.footnote).foregroundStyle(Cinema.quiet)
                } else if row.track.formatLabel.isEmpty {
                    Text(row.title).font(.footnote)
                }
            }
        }
    }

    private var trailing: some View {
        HStack(spacing: 8) {
            if let frame = FilmMarkMetrics.shared?.lossless {
                let size = min(waveSize, 14)
                Color.clear.frame(width: frame.width * size, height: size).overlay {
                    if row.track.lossless == true {
                        FilmMarkArtwork(asset: "audio-lossless", label: "无损音频", metrics: frame, scale: size)
                    }
                }
            }
            Text(row.track.channelText).font(.footnote).monospacedDigit()
                .frame(minWidth: 25, alignment: .trailing)
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                .frame(width: 14).foregroundStyle(expanded ? Cinema.accent : Cinema.quiet)
                .opacity(canExpand ? 1 : 0)
                .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
        }
    }
}

private struct SubtitleList: View {
    let groups: FilmSubtitleGroups
    @AppStorage("row9.streams.otherLanguages") private var others = false
    @AppStorage("row9.streams.subtitleComments") private var comments = false

    var body: some View {
        StreamList {
            rows(groups.main, kind: "main")
            if !groups.other.isEmpty {
                if !groups.main.isEmpty {
                    Divider()
                    StreamHeader(title: "其他语言", icon: "globe", summary: nil, expanded: $others)
                        .padding(.horizontal, 12)
                }
                VStack(spacing: 0) {
                    if !groups.main.isEmpty { Divider() }
                    rows(groups.other, kind: "other")
                }.cinemaReveal(others || groups.main.isEmpty)
            }
            if !groups.comments.isEmpty {
                if !groups.main.isEmpty || !groups.other.isEmpty { Divider() }
                StreamHeader(title: "评论字幕", icon: "mic", summary: nil, expanded: $comments)
                    .padding(.horizontal, 12)
                VStack(spacing: 0) {
                    Divider()
                    rows(groups.comments, kind: "commentary")
                }.cinemaReveal(comments)
            }
        }
    }

    private func rows(_ entries: [FilmSubtitleGroups.Row], kind: String) -> some View {
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, row in
            if index > 0 { Divider() }
            SubtitleRow(row: row, preferenceKey: "row9.streams.subtitle.\(kind).\(index)")
        }
    }
}

private struct SubtitleRow: View {
    let row: FilmSubtitleGroups.Row
    @AppStorage private var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(row: FilmSubtitleGroups.Row, preferenceKey: String) {
        self.row = row
        _expanded = AppStorage(wrappedValue: false, preferenceKey)
    }

    var body: some View {
        let details = row.details
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) { expanded.toggle() }
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(row.name)
                        Spacer(minLength: 0)
                        HStack(spacing: 9) {
                            ForEach(details, id: \.self) { detail in
                                if detail != details.first { Divider().frame(height: 14) }
                                Text(detail)
                            }
                        }
                        .font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.name)
                        Text(details.joined(separator: "\n")).font(.footnote).foregroundStyle(Cinema.quiet)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.subheadline).padding(.vertical, 7)
                .frame(minHeight: 45).contentShape(Rectangle())
            }
            .buttonStyle(CinemaDisclosure.PressStyle(color: Cinema.ink))
            .accessibilityHint("查看字幕来源")
            .accessibilityValue(expanded ? "已展开" : "已收起")
            Text(row.tracks.map(\.summary).joined(separator: "\n"))
                .font(.footnote).foregroundStyle(Cinema.quiet)
                .padding(.bottom, 10).cinemaReveal(expanded)
        }
        .padding(.horizontal, 12)
    }
}

struct VersionRemovalRequest: Identifiable {
    let target: LibraryVersionTarget
    let server: String
    var file: FilmHoldings.Version? = nil
    var id: LibraryVersionTarget { target }

    struct Preview: Decodable {
        let ticket, path: String
        let size: Int64
        let links: Int
        let download: Download?

        struct Download: Decodable {
            let ticket, path, client, name, blocked: String?
        }

        var canDeleteBoth: Bool { download?.ticket?.filmText != nil && links == 2 && download?.blocked == nil }
        func reclaimed(both: Bool) -> Int64 { links == 1 || (both && canDeleteBoth) ? size : 0 }
    }
    struct Result: Decodable {
        let removed, refreshed: Bool
    }

    func preview(using api: NastoolAPIClient) async throws -> Preview {
        var fields = target.fields
        fields["server"] = server
        return try await api.companion("library/versions/preview", body: fields)
    }

    func remove(_ preview: Preview, both: Bool = false, using api: NastoolAPIClient) async throws -> Bool {
        var fields = target.fields
        fields["server"] = server
        if both {
            guard preview.canDeleteBoth, let ticket = preview.download?.ticket else {
                throw NastoolAPIError.invalidResponse
            }
            fields["scope"] = "full"
            fields["ticket"] = ticket
        } else {
            fields["ticket"] = preview.ticket
        }
        fields["confirmed"] = true
        let result: Result = try await api.companion("library/versions/remove", body: fields)
        guard result.removed else { throw NastoolAPIError.invalidResponse }
        return result.refreshed
    }
}

struct VersionRemoval: View {
    let session: CompanionSession
    let request: VersionRemovalRequest
    let title: String
    let poster: String?
    let removed: (Bool) -> Void
    @State private var preview: VersionRemovalRequest.Preview?
    @State private var failure: String?
    @State private var writing = false
    @State private var both = false
    @State private var paths = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("删除此版本？").font(Cinema.heading(23)).accessibilityAddTraits(.isHeader)
                    if let preview {
                        summary(preview)
                        locations(preview)
                        Divider()
                        if preview.links > 1 {
                            option(false, "仅从片库移除", preview.download?.ticket == nil
                                   ? "保留其他硬链接和下载任务" : "保留下载源文件和做种任务")
                            if let download = preview.download {
                                option(true, "彻底删除此版本", download.blocked ?? "同时删除下载源文件和下载任务",
                                       disabled: !preview.canDeleteBoth)
                            }
                            Divider()
                        } else {
                            Text("这是最后一个硬链接，删除后无法恢复。").foregroundStyle(Cinema.quiet)
                        }
                    } else if let failure {
                        Text(failure)
                        Button("重新核对") { Task { await check() } }.frame(minHeight: 44)
                    } else {
                        CinemaLoading("正在核对片库文件")
                    }
                }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 30).padding(.bottom, 8)
            }
            VStack(spacing: 16) {
                if let preview {
                    let bytes = preview.reclaimed(both: both)
                    HStack {
                        Label("预计释放空间", systemImage: "externaldrive").foregroundStyle(Cinema.quiet)
                        Spacer()
                        Text(bytes == 0 ? "0 B" : size(bytes)).fontWeight(.semibold)
                    }.font(.subheadline)
                }
                HStack(spacing: 12) {
                    Button { dismiss() } label: {
                        Text("取消").frame(maxWidth: .infinity, minHeight: 48)
                            .background(Cinema.wash, in: Capsule())
                    }
                    if let preview {
                        let permanent = both || preview.links == 1
                        Button {
                            submit(preview)
                        } label: {
                            Group {
                                if writing { CinemaLoading("正在删除") }
                                else { Text(permanent ? "永久删除" : "从片库移除") }
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .foregroundStyle(permanent ? Color.white : Cinema.paper)
                            .background(permanent ? Color(red: 0.72, green: 0.14, blue: 0.1) : Cinema.ink, in: Capsule())
                        }
                        .accessibilityIdentifier("detail.confirmDeleteVersion")
                    }
                }.font(.body.weight(.medium)).buttonStyle(.plain)
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .disabled(writing)
        .background(Cinema.surface).foregroundStyle(Cinema.ink)
        .interactiveDismissDisabled(writing)
        .presentationDetents([.height(510), .large])
        .presentationDragIndicator(.visible)
        .task { await check() }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    private func summary(_ preview: VersionRemovalRequest.Preview) -> some View {
        HStack(spacing: 12) {
            if let poster {
                HomeAuthenticatedRemoteImage(path: poster, baseURL: session.api.baseURL, api: session.api)
                    .frame(width: 52, height: 78).clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(filmLine(title, request.target.episodeLabel)).font(.headline)
                HStack {
                    if let formats = request.file?.videoFormats, formats.hasPicture {
                        FilmListFormats(formats: formats, detail: true)
                    }
                    Text(size(preview.size))
                }
                Text(URL(fileURLWithPath: preview.path).lastPathComponent)
                    .font(.footnote).foregroundStyle(Cinema.quiet).textSelection(.enabled)
            }
        }
    }

    private func locations(_ preview: VersionRemovalRequest.Preview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("文件位置", systemImage: "folder")
                CinemaDisclosureButton(expanded: $paths, title: "\(preview.links) 个硬链接", alignment: .trailing, color: Cinema.quiet)
            }
            VStack(alignment: .leading, spacing: 10) {
                location("片库文件", preview.path, remove: true)
                if let source = preview.download?.path { location("下载源文件", source, remove: both) }
                if let task = preview.download?.name {
                    location(preview.download?.client ?? "下载任务", task, remove: both)
                }
            }.cinemaReveal(paths)
        }
    }

    private func location(_ label: String, _ value: String, remove: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).fontWeight(.medium)
                Spacer()
                Text(remove ? "删除" : "保留").foregroundStyle(remove ? Color.red : Cinema.quiet)
            }
            Text(value).textSelection(.enabled).foregroundStyle(Cinema.quiet)
        }.font(.footnote)
    }

    private func option(_ full: Bool, _ label: String, _ note: String, disabled: Bool = false) -> some View {
        Button {
            both = full
        } label: {
            HStack(spacing: 12) {
                Image(systemName: both == full ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(both == full ? Cinema.accent : Cinema.quiet)
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.body.weight(.medium)).foregroundStyle(disabled ? Cinema.quiet : Cinema.ink)
                    Text(note).font(.footnote).foregroundStyle(Cinema.quiet)
                }
                Spacer(minLength: 0)
                if disabled { Image(systemName: "lock").foregroundStyle(Cinema.quiet) }
            }.frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).multilineTextAlignment(.leading).disabled(disabled)
            .accessibilityAddTraits(both == full ? .isSelected : [])
    }

    private func submit(_ preview: VersionRemovalRequest.Preview) {
        guard !writing else { return }
        writing = true
        Task {
            do { removed(try await request.remove(preview, both: both, using: session.api)) }
            catch {
                self.preview = nil
                failure = error.localizedDescription
                writing = false
            }
        }
    }

    private func check() async {
        both = false
        paths = false
        failure = nil
        do { preview = try await request.preview(using: session.api) }
        catch { failure = error.localizedDescription }
    }
}
