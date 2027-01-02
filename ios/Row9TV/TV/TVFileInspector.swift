import SwiftUI

/// Everything shown on this page comes from one version, including its own stream lookup.
struct TVFileInspection {
    typealias Version = FilmHoldings.Version
    let file: Version
    let target: SubtitleTarget?
    let audio: FilmAudioGroups

    init(film: CompanionFilm, file: Version, season: Int, episode: Int?) {
        self.file = file
        target = SubtitleTarget(film: film, file: file, season: season, episode: episode)
        audio = FilmAudioGroups(file)
    }

    var probe: Version.Probe? {
        guard let target, let probe = file.stream_probe, probe.kind == target.kind,
              probe.item == target.item, probe.season == target.season,
              probe.key.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        return probe
    }

    func details(_ result: Version.Inspection?) -> Version.StreamDetails? {
        guard let result, result.key == probe?.key, let fields = result.details else { return file.stream_details }
        return fields
    }

    var formats: FilmFormats {
        // Legacy title lists don't identify which of several tracks supplied the file-level badge.
        if audio.sections.isEmpty, let titles = file.audio, !titles.isEmpty,
           titles.count > 1 || Self.legacyKind(titles[0]) != .main { return file.videoFormats }
        return file.formats()
    }

    private enum Kind { case main, score, commentary }
    private static func legacyKind(_ title: String) -> Kind {
        if FilmAudioGroups.isCommentaryTitle(title) { return .commentary }
        if title.contains(/(?i)\bisolated (?:score|music)\b|独立配乐/) { return .score }
        return .main
    }

    var legacyTracks: [String] {
        guard audio.sections.isEmpty else { return [] }
        let tracks = (file.audio ?? []).compactMap(\.filmText)
        let groups = Dictionary(grouping: tracks, by: Self.legacyKind)
        return [Kind.main, .score, .commentary].flatMap { groups[$0] ?? [] }
    }
}

struct TVFileInspector: View {
    typealias Version = FilmHoldings.Version
    let film: CompanionFilm
    private let model: TVFileInspection
    private let episodeLabel: String?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @FocusState private var actionFocus: Bool
    @State private var inspection: Version.Inspection?
    private let backdrop: String?
    private let onListing: TVRoute.SubtitleUpdate
    @State private var updated: (target: SubtitleTarget, tracks: [Version.Subtitle])?

    init(film: CompanionFilm, file: Version, season: Int, episode: Int?,
         backdrop: String?, onListing: @escaping TVRoute.SubtitleUpdate) {
        self.backdrop = backdrop
        self.film = film
        self.onListing = onListing
        model = TVFileInspection(film: film, file: file, season: season, episode: episode)
        episodeLabel = film.isTV ? episode.map { String(format: "S%02dE%02d", season, $0) } : nil
    }

    private var file: Version { model.file }
    private var details: Version.StreamDetails? { model.details(inspection) }
    private var captions: [Version.Subtitle]? {
        if let updated, updated.target == model.target { return updated.tracks }
        return file.subtitles
    }

