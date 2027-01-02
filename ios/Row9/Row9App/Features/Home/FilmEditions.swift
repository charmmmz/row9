import SwiftUI

extension CompanionFilm {
    var listFormats: FilmFormats? {
        guard local == true, !isTV || spec_episode != nil else { return nil }
        let formats = FilmFormats(
            resolution: resolution, effect: effect, enhanced: enhanced, sound: sound, carrier: carrier,
            bestAudio: best_audio, defaultAudio: default_audio, episode: isTV ? spec_episode : nil)
        return formats.isEmpty ? nil : formats
    }
}

extension FilmHoldings {
    func listFormats(tv: Bool) -> FilmFormats? {
        guard local else { return nil }
        if tv {
            guard complete else { return nil }
            for number in episodes.keys.compactMap(Int.init).sorted() {
                for version in episodes[String(number)] ?? [] {
                    let formats = version.formats(episode: number, forList: true)
                    if !formats.isEmpty { return formats }
                }
            }
            return nil
        }
        return versions.lazy.map { $0.formats(forList: true) }.first { !$0.isEmpty }
    }
}

extension FilmHoldings.Version {
    func formats(episode: Int? = nil, forList: Bool = false) -> FilmFormats {
        let omitAudio = inferred?.contains("audio") == true
        var result = FilmFormats(resolution: resolution, effect: effect?.filmText ?? range, enhanced: enhanced,
                                 sound: omitAudio ? nil : sound, carrier: omitAudio ? nil : carrier,
                                 bestAudio: omitAudio ? nil : best_audio, defaultAudio: omitAudio ? nil : default_audio,
                                 episode: episode)
        if let tracks = audio_tracks, !tracks.isEmpty {
            let track = omitAudio ? nil : FilmAudioGroups(self).primary
            result.setAudio(track?.mark, fallback: forList ? nil : track?.formatLabel,
                            channels: forList ? nil : track?.channelText.filmText)
        }
        return result
    }

    var marks: [FilmFormat] { formats().marks }

    func movieDescription(multiple: Bool) -> String {
        filmLine(multiple ? resolution : nil, sourceLabel)
    }
}

#if os(iOS)
// A single logo within the technical video or audio rows.
struct FilmFormatMark: View {
    let mark: FilmFormat
    let scale: CGFloat

    var body: some View {
        if let frame = FilmMarkMetrics.shared?.formats[mark.rawValue] {
            FilmMarkArtwork(asset: "format-" + mark.rawValue, label: mark.label, metrics: frame, scale: scale)
                .frame(height: scale * max(1.8, frame.height ?? 1))
        } else {
            Text(mark.label).font(.footnote)
        }
    }
}

