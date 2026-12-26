import SwiftUI

struct VersionComparison: View {
    let store: VersionStore
    let option: ReleaseOption
    let wide: Bool
    let movement: Namespace.ID
    @Binding var sheet: VersionSheet?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var detail: Bool { store.page == .score }
    private var choices: [ReleaseOption] { wide && !detail ? store.selected : [option] }
    private var mark: Color { Cinema.accent.opacity(0.095) }

    var body: some View {
        VStack(spacing: 0) {
            if !wide && !store.scoreFromList {
                HStack(spacing: 12) {
                    if store.selected.count > 1 {
                        Picker(
                            "候选版本",
                            selection: Binding(
                                get: { option.id },
                                set: { id in
                                    if let x = store.selected.first(where: { $0.id == id }) { store.pick(x) }
                                })
                        ) {
                            ForEach(store.selected) { x in Text(x.group).tag(x.id) }
                        }.pickerStyle(.segmented)
                    } else {
                        Text(option.group).font(.headline).lineLimit(1)
                        Spacer()
                    }
                    Button {
                        store.pageToList()
                    } label: {
                        Label("换选", systemImage: "arrow.left.arrow.right").font(.footnote).frame(minHeight: 44)
                    }
                }.padding(.vertical, 3)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let episode = filmLine(option.media, option.target.episode).filmText {
                        Text(episode).font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                    if detail { gradeHeader }
                    if let message = store.preferenceError {
                        Button(message) { Task { await store.updatePreferences() } }.font(.footnote)
                    }
                    if !store.shelfNote.isEmpty {
                        HStack {
                            Text(store.shelfNote)
                            if store.shelfNote == "馆藏读取失败" {
                                Button("重试") { Task { await store.refreshLibrary() } }
                            }
                        }.font(.footnote).foregroundStyle(Cinema.quiet)
                    }
                    if store.entry.upgrade != nil {
                        if let name = store.file?.file?.filmText {
                            Label("保留原文件 · " + name, systemImage: "film").font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if store.versions.count > 1 {
                        Picker("库内文件", selection: Binding(get: { store.fileIndex }, set: { store.fileIndex = $0 })) {
                            ForEach(Array(store.versions.enumerated()), id: \.offset) { index, file in
                                Text(file.file?.filmText ?? file.spec).tag(index)
                            }
                        }.font(.footnote)
                    }
                    Text("候选规格来自发布标注，入库后以媒体流为准。")
                        .font(.caption).foregroundStyle(Cinema.quiet)
                    if let inferred = store.file?.inference_note?.filmText {
                        Text("库内推断项 · " + inferred).font(.caption).foregroundStyle(Cinema.quiet)
                    }
                    table
                    if detail { explanation }
                    let issues = option.unsupported(by: store.preferences.profile)
                    if !issues.isEmpty {
                        Button {
                            sheet = .device
                        } label: {
                            Label("播放设备未勾选支持 " + issues.joined(separator: "、"), systemImage: "tv")
                        }.font(.footnote)
                    }
                    HStack {
                        Button {
                            sheet = .names
                        } label: {
                            Label("完整发布名", systemImage: "doc.text")
                        }
                        Spacer()
                        if !detail && store.file != nil {
                            Toggle("只看差异", isOn: Binding(get: { store.differences }, set: { store.differences = $0 }))
                                .fixedSize().toggleStyle(.switch)
                        }
                    }.font(.footnote).foregroundStyle(Cinema.quiet).frame(minHeight: 44)
                }.padding(.bottom, 8)
            }
            .id(store.page)
            .transition(.opacity)
            VersionDock {
                VStack(alignment: .leading, spacing: 2) {
                    Text(filmLine(option.group, option.title)).lineLimit(1).font(.caption).foregroundStyle(Cinema.quiet)
                        .matchedGeometryEffect(id: "version", in: movement, properties: .position, anchor: .leading)
                    Text(option.specs[.size]).font(.headline).monospacedDigit()
                        .matchedGeometryEffect(id: "size", in: movement, properties: .position)
                }
            } action: {
                if store.session.can("下载管理") {
                    VersionAction(title: "下一步", symbol: "arrow.right") { store.confirm(option) }
                        .disabled(!store.baselineReady)
                        .accessibilityIdentifier("versions.next")
                } else {
                    Text("无下载权限").font(.footnote).foregroundStyle(Cinema.quiet)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: option.id)
    }

    private var gradeHeader: some View {
        HStack(spacing: 10) {
            Text(store.score(option).label).font(.system(size: 46, weight: .semibold)).monospacedDigit()
                .contentTransition(.opacity).foregroundStyle(Cinema.accent)
                .accessibilityIdentifier("versions.scoreTotal")
            VStack(alignment: .leading, spacing: 4) {
                Text(filmLine(option.group, option.title)).font(.subheadline.weight(.semibold))
                Text(filmLine(option.specs[.site], option.specs[.size])).font(.caption).foregroundStyle(Cinema.quiet)
            }
            Spacer(minLength: 0)
            Menu {
                Picker(
                    "做种权重",
                    selection: Binding(
                        get: { store.preferences.weight },
                        set: { value in
                            Task { await store.updatePreferences(weight: value) }
                        })
                ) {
                    ForEach([5, 10, 15, 20], id: \.self) { weight in
                        Text("做种 \(weight)% · 片源 \(25-weight)%").tag(weight)
                    }
                }
            } label: {
                VStack(alignment: .trailing) {
                    Text("做种权重").font(.caption)
                    HStack(spacing: 2) {
                        Text("\(store.preferences.weight)%").font(.subheadline.bold())
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }.fixedSize()
            }.disabled(!store.preferencesReady || store.saving).accessibilityIdentifier("versions.weights")
        }.padding(.vertical, 5)
    }

    private var table: some View {
        let shelf = store.shelf
        let rows =
            detail
            ? RecommendationScore.fields + [.subtitles, .size]
            : SpecField.allCases.filter { k in
                !store.differences || shelf == nil || choices.contains { $0.specs[k] != shelf?[k] }
            }
        return VStack(spacing: 0) {
            if typeSize.isAccessibilitySize {
                if !detail { VersionGrade(store: store, option: option) }
                ForEach(rows) { k in
                    VStack(alignment: .leading) {
                        Divider()
                        Text(k.rawValue).font(.headline)
                        if let shelf { Text("库内 · " + shelf[k]) }
                        Text(option.group + " · " + option.specs[k]).foregroundStyle(Cinema.accent)
                        if detail { points(k) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                tableRow(title: detail ? "项目" : "版本", shelf: shelf, field: nil, header: true)
                if !detail { tableRow(title: "推荐分", shelf: shelf, field: nil) }
                ForEach(rows) { k in tableRow(title: k.rawValue, shelf: shelf, field: k) }
            }
            if rows.isEmpty { Text("已知规格相同").font(.footnote).padding() }
        }.font(wide ? .subheadline : .caption)
    }

    private func tableRow(title: String, shelf: VersionSpecs?, field: SpecField?, header: Bool = false) -> some View {
        let candidates = choices
        return HStack(spacing: 0) {
            Text(title).foregroundStyle(Cinema.quiet).frame(width: wide ? 74 : 56, alignment: .leading)
            if let shelf {
                Text(
                    field.map { $0 == .seeds ? "—" : shelf[$0] }
                        ?? (header ? filmLine("库内", shelf[.resolution]) : "当前版本")
                )
                .fontWeight(header ? .semibold : .regular)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 5)
            }
            ForEach(candidates) { x in
                let active = x.id == option.id
                Group {
                    if let field {
                        Text(x.specs[field]).fontWeight(active ? .semibold : .regular)
                    } else if !header {
                        VersionGrade(store: store, option: x)
                    } else if wide && !detail {
                        Button {
                            store.pick(x)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading) {
                                    Text(x.group).fontWeight(.semibold)
                                    Text(x.title).font(.caption)
                                }
                            }.frame(minHeight: 44)
                        }.buttonStyle(.plain)
                    } else {
                        Text(detail ? x.group : x.title).fontWeight(.semibold)
                    }
                }
                .foregroundStyle(active && header ? Cinema.accent : Cinema.ink)
                .padding(.horizontal, 7).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(active ? mark : .clear)
                .overlay(alignment: .top) {
                    if active && header { Rectangle().fill(Cinema.vermilion).frame(height: 2) }
                }
            }
            if detail {
                Group {
                    if let field { points(field) } else { Text("得分").foregroundStyle(Cinema.quiet) }
                }.frame(width: wide ? 74 : 57, alignment: .trailing)
            }
        }
        .frame(minHeight: wide ? 44 : detail ? 41 : 34)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: field == nil ? .contain : .combine)
    }

    @ViewBuilder private func points(_ k: SpecField) -> some View {
        let score = store.score(option)
        if let limit = score.limits[k], let points = score.points[k] {
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(points) / \(limit)").monospacedDigit().font(.caption)
                ProgressView(value: Double(points), total: Double(limit)).tint(Cinema.vermilion)
                    .frame(width: wide ? 60 : 44).accessibilityHidden(true)
            }
        } else {
            Text("—").foregroundStyle(Cinema.quiet)
        }
    }

    @ViewBuilder private var explanation: some View {
        Text("做种达到 50 人得满分。字幕和大小不计分。带 + 的分数表示部分规格未知。")
            .font(.caption).foregroundStyle(Cinema.quiet)
        if !store.scoreFromList, let other = store.selected.first(where: { $0.id != option.id }) {
            let a = store.score(option)
            let b = store.score(other)
            if a.points.count == 5 && b.points.count == 5 {
                let delta = a.total - b.total
                let fields = RecommendationScore.fields.compactMap { field -> String? in
                    guard let x = a.points[field], let y = b.points[field], x != y else { return nil }
                    return field.rawValue + (x > y ? "多 " : "少 ") + String(abs(x - y)) + " 分"
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(delta == 0 ? "与 \(other.group) 同分" : "比 \(other.group) \(delta > 0 ? "高":"低") \(abs(delta)) 分")
                        .font(.subheadline.weight(.semibold))
                    if !fields.isEmpty {
                        Text(fields.joined(separator: "，")).font(.caption).foregroundStyle(Cinema.quiet)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }
}
