import SwiftUI

extension QueueTransfer {
    // Only examine transfers already matched to this show's media ID. Never assume a season for "E03".
    var episodeTarget: (season: Int, episodes: ClosedRange<Int>)? {
        for text in [info?.episode, task.name].compactMap({ $0 }) {
            let pattern = /(?i)(?:^|[^a-z0-9])S(\d{1,3})[ ._-]*EP?(\d{1,4})(?:\s*[-–]\s*E?(\d{1,4})(?![a-z0-9]))?(?!\d)/
            guard let match = text.firstMatch(of: pattern) else { continue }
            guard let season = Int(match.1), season > 0, let first = Int(match.2), first > 0 else { return nil }
            let last = match.3.flatMap { Int($0) } ?? first
            return last >= first ? (season, first...last) : nil
        }
        return nil
    }
}

struct FilmEpisodes {
    struct Row: Identifiable {
        let id: Int
        let file: FilmHoldings.Version?
        let transfer: QueueTransfer?
        let missing: Bool

        var status: String {
            if let transfer {
                return filmLine(transfer.detailStatus, transfer.progress.map { "\(Int($0))%" })
            }
            if file != nil { return "已入库" }
            return missing ? "缺集" : "待核对"
        }

        var symbol: String {
            if let transfer { return transfer.paused ? "pause.circle" : "arrow.down.circle" }
            if file != nil { return "checkmark.circle" }
            return missing ? "minus" : "circle.dashed"
        }
    }

    let rows: [Row]
    let gaps: [Row]
    let total: Int
    let owned: Int?

    init(season: Int, total: Int?, lastAired: FilmCatalog.Aired?, canCheckLibrary: Bool,
         holdings: FilmHoldings?, subscription: FilmSubscription?, transfers: [QueueTransfer],
         requested: Int?) {
        let count = min(9999, max(0, total ?? 0))
        self.total = count
        let library = canCheckLibrary ? holdings : nil
        let stored = library?.storedEpisodes ?? []
        owned = library?.complete == true ? stored.count : nil
        let reported = Set(subscription?.number == season ? subscription?.missing ?? [] : [])
        var numbers = Set(stored)
        if count > 0 { numbers.formUnion(1...count) }
        if let requested, (1...9999).contains(requested) { numbers.insert(requested) }
        var jobs: [Int: QueueTransfer] = [:]
        for job in transfers {
            guard let target = job.episodeTarget, target.season == season else { continue }
            let range = target.episodes
            if range.lowerBound == range.upperBound { numbers.insert(range.lowerBound) }
            for n in range where jobs[n] == nil { jobs[n] = job }
        }
        rows = numbers.sorted().map { n in
            let file = library?.files(episode: n).first
            let aired = lastAired.map { $0.season > season || ($0.season == season && $0.episode >= n) }
            // A missing episode requires a complete inventory and a confirmed air date.
            // Without library access, the server's subscription can explicitly report gaps.
            let confirmed = canCheckLibrary
                ? library?.complete == true && aired == true && library?.episodes[String(n)] == nil
                : reported.contains(n) && aired != false
            return Row(id: n, file: file, transfer: jobs[n], missing: n <= count && confirmed)
        }
        gaps = rows.filter(\.missing)
    }

    func visible(onlyMissing: Bool) -> [Row] { onlyMissing && !gaps.isEmpty ? gaps : rows }

    func picked(_ selected: Int?, onlyMissing: Bool) -> Row? {
        let visible = visible(onlyMissing: onlyMissing)
        return visible.first { $0.id == selected } ?? visible.first { $0.transfer != nil }
            ?? gaps.first ?? visible.first
    }
}

struct FilmEpisodeGrid<Actions: View>: View {
    let episodes: FilmEpisodes
    @Binding var selected: Int?
    @Binding var onlyMissing: Bool
    let loading: Bool
    @ViewBuilder let actions: (FilmEpisodes.Row) -> Actions
    @ScaledMetric(relativeTo: .footnote) private var cellWidth = 72

    var body: some View {
        let picked = episodes.picked(selected, onlyMissing: onlyMissing)
        VStack(alignment: .leading, spacing: 12) {
            if episodes.total > 0 {
                HStack {
                    Text(episodes.owned.map { "已收录 \($0) / \(episodes.total) 集" } ?? "共 \(episodes.total) 集")
                        .foregroundStyle(Cinema.quiet)
                    Spacer()
                    if !episodes.gaps.isEmpty {
                        Button {
                            onlyMissing.toggle()
                        } label: {
                            Label(onlyMissing ? "显示全部" : "只看缺集", systemImage: "line.3.horizontal.decrease")
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("film.episodes.missing")
                    }
                }.font(.subheadline)
            }
            if let picked {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth))], spacing: 8) {
                    ForEach(episodes.visible(onlyMissing: onlyMissing)) { row in
                        let active = row.id == picked.id
                        Button { selected = row.id } label: {
                            HStack(spacing: 5) {
                                Image(systemName: row.symbol).accessibilityHidden(true)
                                Text(String(format: "%02d", row.id)).monospacedDigit()
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(active ? Cinema.paper : row.missing || row.transfer != nil ? Cinema.accent : Cinema.ink)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(active ? Cinema.ink : Cinema.surface, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain).accessibilityLabel("第 \(row.id) 集，\(row.status)")
                        .accessibilityIdentifier("film.episode.\(row.id)")
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("第 \(picked.id) 集 · \(picked.status)").font(.headline)
                    if let file = picked.file, picked.transfer == nil {
                        let formats = file.formats(episode: picked.id, forList: true)
                        if !formats.isEmpty { FilmListFormats(formats: formats) }
                    }
                    actions(picked)
                }
            } else if loading {
                CinemaLoading("正在核对集数")
            } else {
                Text("暂无可核对的集数").font(.subheadline).foregroundStyle(Cinema.quiet)
            }
        }.padding(.vertical, 12)
    }
}
