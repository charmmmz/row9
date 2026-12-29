import SwiftUI

extension SubtitleCandidate {
    var tvLanguage: String {
        switch language {
        case "简": "简体中文"
        case "繁": "繁体中文"
        case "简 繁": "简繁中文"
        case "英 简 繁 双语": "中英双语"
        default: language.filmText ?? "语言未知"
        }
    }

    var tvFormat: String { filmLine(language == "英 简 繁 双语" ? "简繁" : nil, format) }

    // The video rate is already shown with the selected video. Keep the complete
    // comparison in the accessibility label and on the confirmation page.
    var tvSubtitleRate: String {
        if rate_mismatch == true { return filmLine(matchLabel, rate) }
        if video_rate?.filmText == nil || rate.filmText == nil {
            return filmLine(matched ? matchLabel : nil, "帧率待核对", rate)
        }
        return filmLine(matchLabel, rate)
    }
}

struct TVSubtitleSearch: View {
    let store: SubtitleStore
    let title: String
    let file: String
    let focus: FocusState<String?>.Binding
    let back: () -> Void
    let search: () -> Void
    let preview: (SubtitleCandidate) -> Void
    @State private var selectedID: String?
    @FocusState private var controlsFocused: Bool

    var body: some View {
        let results = store.visibleResults
        let current = results.first { $0.id == focus.wrappedValue }
            ?? results.first { $0.id == selectedID } ?? results.first
        let entry = current?.id ?? (!store.results.isEmpty && store.error == nil ? "clear" : nil)
        VStack(alignment: .leading, spacing: 42) {
            controls(count: results.count)
                .focused($controlsFocused)
                .onMoveCommand { direction in
                    // The rightmost filters can have no focusable item directly below.
                    guard direction == .down, store.busy == nil, let entry,
                          focus.wrappedValue != "clear",
                          !results.contains(where: { $0.id == focus.wrappedValue }) else { return }
                    focus.wrappedValue = entry
                }
            HStack(alignment: .top, spacing: 74) {
                catalog(results, selected: current?.id).frame(width: 768)
                TVSubtitleComparison(title: title, episode: store.target.episodeLabel,
                                     file: file, candidate: current)
            }.focusSection()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvVerticalMove { direction in
            guard store.busy == nil else { return nil }
            if direction == .down, controlsFocused, let entry {
                return { focus.wrappedValue = entry }
            } else if direction == .up, let first = results.first, focus.wrappedValue == first.id {
                return { focus.wrappedValue = "language" }
            }
            return nil
        }
        .onChange(of: focus.wrappedValue, initial: true) { _, id in
            if let id, results.contains(where: { $0.id == id }) { selectedID = id }
        }
    }

    private func controls(count: Int) -> some View {
        HStack(spacing: 18) {
            Button("返回", systemImage: "chevron.left", action: back)
                .labelStyle(.iconOnly).buttonStyle(TVButton(zoom: false))
                .accessibilityIdentifier("subtitle.back")
            Text("搜索字幕").font(Cinema.heading(49)).padding(.leading, 6).accessibilityAddTraits(.isHeader)
            if count > 0 || (store.busy == nil && store.error == nil) {
                let total = store.results.count
                Text(count == total ? "\(count) 条" : "\(count) / \(total) 条")
                    .font(.system(size: 27, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Cinema.quiet).padding(.leading, 4)
                    .accessibilityIdentifier("subtitle.count")
            }
            Spacer(minLength: 20)
            filters.disabled(store.busy != nil)
            Button(action: search) {
                if store.busy == .search {
                    CinemaLoading("正在搜索字幕", iconOnly: true,
                                  tint: focus.wrappedValue == "retry" ? Cinema.paper : Cinema.accent)
                } else {
                    Label("重新搜索", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
            }
            .buttonStyle(TVButton(zoom: false))
            .focused(focus, equals: "retry")
            .accessibilityIdentifier("subtitle.retry")
        }
        .focusSection()
    }

    @ViewBuilder private var filters: some View {
        Menu {
            ForEach(SubtitleLanguage.allCases, id: \.self) { language in
                Button(language.label) { store.language = language }
            }
        } label: { Text(store.language.label) }
        .buttonStyle(TVSubtitleFilter(active: store.language != .all))
        .focused(focus, equals: "language")
        .accessibilityIdentifier("subtitle.language")
        if store.sources.count > 1 {
            Menu {
                Button("全部来源") { store.sourceFilter = "" }
                ForEach(store.sources, id: \.self) { source in
                    Button(SubtitleCandidate.providerName(source)) { store.sourceFilter = source }
                }
            } label: {
                Text(store.sourceFilter.isEmpty ? "全部来源" : SubtitleCandidate.providerName(store.sourceFilter))
            }
            .buttonStyle(TVSubtitleFilter(active: !store.sourceFilter.isEmpty))
            .accessibilityIdentifier("subtitle.source")
        }
        if store.formats.count > 1 {
            Menu {
                Button("全部格式") { store.format = "" }
                ForEach(store.formats, id: \.self) { format in
                    Button(format) { store.format = format }
                }
            } label: { Text(store.format.filmText ?? "全部格式") }
            .buttonStyle(TVSubtitleFilter(active: !store.format.isEmpty))
            .accessibilityIdentifier("subtitle.format")
        }
    }

    private func catalog(_ results: [SubtitleCandidate], selected: String?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 13) {
                if let error = store.error, store.candidate == nil {
                    Text(error).foregroundStyle(Cinema.accent)
                }
                ForEach(store.searchWarnings, id: \.self) { warning in
                    Text(warning).foregroundStyle(Cinema.accent).font(.system(size: 25))
                }
                if results.isEmpty && store.busy == nil && (store.error == nil || store.candidate != nil) {
                    if store.results.isEmpty { Text("没有找到这份视频的字幕") }
                    else {
                        Text("没有符合条件的字幕").foregroundStyle(Cinema.quiet)
                        Button("清空筛选") {
                            store.resetFilters()
                            focus.wrappedValue = store.visibleResults.first?.id ?? "retry"
                        }.buttonStyle(TVButton()).focused(focus, equals: "clear")
                            .accessibilityIdentifier("subtitle.reset")
                    }
                }
                ForEach(results) { candidate in
                    let checking = store.candidate?.id == candidate.id
                    TVSubtitleRow(candidate: candidate, focused: focus.wrappedValue == candidate.id,
                                  selected: selected == candidate.id, busy: checking && store.busy == .preview,
                                  error: checking ? store.error : nil) {
                        preview(candidate)
                    }
                    .focused(focus, equals: candidate.id)
                    .accessibilityIdentifier("source." + candidate.sourceID)
                    .tvAlignRow(when: focus.wrappedValue == candidate.id)
                }
            }.padding(.vertical, 6)
        }.scrollIndicators(.hidden).focusSection()
    }
}

private struct TVSubtitleFilter: ButtonStyle {
    let active: Bool
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) {
            configuration.label.font(.system(size: 27, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 19, weight: .semibold)).opacity(0.75)
        }
        .foregroundStyle(focused ? Cinema.paper : active ? Cinema.accent : Cinema.ink)
        .padding(.horizontal, 23).frame(height: 68)
        .background(focused ? Cinema.ink : active ? Cinema.accent.opacity(0.18) : .black.opacity(0.54), in: .capsule)
        .background(.thinMaterial, in: .capsule)
        .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

private struct TVSubtitleRow: View {
    let candidate: SubtitleCandidate
    let focused: Bool
    let selected: Bool
    let busy: Bool
    let error: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 20) {
                    Image(systemName: candidate.rate_mismatch == true ? "exclamationmark.triangle" : "captions.bubble")
                        .font(.system(size: 34, weight: .medium)).frame(width: 48)
                        .foregroundStyle(focused ? Cinema.paper : candidate.rate_mismatch == true ? Cinema.accent : Cinema.quiet)
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 15) {
                            Text(candidate.tvLanguage).font(.system(size: 33, weight: .semibold))
                            Text(candidate.tvFormat).font(.system(size: 26, weight: .medium)).opacity(0.68)
                        }
                        Text(candidate.release.filmText ?? candidate.name).font(.system(size: 26))
                            .truncationMode(.middle).opacity(0.76)
                    }
                    Spacer(minLength: 0)
                    if busy {
                        CinemaLoading("正在核对字幕文件", iconOnly: true, tint: focused ? Cinema.paper : Cinema.accent)
                    } else {
                        Text(candidate.provider).font(.system(size: 26, weight: .medium)).layoutPriority(1)
                    }
                }.lineLimit(1).frame(height: 118)
                if let error { Text(error).font(.system(size: 25)).padding(.bottom, 20) }
            }
            .padding(.horizontal, 27)
            .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
            .background(focused ? Cinema.ink : .black.opacity(0.63), in: .rect(cornerRadius: 22))
            .background(selected ? Cinema.ink.opacity(0.35) : .clear, in: .rect(cornerRadius: 22))
        }
        .buttonStyle(TVMediaButton())
        .accessibilityLabel(filmLine(candidate.tvLanguage, candidate.tvFormat, candidate.provider,
                                     candidate.name, candidate.release, candidate.tvMatchText,
                                     busy ? "正在核对字幕文件" : error))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TVSubtitleComparison: View {
    let title: String
    let episode: String?
    let file: String
    let candidate: SubtitleCandidate?
    var videoRate: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 27) {
            Spacer(minLength: 0)
            TVSubtitleTitle(title: title, episode: episode)
            VStack(alignment: .leading, spacing: 26) {
                reference("视频", icon: "film", name: file, info: candidate?.video_rate?.filmText ?? videoRate, highlight: false)
                if let candidate {
                    Rectangle().fill(.white.opacity(0.17)).frame(height: 1)
                    reference("字幕", icon: "captions.bubble", name: candidate.name,
                              info: candidate.tvSubtitleRate, highlight: true)
                }
            }
            .padding(.horizontal, 30).padding(.vertical, 28)
            .background(.black.opacity(0.51), in: .rect(cornerRadius: 25))
        }
        .shadow(color: .black.opacity(0.56), radius: 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.bottom, 55)
    }

    private func reference(_ title: String, icon: String, name: String, info: String?, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 16) {
                Label(title, systemImage: icon).font(.system(size: 29, weight: .semibold)).fixedSize()
                Spacer()
                if let info {
                    Text(info).font(.system(size: 26, weight: .medium)).monospacedDigit()
                        .foregroundStyle(highlight ? Cinema.accent : Cinema.quiet)
                        .lineLimit(2).multilineTextAlignment(.trailing)
                }
            }
            // Allow breaks between release tags without changing the source filename.
            Text(name.replacingOccurrences(of: ".", with: ".\u{200B}"))
                .font(.system(size: 28, weight: .medium)).lineSpacing(5)
                .foregroundStyle(Cinema.ink.opacity(0.9)).lineLimit(5).minimumScaleFactor(0.78)
                .truncationMode(.middle)
                .accessibilityLabel(name)
                .accessibilityIdentifier(highlight ? "subtitle.candidate.name" : "subtitle.video.name")
        }
    }
}
