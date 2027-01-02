import SwiftUI

struct VersionList: View {
    @Bindable var store: VersionStore
    @Binding var full: Bool
    let wide: Bool
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .body) private var checkWidth: CGFloat = 20

    var body: some View {
        let rows = store.ordered
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("搜索发布名、站点或集数", text: $store.filter)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().submitLabel(.search)
                Menu {
                    Picker("排序", selection: $store.order) {
                        ForEach(VersionStore.Sort.allCases, id: \.self) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    Toggle("完整发布名", isOn: $full)
                } label: {
                    Label(store.order.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.footnote).frame(minHeight: 44)
                }.accessibilityLabel("排序与发布名")
            }.padding(.vertical, 4)
            if let error = store.preferenceError {
                Button(error) { Task { await store.updatePreferences() } }.font(.footnote)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { option in
                        row(option)
                    }
                }.scrollTargetLayout()
            }.scrollDismissesKeyboard(.interactively).scrollPosition(id: $store.listPosition, anchor: .top)
                .overlay {
                    if rows.isEmpty { ContentUnavailableView("没有匹配的资源", systemImage: "magnifyingglass") }
                }
            if store.canCompare { selectionBar }
        }
    }

    private var selectionBar: some View {
        VersionDock {
            if !wide {
                HStack(spacing: 14) { selectedGroups }
            } else {
                Spacer(minLength: 0)
            }
        } action: {
            VersionAction(title: "比较版本", symbol: "arrow.right") { store.compare() }
                .accessibilityIdentifier("versions.compare")
        }
    }

    private var selectedGroups: some View {
        ForEach(store.selected) { x in
            Button {
                store.toggle(x)
            } label: {
                HStack(spacing: 6) {
                    Text(x.group).lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "xmark").font(.caption).accessibilityHidden(true)
                }.font(.subheadline.weight(.medium)).frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("移除 \(x.group)")
        }
    }

    private func row(_ x: ReleaseOption) -> some View {
        let active = store.selected.contains { $0.id == x.id }
        let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 5))
        return VStack(spacing: 0) {
            Divider()
            layout {
                Button {
                    store.toggle(x)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: active ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(active ? Cinema.accent : Cinema.quiet)
                            .frame(width: checkWidth)
                        VStack(alignment: .leading, spacing: 6) {
                            if let media = filmLine(x.media, x.target.episode).filmText {
                                Text(media).font(.footnote.weight(.medium)).foregroundStyle(Cinema.quiet)
                            }
                            if let headline = full ? x.name : filmLine(x.sourceLabel, x.group).filmText {
                                Text(headline).font(.headline).lineSpacing(2)
                            }
                            if !x.advertisedFormats.isEmpty { FilmListFormats(formats: x.advertisedFormats) }
                            Text(filmLine(x.specs[.site], x.specs[.size], x.seeds.map { "\($0) 做种" }, x.promotion))
                                .font(.footnote.monospacedDigit()).foregroundStyle(Cinema.quiet)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.multilineTextAlignment(.leading).padding(.top, 12)
                        .padding(.bottom, size.isAccessibilitySize ? 4 : 12).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("version.select.\(x.id)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityHint(active ? "移出对比" : "选择此版本进行比较")
                HStack(spacing: size.isAccessibilitySize ? 16 : 4) {
                    VersionGrade(store: store, option: x)
                    if store.entry.upgrade == nil && store.session.can("下载管理") {
                        Button {
                            store.confirm(x)
                        } label: {
                            Image(systemName: "arrow.down.circle").font(.title3).frame(width: 44, height: 44)
                        }.foregroundStyle(Cinema.quiet).accessibilityLabel("确认下载 \(x.group)")
                            .accessibilityIdentifier("version.direct.\(x.id)")
                    }
                }.padding(.leading, size.isAccessibilitySize ? checkWidth + 10 : 0)
                    .padding(.bottom, size.isAccessibilitySize ? 8 : 0)
            }
        }
    }
}

struct VersionGrade: View {
    let store: VersionStore
    let option: ReleaseOption
    var body: some View {
        let score = store.score(option).label
        Button {
            store.showScore(option)
        } label: {
            HStack(spacing: 2) {
                Text(score).font(.title3.weight(.semibold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Cinema.quiet)
            }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Cinema.ink)
            .accessibilityLabel("\(option.group) 推荐分 \(score)，查看明细")
            .accessibilityIdentifier("version.score.\(option.id)")
    }
}
