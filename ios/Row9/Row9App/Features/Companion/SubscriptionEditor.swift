import SwiftUI

struct SubscriptionEditor: View {
    let session: CompanionSession
    @Bindable var request: SubscriptionRequest
    let wide: Bool
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    private var film: CompanionFilm { request.film }
    private var season: Int { request.season }
    private var draft: SubscriptionDraft? { request.draft }
    @State private var saving = false
    @State private var cancelling = false
    @State private var more = false
    @State private var detent: PresentationDetent = .large

    private var showsRelease: Bool {
        session.movieReleases && !film.isTV && film.mediaID != nil && draft?.entry == nil && !cancelling
    }
    private var height: CGFloat {
        baseHeight + (draft?.settings.options.selection != nil && draft?.readOnly == false ? 76 : 0)
    }
    private var baseHeight: CGFloat {
        let edit: CGFloat = draft?.entry == nil ? 0 : 50
        if !film.isTV {
            let hasUpgrade = draft == nil || draft?.settings.movieOwned == true || draft?.entry?.upgrade == true
            return (hasUpgrade ? 388 : 316) + edit + (showsRelease ? 42 : 0)
        }
        guard let draft else { return 610 }
        if draft.rows.count == 1 { return 380 + edit }
        if draft.entry != nil { return 472 + edit }
        let count = draft.rows.count > 6 ? 2 : draft.rows.count
        return 365 + CGFloat(count) * 49 + (draft.settings.entries.contains { $0.number == season } ? 44 : 0)
    }
    private var compactHeight: PresentationDetent { .height(height) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showsRelease {
                MovieReleaseHint(session: session, film: film)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 10)
            }
            Divider()
            if let binding = Binding($request.draft) {
                contents(binding)
            } else if let error = request.error {
                VStack(spacing: 8) {
                    Text(error).font(.subheadline).multilineTextAlignment(.center)
                    Button("重试") { request.load(session.api) }.frame(minHeight: 44)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CinemaLoading("正在读取订阅设置").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 21)
        .padding(.top, wide ? 14 : 24)
        .padding(.bottom, 10)
        .frame(idealWidth: wide ? 398 : nil, maxWidth: wide ? 398 : .infinity,
               idealHeight: wide ? (more ? 660 : height) : nil, maxHeight: wide ? (more ? 660 : height) : .infinity)
        .foregroundStyle(Cinema.ink).tint(Cinema.accent)
        .background(Cinema.surface.ignoresSafeArea())
        .presentationBackground(Cinema.surface)
        .presentationCompactAdaptation(.sheet)
        .presentationDetents([compactHeight, .large, detent], selection: $detent)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(saving)
        .onAppear { if !typeSize.isAccessibilitySize { detent = compactHeight } }
        .onChange(of: compactHeight) { old, new in
            if detent == old { detent = new }
        }
        .onChange(of: more) { detent = more || typeSize.isAccessibilitySize ? .large : compactHeight }
        .onAppear { request.load(session.api) }
    }

