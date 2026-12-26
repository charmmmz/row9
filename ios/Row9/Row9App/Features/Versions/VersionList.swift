import SwiftUI

struct VersionList: View {
    @Bindable var store: VersionStore
    @Binding var full: Bool
    @Environment(\.dynamicTypeSize) private var size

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
            VersionDock {
                if store.selected.isEmpty {
                    Text("可选两个版本对照").font(.footnote).foregroundStyle(Cinema.quiet)
                } else {
                    HStack(spacing: 10) {
                        ForEach(store.selected) { x in
                            Button {
                                store.toggle(x)
                            } label: {
                                HStack(spacing: 3) {
                                    Text(x.group).lineLimit(1)
                                    Image(systemName: "xmark")
                                }.font(.footnote.weight(.medium)).frame(minHeight: 44)
                            }.accessibilityLabel("移除 \(x.group)")
                        }
                    }
                }
            } action: {
                VersionAction(title: "比较版本", symbol: "arrow.right") { store.compare() }
                    .disabled(!store.canCompare).accessibilityIdentifier("versions.compare")
            }
        }
    }

    private func row(_ x: ReleaseOption) -> some View {
        let active = store.selected.contains { $0.id == x.id }
        let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 5))
        return VStack(spacing: 0) {
            Divider()
            layout {
                Button {
                    store.toggle(x)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: active ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(active ? Cinema.accent : Cinema.quiet)
                        VStack(alignment: .leading, spacing: 4) {
                            if let media = filmLine(x.media, x.target.episode).filmText {
                                Text(media).font(.caption.weight(.medium)).foregroundStyle(Cinema.accent)
                            }
                            if let headline = full ? x.name : filmLine(x.sourceLabel, x.group).filmText {
                                Text(headline).font(.subheadline.weight(.semibold))
                            }
                            if !x.advertisedFormats.isEmpty { FilmListFormats(formats: x.advertisedFormats) }
                            Text(filmLine(x.specs[.site], x.specs[.size], x.seeds.map { "\($0) 做种" }, x.promotion))
                                .font(.caption).foregroundStyle(Cinema.quiet)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.vertical, 12).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("version.select.\(x.id)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                HStack(spacing: 0) {
                    VersionGrade(store: store, option: x)
                    if store.entry.upgrade == nil && store.session.can("下载管理") {
                        Button {
                            store.confirm(x)
                        } label: {
                            Image(systemName: "arrow.down.circle").font(.title3).frame(width: 44, height: 44)
                        }.foregroundStyle(Cinema.quiet).accessibilityLabel("确认下载 \(x.group)")
                            .accessibilityIdentifier("version.direct.\(x.id)")
                    }
                }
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
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
            }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Cinema.accent)
            .accessibilityLabel("\(option.group) 推荐分 \(score)，查看明细")
            .accessibilityIdentifier("version.score.\(option.id)")
    }
}