    var body: some View {
        if session.can("我的媒体库") {
            HStack(alignment: .top, spacing: 58) {
                identity.frame(width: 625)
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        TVHeading(title: "版本与文件")
                        action
                    }
                    TVPagedScrollView(label: "滚动查看文件信息", inset: 8) {
                        VStack(alignment: .leading, spacing: 16) {
                            video
                            audio
                            subtitles
                        }
                    }
                    .accessibilityIdentifier("inspector.streams")
                    .focusSection()
                }
            }
            .padding(.top, 36)
            .onAppear { actionFocus = true }
            .task(id: model.probe) {
                guard let probe = model.probe, inspection?.key != probe.key else { return }
                let result = try? await session.api.streamDetails(probe)
                guard !Task.isCancelled, session.can("我的媒体库"), result?.key == probe.key else { return }
                inspection = result
            }
        } else {
            TVMessage(text: "当前账号无法查看片库文件", action: "返回") { dismiss() }
        }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 22) {
            // Some older libraries only identify the audio format at file level.
            let fileOnly = model.audio.sections.isEmpty && model.formats.hasSound
            TVCover(title: film.title, path: film.art ?? film.image,
                    note: filmLine(film.released, episodeLabel), formats: fileOnly ? model.formats : nil,
                    height: 425, film: film)
            let description = filmLine(file.cut?.label, file.sourceLabel, file.containerLabel, file.size)
            if !description.isEmpty { Text(description).font(.system(size: 31, weight: .medium)) }
            Text(file.file?.filmText ?? "未提供文件名")
                .font(.system(size: 27)).foregroundStyle(Cinema.quiet)
                .lineLimit(4).truncationMode(.middle).accessibilityIdentifier("inspector.filename")
            if let note = file.inference_note?.filmText {
                Text("推断信息 · " + note).font(.system(size: 24)).foregroundStyle(Cinema.quiet)
            }
            if session.can("媒体整理"), let original = file.original_file?.filmText, original != file.file {
                Text("整理前文件名").font(Cinema.heading(29))
                Text(original).font(.system(size: 24)).lineLimit(3).truncationMode(.middle).foregroundStyle(Cinema.quiet)
            }
        }
    }

    @ViewBuilder private var action: some View {
        if session.subtitleManagement, let target = model.target {
            Button("管理字幕", systemImage: "captions.bubble") {
                nav.push(.subtitles(target, film.title, file.file?.filmText ?? file.editionSummary,
                                    backdrop: backdrop, { [updated = $updated, onListing] target, listing in
                    updated.wrappedValue = (target, listing.tracks.map(\.track))
                    onListing(target, listing)
                }))
            }
            .buttonStyle(TVButton()).fixedSize().focused($actionFocus)
            .accessibilityIdentifier("inspector.subtitles")
        } else {
            Button("返回作品", systemImage: "chevron.left") { dismiss() }
                .buttonStyle(TVButton()).fixedSize().focused($actionFocus)
        }
    }

    private var video: some View {
        let picture = file.videoFormats
        let fields = file.videoFields(details)
        return TVStreamRow(identifier: "inspector.video", preference: "video", fields: fields) {
            Text("视频")
            Spacer()
            if let codec = file.codec?.filmText { Text(codec).foregroundStyle(Cinema.quiet) }
            if picture.hasPicture { FilmListFormats(formats: picture, detail: true) }
            else if fields.isEmpty && file.codec?.filmText == nil { Text("暂无信息").foregroundStyle(Cinema.quiet) }
        }
    }

    @ViewBuilder private var audio: some View {
        let groups = model.audio
        let legacy = model.legacyTracks
        if !groups.sections.isEmpty {
            heading("音轨", groups.summary)
            ForEach(groups.sections) { section in
                if let title = section.title { heading(title, "\(section.rows.count) 条", small: true) }
                ForEach(section.rows) { row in
                    audioRow(row, single: section.title == nil)
                }
            }
        } else if !legacy.isEmpty {
            heading("音轨", "\(legacy.count) 条")
            ForEach(Array(legacy.enumerated()), id: \.offset) { index, title in
                TVStreamRow(identifier: "inspector.legacy.\(index)") {
                    Text(title)
                    Spacer()
                }
            }
        } else {
            heading("音轨", model.formats.audio?.label ?? "暂无信息")
        }
    }

    private func audioRow(_ row: FilmAudioGroups.Row, single: Bool) -> some View {
        let track = row.track
        return TVStreamRow(identifier: "inspector.audio.\(track.id)", preference: row.disclosureKey,
                           fields: row.fields(details), original: row.originalTitle) {
            if single { Text(row.name) }
            if let mark = track.mark, let metrics = FilmMarkMetrics.shared?.formats[mark.rawValue] {
                FilmMarkArtwork(asset: "format-" + mark.rawValue, label: mark.label, metrics: metrics, scale: 23)
            } else if !track.formatLabel.isEmpty {
                FilmCodecMark(codec: track.formatLabel, scale: 23)
            } else {
                Text(row.title).lineLimit(2)
            }
            if let mix = row.mix { Text(mix).foregroundStyle(Cinema.quiet) }
            Spacer(minLength: 8)
            if track.lossless == true, let metrics = FilmMarkMetrics.shared?.lossless {
                FilmMarkArtwork(asset: "audio-lossless", label: "无损音频", metrics: metrics, scale: 24)
            }
            Text(track.channelText).monospacedDigit().frame(width: 125, alignment: .trailing)
        }
    }

    @ViewBuilder private var subtitles: some View {
        if let tracks = captions, !tracks.isEmpty {
            let groups = FilmSubtitleGroups(tracks)
            heading("字幕", "\(tracks.count) 条")
            let ordered = (groups.main + groups.other + groups.comments).flatMap(\.tracks)
            ForEach(Array(ordered.enumerated()), id: \.offset) { index, track in
                TVStreamRow(identifier: "inspector.caption.\(index)", preference: "subtitle.\(index)",
                            original: track.file?.filmText) {
                    Text(filmLine(track.name, track.isCommentary ? "评论" : nil))
                    Spacer()
                    Text(filmLine(track.summary, track.source.map(SubtitleCandidate.providerName),
                                  track.external && track.indexed == false ? "等待媒体库更新" : nil))
                        .foregroundStyle(Cinema.quiet)
                }
            }
        } else {
            heading("字幕", captions == nil ? "暂无信息" : "未发现字幕")
        }
    }

    private func heading(_ title: String, _ note: String, small: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            Text(title).font(Cinema.heading(small ? 30 : 38))
            Text(note).font(.system(size: 25)).foregroundStyle(Cinema.quiet)
        }
        .padding(.top, small ? 0 : 8)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