struct FilmEditions: View {
    let holdings: FilmHoldings
    var episode: Int?
    var selection: Binding<Int>?
    var filters: ShelfFilters?
    private var subtitleFilters: ShelfFilters? { filters?.chinese == .all ? nil : filters }
    var open: ((Int) -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    private var versions: [FilmHoldings.Version] { holdings.files(episode: episode) }
    private var movieFiles: Bool { episode == nil && (selection != nil || filters != nil) }
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if movieFiles {
                ForEach(versions.enumerated().map { MovieRow(index: $0.offset, file: $0.element) }) { row in
                    if versions.count == 1 && selection != nil {
                        movieLabel(row, multiple: false)
                    } else {
                        movieButton(row)
                    }
                }
            } else if let selection, versions.indices.contains(selection.wrappedValue) {
                edition(selection.wrappedValue)
            } else {
                if !versions.isEmpty { edition(0) }
                if versions.count >= 2 { edition(1) }
            }
            if !movieFiles, selection == nil, versions.count > 2 {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(2..<versions.count, id: \.self) { number in
                        edition(number)
                    }
                }
                .cinemaReveal(expanded)
            }
            if !holdings.complete && episode == nil {
                Text("未能获取完整版本信息").font(.caption).foregroundStyle(Cinema.quiet).padding(.top, 13)
            }
            if !movieFiles, selection == nil, versions.count > 2 {
                CinemaDisclosureButton(
                    expanded: $expanded,
                    title: expanded ? "收起 \(versions.count) 个版本" : "全部 \(versions.count) 个版本"
                )
                .accessibilityIdentifier("detail.moreEditions")
            }
        }
    }

    private struct MovieRow: Identifiable {
        let index: Int
        let file: FilmHoldings.Version
        var id: String {
            "\(file.item_id ?? ""):\(file.file_key?.filmText ?? file.file?.filmText ?? String(index))"
        }
    }

    private func movieButton(_ row: MovieRow) -> some View {
        let selected = selection?.wrappedValue == row.index
        return Button {
            if let selection { selection.wrappedValue = row.index } else { open?(row.index) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "smallcircle.filled.circle" : "circle")
                    .font(.subheadline)
                    .foregroundStyle(selected ? Cinema.accent : Cinema.quiet)
                    .accessibilityHidden(true)
                movieLabel(row, multiple: true)
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .frame(minHeight: 44)
            .background(selected ? Cinema.accent.opacity(0.085) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("detail.version.\(row.index)")
    }

    private func movieLabel(_ row: MovieRow, multiple: Bool) -> some View {
        let file = row.file
        let title = file.cut?.label.filmText ?? file.cut?.name.filmText ?? (multiple ? "版本 \(row.index + 1)" : "电影文件")
        let description = file.movieDescription(multiple: multiple)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                let name = Text(title).font(.subheadline.weight(.semibold))
                let original = Group {
                    if let other = file.cut?.name.filmText, other != title {
                        Text(other).font(.system(.footnote, design: .serif).italic()).foregroundStyle(Cinema.quiet)
                    }
                }
                let details = Group {
                    if !description.isEmpty { Text(description).font(.caption).foregroundStyle(Cinema.quiet) }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        name
                        original
                        Spacer(minLength: 18)
                        details
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) { name; original }
                            VStack(alignment: .leading, spacing: 3) { name; original }
                        }
                        details
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if let filters = subtitleFilters {
                    Text(subtitleStatus(file)).font(.caption)
                        .foregroundStyle(filters.matches(file) ? Cinema.accent : Cinema.quiet)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let size = file.size?.filmText {
                Text(size).font(.footnote.monospacedDigit()).fixedSize()
            }
        }
        .foregroundStyle(Cinema.ink).multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func edition(_ index: Int) -> some View {
        if selection == nil, index > 0 { Divider().padding(.vertical, 13) }
        if let open {
            Button { open(index) } label: {
                HStack {
                    editionBody(index)
                    Image(systemName: "chevron.right").font(.caption.bold())
                        .foregroundStyle(Cinema.quiet).accessibilityHidden(true)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail.edition.\(index)")
            .accessibilityHint("查看这个版本的文件和音轨")
        } else {
            editionBody(index)
        }
    }

    private func editionBody(_ index: Int) -> some View {
        let version = versions[index]
        let formats = version.formats()
        // Selected editions show the full video summary immediately below in FileStreams.
        let note = selection == nil ? version.editionSummary : filmLine(version.sourceLabel, version.size)
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    provider(index).fixedSize()
                    Spacer(minLength: 12)
                    if !note.isEmpty { Text(note).fixedSize() }
                }
                VStack(alignment: .leading, spacing: 5) {
                    provider(index)
                    if !note.isEmpty { Text(note) }
                }
            }.font(.footnote).foregroundStyle(Cinema.quiet)
            if !formats.isEmpty {
                FilmListFormats(formats: formats, detail: true)
            }
            if let filters = subtitleFilters {
                Text(filmLine(subtitleStatus(version), version.file))
                    .font(.footnote)
                    .foregroundStyle(filters.matches(version) ? Cinema.accent : Cinema.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: selection != nil && versions.count > 1 ? .contain : .combine)
    }

    private func subtitleStatus(_ file: FilmHoldings.Version) -> String {
        switch file.chinese {
        case true: "有中文字幕"
        case false: "无中文字幕"
        default: "中文字幕未知"
        }
    }

    @ViewBuilder private func provider(_ index: Int) -> some View {
        if let selection, versions.count > 1 {
            Menu {
                Picker("选择版本", selection: selection) {
                    ForEach(versions.indices, id: \.self) { i in
                        let v = versions[i]
                        Text(filmLine("版本 \(i + 1)", v.spec, v.editionSummary,
                                      subtitleFilters == nil ? nil : subtitleStatus(v),
                                      subtitleFilters == nil ? nil : v.file)).tag(i)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    providerLabel(index)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.bold()).foregroundStyle(Cinema.accent)
                }
                .frame(minHeight: 44)
            }
            .accessibilityHint("切换馆藏版本")
        } else {
            providerLabel(index)
        }
    }

    private func providerLabel(_ index: Int) -> some View {
        let server = holdings.server?.lowercased()
        return HStack(spacing: 6) {
            if server == "jellyfin" || server == "emby" {
                MediaServerBrandLabel(mediaServer: server)
            } else {
                Text(holdings.server?.nilIfEmpty ?? "媒体库")
            }
            if versions.count > 1 { Text("·  版本 \(index + 1)") }
        }.foregroundStyle(Cinema.mark).font(.subheadline.weight(.semibold))
    }
}
#endif