    private var header: some View {
        HStack(spacing: 14) {
            HomeAuthenticatedRemoteImage(path: film.image, baseURL: session.api.baseURL, api: session.api)
                .frame(width: 48, height: 70).clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(film.kind + "订阅").foregroundStyle(Cinema.accent)
                    if let year = film.released {
                        Rectangle().fill(Cinema.accent).frame(width: 18, height: 1)
                        Text(year).foregroundStyle(Cinema.quiet)
                    }
                }.font(.caption.weight(.medium))
                Text(film.title).font(Cinema.heading(26)).lineLimit(2).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.subheadline.bold())
                    .frame(width: 34, height: 34).background(Cinema.wash, in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("关闭订阅设置").disabled(saving)
        }.padding(.bottom, 14)
    }

    private func contents(_ binding: Binding<SubscriptionDraft>) -> some View {
        let value = binding.wrappedValue
        let editing = value.entry != nil
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if cancelling {
                        Text(film.isTV ? "取消第 \(season) 季的订阅？" : "取消这部电影的订阅？")
                            .font(.headline).padding(.vertical, 24)
                    } else {
                        if film.isTV, value.settings.entries.contains(where: { $0.number == season }),
                           value.rows.count > 1 {
                            Button(editing ? "订阅其他季" : "返回第 \(season) 季订阅") {
                                request.draft = SubscriptionDraft(value.settings, isTV: true, season: season, adding: editing)
                                more = false
                                request.error = nil
                            }.font(.subheadline.weight(.medium)).foregroundStyle(Cinema.accent)
                                .frame(minHeight: 44)
                            Divider()
                        }
                        if value.readOnly {
                            Text(value.entry?.busy == true ? "订阅正在执行，请稍后再试。" : "这条订阅使用专用规则，请在原入口修改。")
                                .font(.subheadline).foregroundStyle(Cinema.quiet).padding(.vertical, 20)
                        } else {
                            SubscriptionFields(draft: binding, more: $more)
                                .id(value.entry?.id)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollDismissesKeyboard(.interactively)
            if let error = request.error {
                Text(error).font(.footnote).foregroundStyle(Cinema.accent)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            if !value.readOnly || cancelling {
                Button {
                    submit(value)
                } label: {
                    HStack(spacing: 8) {
                        if !cancelling { Image(systemName: "bell") }
                        Text(saving ? "提交中…" : cancelling ? "确认取消订阅" :
                                editing || (film.isTV && !value.rows.contains(where: \.selected)) ? "保存修改" : "确认订阅")
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(Cinema.surface)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(cancelling ? Color.red : Cinema.ink, in: Capsule())
                }
                .buttonStyle(.plain).accessibilityIdentifier("subscription.confirm")
                .opacity(cancelling || value.canSave ? 1 : 0.45)
                .disabled(!cancelling && !value.canSave).padding(.top, 10)
            }
            if editing && value.entry?.busy != true {
                Button(cancelling ? "保留订阅" : "取消订阅") {
                    cancelling.toggle()
                    request.error = nil
                }.font(.subheadline).foregroundStyle(cancelling ? Cinema.ink : Color.red).frame(minHeight: 44)
            }
        }.disabled(saving)
    }

    private func submit(_ value: SubscriptionDraft) {
        guard !saving, cancelling || value.canSave else { return }
        saving = true
        request.error = nil
        let body = value.payload(cancel: cancelling)
        Task {
            defer { saving = false }
            do {
                let response: CompanionReply = try await session.api.companion(request.endpoint, body: body)
                guard response.saved == true else {
                    request.error = "未能确认保存结果，请重新打开核对。"
                    return
                }
                saved()
            } catch { request.error = error.localizedDescription }
        }
    }
}

private struct SubscriptionPriority: View {
    let options: SubscriptionSelection.Options
    @Binding var selection: SubscriptionSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("资源选择策略").font(.subheadline.weight(.semibold))
            Picker("资源选择策略", selection: Binding(
                get: { selection?.mode ?? options.order },
                set: { selection = options.choice($0) }
            )) {
                ForEach(SubscriptionSelection.Mode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }.padding(.bottom, 16)
    }
}

struct SubscriptionFields: View {
    @Binding var draft: SubscriptionDraft
    @Binding var more: Bool
    @State private var showAll = false
    @State private var expanded: Int?

    private var options: SubscriptionSettings.Options { draft.settings.options }
    private var qualities: [String] {
        let standard = ["4k", "1080p", "720p"].filter { options.quality.contains($0) }
        let chosen = draft.rules.quality
        return [""] + standard + (chosen.isEmpty || standard.contains(chosen) ? [] : [chosen])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if draft.isTV { seasonList }
            Text("分辨率").font(.subheadline.weight(.semibold)).padding(.top, 15)
            Picker("分辨率", selection: $draft.rules.quality) {
                ForEach(qualities, id: \.self) { item in
                    Text(item.isEmpty ? "不限" : item.replacingOccurrences(of: "k", with: "K")).tag(item)
                }
            }
            .pickerStyle(.segmented).padding(.top, 9).padding(.bottom, 16)
            if let options = options.selection {
                SubscriptionPriority(options: options, selection: $draft.rules.selection)
            }
            Divider()
            if !draft.isTV, draft.settings.movieOwned == true || draft.entry?.upgrade == true {
                Toggle(isOn: $draft.movieUpgrade) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("洗版").font(.subheadline.weight(.semibold))
                        Text("继续寻找画质更好的版本").font(.caption).foregroundStyle(Cinema.quiet)
                    }
                }.tint(Cinema.vermilion).frame(minHeight: 72)
                Divider()
            }
            CinemaDisclosureButton(expanded: $more, title: "更多条件", alignment: .trailing, iconOnly: true)
                .overlay(alignment: .leading) {
                    Text("更多条件").font(.subheadline.weight(.semibold))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }.frame(minHeight: 50)
            additional.cinemaReveal(more).disabled(!more)
        }
    }

    @ViewBuilder private var seasonList: some View {
        if draft.rows.count == 1 || draft.entry != nil {
            ForEach($draft.rows) { $row in
                if row.selected {
                    if draft.entry != nil { Text("第 \(row.id) 季").font(.headline).padding(.top, 12) }
                    SeasonOptions(row: $row)
                    Divider()
                } else if draft.rows.count == 1 {
                    Text(row.status).font(.subheadline).foregroundStyle(Cinema.quiet).padding(.vertical, 12)
                }
            }
        } else {
            HStack {
                Text("订阅季").font(.subheadline.weight(.semibold))
                Spacer()
                if draft.rows.contains(where: { $0.selectable && $0.owned != nil && !$0.complete }) {
                    Button("只选未收齐") {
                        draft.selectMissing()
                        expanded = nil
                    }.font(.footnote.weight(.medium)).foregroundStyle(Cinema.accent)
                        .frame(minHeight: 44).accessibilityIdentifier("subscription.missing")
                }
            }.frame(minHeight: 44)
            if draft.rows.count > 6 {
                let anchor = draft.currentSeason
                ForEach($draft.rows) { $row in
                    if row.id == anchor { SeasonOptionRow(row: $row, expanded: $expanded) }
                }
                let count = draft.rows.filter { $0.id != anchor && $0.selected }.count
                CinemaDisclosureButton(expanded: $showAll, title: showAll ? "收起其他季" :
                    (count > 0 ? "其他季已选 \(count) 季" : "显示全部 \(draft.rows.count) 季"))
                VStack(spacing: 0) {
                    ForEach($draft.rows) { $row in
                        if row.id != anchor { SeasonOptionRow(row: $row, expanded: $expanded) }
                    }
                }.cinemaReveal(showAll).disabled(!showAll)
            } else {
                ForEach($draft.rows) { $row in
                    SeasonOptionRow(row: $row, expanded: $expanded)
                }
            }
        }
    }

    private var additional: some View {
        VStack(spacing: 0) {
            if draft.isTV {
                Divider()
                Toggle("自动订阅新季", isOn: $draft.future).tint(Cinema.vermilion).frame(minHeight: 48)
            }
            multi("片源", options.source, $draft.rules.source)
            multi("音轨", options.audio, $draft.rules.audio)
            multi("订阅站点", options.rss, $draft.rules.rss)
            multi("搜索站点", options.search, $draft.rules.search)
            field("限定发布组", $draft.rules.team)
            field("关键词", $draft.rules.word)
        }.font(.subheadline)
    }

    private func multi(_ title: String, _ choices: [String], _ selection: Binding<[String]>) -> some View {
        let names = ["WEB": "WEB-DL / WEBRip", "BLURAY": "Blu-ray", "REMUX": "Remux", "Atmos": "Dolby Atmos"]
        let all = title.hasSuffix("站点") ? "全部站点" : "不限"
        let current = selection.wrappedValue
        let preferAtmos = title == "音轨" && (draft.entry?.fourKAtmos ?? options.fourKAtmos) == true
            && ["", "4k"].contains(draft.rules.quality) && (current.isEmpty || current == ["Atmos"])
        let summary = current.isEmpty ? all : current.map { names[$0] ?? $0 }.joined(separator: "、")
        return VStack(spacing: 0) {
            Divider()
            Menu {
                Button(all) { selection.wrappedValue = [] }
                ForEach(choices, id: \.self) { choice in
                    Toggle(names[choice] ?? choice, isOn: Binding(
                        get: { selection.wrappedValue.contains(choice) },
                        set: { on in
                            selection.wrappedValue.removeAll { $0 == choice }
                            if on { selection.wrappedValue.append(choice) }
                        }
                    ))
                }
            } label: {
                HStack {
                    Text(title).foregroundStyle(Cinema.ink)
                    Spacer()
                    Text(preferAtmos ? "Atmos 优先，备选 DD+ 5.1" : summary)
                        .multilineTextAlignment(.trailing).foregroundStyle(Cinema.quiet)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }.frame(minHeight: 46).contentShape(Rectangle())
            }.disabled(choices.isEmpty)
        }
    }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text(title).fixedSize(horizontal: true, vertical: false)
                TextField("不限", text: value).multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(title)
                    .onChange(of: value.wrappedValue) { _, text in
                        if text.count > 40 { value.wrappedValue = String(text.prefix(40)) }
                    }
            }.frame(minHeight: 46)
        }
    }
}