private struct TVStreamRow<Label: View>: View {
    let identifier: String
    let fields: [FilmHoldings.Version.StreamField]
    let original: String?
    let label: Label
    @AppStorage private var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(identifier: String, preference: String? = nil, fields: [FilmHoldings.Version.StreamField] = [],
         original: String? = nil, @ViewBuilder label: () -> Label) {
        self.identifier = identifier
        self.fields = fields
        self.original = original
        self.label = label()
        _expanded = AppStorage(wrappedValue: false, "row9.streams." + (preference ?? identifier))
    }

    private var expandable: Bool { !fields.isEmpty || original != nil }
    private var header: some View {
        HStack(spacing: 20) {
            label
            Image(systemName: "chevron.down").font(.system(size: 22, weight: .semibold))
                .frame(width: 28).foregroundStyle(expanded ? Cinema.accent : Cinema.quiet)
                .rotationEffect(.degrees(expanded ? 180 : 0)).opacity(expandable ? 1 : 0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 28).padding(.vertical, 23)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if expandable {
                Button {
                    withAnimation(CinemaDisclosure.motion(reduceMotion: reduced)) { expanded.toggle() }
                } label: { header }
                .buttonStyle(TVButton(tile: true, zoom: false, restingFill: .clear))
                .tvPageButton()
                .accessibilityIdentifier(identifier)
                .accessibilityValue(expanded ? "已展开" : "已收起")
                VStack(alignment: .leading, spacing: 14) {
                    if !fields.isEmpty { TVStreamFields(fields: fields) }
                    if let original { Text(original).font(.system(size: 25)).foregroundStyle(Cinema.quiet) }
                }
                .padding(22)
                .cinemaReveal(expanded)
            } else {
                header.font(.system(size: 28, weight: .medium))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(identifier)
            }
        }
    }
}

private struct TVStreamFields: View {
    let fields: [FilmHoldings.Version.StreamField]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
                  alignment: .leading, spacing: 20) {
            ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                VStack(alignment: .leading, spacing: 6) {
                    Text(field.label).foregroundStyle(Cinema.quiet).font(.system(size: 23))
                    Text([field.value, field.unit].compactMap { $0 }.joined(separator: " "))
                        .font(.system(size: 28, weight: .medium)).monospacedDigit()
                }.accessibilityElement(children: .combine)
            }
        }
    }
}
