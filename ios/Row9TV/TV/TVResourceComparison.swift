import SwiftUI

struct TVResourceFilters: Equatable {
    enum Size: String, CaseIterable {
        case small = "小于 10 GB"
        case medium = "10 GB 至不足 40 GB"
        case large = "40 GB 及以上"
        case unknown = "未知"

        init(bytes: Double?) {
            guard let bytes, bytes.isFinite, bytes > 0 else { self = .unknown; return }
            // Match ReleaseOption's displayed GB units.
            let gb = bytes / 1_073_741_824
            self = gb < 10 ? .small : gb < 40 ? .medium : .large
        }
    }

    var resolution: String?
    var source: String?
    var size: Size?

    var count: Int { [resolution, source, size?.rawValue].compactMap { $0 }.count }

    func apply(to ordered: [ReleaseOption]) -> [ReleaseOption] {
        guard count > 0 else { return ordered }
        return ordered.filter { option in
            if let resolution, option.specs[.resolution] != resolution { return false }
            if let source, option.specs[.source] != source { return false }
            if let size, Size(bytes: option.bytes) != size { return false }
            return true
        }
    }
}

struct TVResourceFilterMenu: View {
    let releases: [ReleaseOption]
    @Binding var filters: TVResourceFilters

    var body: some View {
        let count = filters.count
        Menu {
            choices("分辨率", field: .resolution, selection: $filters.resolution)
            choices("片源", field: .source, selection: $filters.source)
            Menu(filmLine("体积", filters.size?.rawValue)) {
                Button("全部") { filters.size = nil }
                ForEach(TVResourceFilters.Size.allCases, id: \.self) { size in
                    if releases.contains(where: { TVResourceFilters.Size(bytes: $0.bytes) == size }) {
                        Button(size.rawValue) { filters.size = size }
                    }
                }
            }
            if count > 0 { Button("清空筛选") { filters = TVResourceFilters() } }
        } label: {
            Label(count == 0 ? "筛选" : "筛选 · \(count)", systemImage: "line.3.horizontal.decrease")
        }
        .buttonStyle(TVButton(selected: count > 0))
        .accessibilityIdentifier("resource.filter")
    }

    private func choices(_ title: String, field: SpecField, selection: Binding<String?>) -> some View {
        let values = Set(releases.map { $0.specs[field] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return Menu(filmLine(title, selection.wrappedValue)) {
            Button("全部") { selection.wrappedValue = nil }
            ForEach(values, id: \.self) { value in
                Button(value) { selection.wrappedValue = value }
            }
        }
    }
}

struct TVResourceComparison {
    let pinned: ReleaseOption
    let current: ReleaseOption

    var sameTarget: Bool {
        let target = pinned.target
        guard target == current.target, target.mediaID.filmText != nil || pinned.media.filmText != nil else { return false }
        return target.kind == "MOV" || (target.kind == "TV" && !target.episode.isEmpty)
    }

    var differences: [SpecField] {
        guard sameTarget else { return [] }
        let fields: [SpecField] = [.resolution, .range, .source, .codec, .audio, .subtitles, .size, .site, .seeds]
        return fields.filter { pinned.specs[$0] != current.specs[$0] }
    }
}

struct TVResourceDifferences: View {
    let pinned: ReleaseOption
    let current: ReleaseOption?
    let libraryNote: String
    let clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("资源对比").font(Cinema.heading(40))
                Spacer()
                Button("取消固定", systemImage: "pin.slash", action: clear)
                    .buttonStyle(TVButton()).accessibilityIdentifier("resource.unpin")
            }
            if let current, current.id != pinned.id {
                let comparison = TVResourceComparison(pinned: pinned, current: current)
                if !comparison.sameTarget {
                    summary
                    Text("只能对比同一作品、相同季集范围的资源。").foregroundStyle(Cinema.quiet)
                } else if comparison.differences.isEmpty {
                    summary
                    Text("已知规格没有差异").foregroundStyle(Cinema.quiet)
                } else {
                    table(comparison)
                }
            } else {
                summary
            }
            if !libraryNote.isEmpty {
                Divider()
                Text(libraryNote).font(.system(size: 25)).foregroundStyle(Cinema.quiet).lineLimit(2)
                    .accessibilityIdentifier("resource.libraryNote")
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(filmLine("已固定", pinned.title, pinned.specs[.size]), systemImage: "pin.fill")
                .font(.system(size: 29, weight: .semibold)).foregroundStyle(Cinema.accent).lineLimit(2)
            Text(pinned.name).font(.system(size: 25)).lineLimit(3).truncationMode(.middle)
        }
    }

    private func table(_ comparison: TVResourceComparison) -> some View {
        TVPagedScrollView(label: "滚动查看资源差异", inset: 4) {
            VStack(alignment: .leading, spacing: 0) {
                if let name = pinned.name.filmText {
                    Label(name, systemImage: "pin.fill")
                        .font(.system(size: 23, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        .padding(.top, 14).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 16) {
                    Text("规格").foregroundStyle(Cinema.quiet).frame(width: 116, alignment: .leading)
                    Text("固定").frame(maxWidth: .infinity, alignment: .leading)
                    Text("当前").frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(Cinema.accent)
                }
                .font(.system(size: 26, weight: .semibold)).frame(height: 58)
                ForEach(comparison.differences) { field in
                    let left = comparison.pinned.specs[field]
                    let right = comparison.current.specs[field]
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(field.rawValue).foregroundStyle(Cinema.quiet).frame(width: 116, alignment: .leading)
                        Text(left).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(Cinema.ink.opacity(0.80))
                        Text(right).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(right == "未知" ? Cinema.quiet : Cinema.ink)
                    }
                    .font(.system(size: 26, weight: .medium)).monospacedDigit()
                    .padding(.vertical, 9)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(field.rawValue)，固定 \(left)，当前 \(right)")
                    .accessibilityIdentifier("resource.diff." + field.rawValue)
                }
            }
            .padding(.horizontal, 15)
            .background(Cinema.surface, in: .rect(cornerRadius: 22))
        }
        .id(comparison.current.id)
    }
}