private struct SeasonOptionRow: View {
    @Binding var row: SeasonSelection
    @Binding var expanded: Int?

    var body: some View {
        let open = expanded == row.id && row.selected
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    row.selected.toggle()
                    if !row.selected && open { expanded = nil }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: row.subscribed ? "minus.circle" : row.selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(row.selected ? Cinema.vermilion : Cinema.quiet)
                        Text("第 \(row.id) 季").font(.subheadline.weight(.medium))
                        Text(row.status).font(.caption.monospacedDigit()).foregroundStyle(Cinema.quiet)
                    }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!row.selectable)
                .accessibilityAddTraits(row.selected ? .isSelected : [])
                .accessibilityIdentifier("subscription.season.\(row.id)")
                if row.selected {
                    CinemaDisclosureButton(expanded: Binding(
                        get: { open }, set: { expanded = $0 ? row.id : nil }
                    ), title: row.mode.isEmpty ? "设置起始集" : row.mode, alignment: .trailing, iconOnly: row.mode.isEmpty)
                    .fixedSize(horizontal: !row.mode.isEmpty, vertical: false)
                    .frame(width: row.mode.isEmpty ? 44 : nil, alignment: .trailing)
                    .accessibilityLabel("第 \(row.id) 季，\(row.mode.isEmpty ? "设置起始集" : row.mode)")
                }
            }
            SeasonOptions(row: $row).padding(.horizontal, 12)
                .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 13))
                .padding(.bottom, 9).cinemaReveal(open).disabled(!open)
            Divider()
        }
    }
}

private struct SeasonOptions: View {
    @Binding var row: SeasonSelection
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            HStack {
                Text("起始集")
                Spacer(minLength: 6)
                Picker("起始集", selection: $row.start) {
                    ForEach(1..<(max(1, row.total) + 1), id: \.self) { n in Text("第 \(n) 集").tag(n) }
                }.labelsHidden().accessibilityLabel("第 \(row.id) 季起始集")
            }
            if row.hasFiles || (row.owned == nil && row.manualUpgrade == true) {
                Toggle("洗版", isOn: Binding(get: { row.upgrade }, set: { row.manualUpgrade = $0 }))
                    .fixedSize().tint(Cinema.vermilion).accessibilityLabel("第 \(row.id) 季洗版")
                    .padding(.leading, typeSize.isAccessibilitySize ? 0 : 10)
            }
        }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
    }
}
