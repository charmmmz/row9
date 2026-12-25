import Observation
import SwiftUI

@MainActor @Observable
final class FilmFavorites {
    struct Snapshot: Decodable {
        let revision: String
        let saved: [CompanionFilm]
        let favorites_error: String?
    }

    private var snapshot: Snapshot?
    private var generation = 0
    private(set) var saving = false
    private(set) var loading = false
    private(set) var error: String?
    var items: [CompanionFilm] { snapshot?.saved ?? [] }
    var ready: Bool { snapshot != nil && !saving && !loading && error == nil }

    func entry(_ film: CompanionFilm) -> CompanionFilm? {
        guard let key = film.favoriteKey else { return nil }
        return items.first {
            $0.key == key || ($0.type == film.type && film.item_id != nil && $0.item_id == film.item_id)
        }
    }

    func reload(_ api: NastoolAPIClient) async {
        guard !saving else { return }
        generation += 1
        let ticket = generation
        loading = true
        defer { if generation == ticket { loading = false } }
        do {
            let result: Snapshot = try await api.companion("favorites")
            guard ticket == generation else { return }
            snapshot = result
            error = result.favorites_error
        } catch {
            guard ticket == generation, !Task.isCancelled else { return }
            snapshot = nil
            self.error = "无法读取收藏，请重试"
        }
    }

    func toggle(_ film: CompanionFilm, api: NastoolAPIClient) async {
        guard ready, let revision = snapshot?.revision, let key = film.favoriteKey else { return }
        let existing = entry(film)
        var body: [String: any Sendable] = [
            "action": existing == nil ? "save" : "unsave", "revision": revision, "key": existing?.key ?? key
        ]
        if existing == nil {
            var card = ["type": film.type, "title": film.title]
            card["tmdbid"] = film.catalogID
            card["year"] = film.released
            card["image"] = film.image
            card["item_id"] = film.item_id
            body["card"] = card
        }
        saving = true
        defer { saving = false }
        do {
            let result: Snapshot = try await api.companion("favorites", body: body)
            snapshot = result
            error = result.favorites_error
        } catch {
            self.error = "未能确认收藏状态，请刷新后重试"
        }
    }
}

struct FavoriteHeart: View {
    let session: CompanionSession
    let film: CompanionFilm
    var compact = false
    var inChart = false
    @Environment(\.scenePhase) private var phase
    private var store: FilmFavorites { session.favorites }

    var body: some View {
        let selected = store.error == nil && store.entry(film) != nil
        Button {
            Task {
                if store.error != nil { await store.reload(session.api) }
                else { await store.toggle(film, api: session.api) }
            }
        } label: {
            let symbol = store.error != nil ? "arrow.clockwise" : selected ? "heart.fill" : "heart"
            if inChart {
                Image(systemName: symbol).font(.body)
                    .foregroundStyle(selected ? Cinema.accent : Cinema.ink)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            } else if compact {
                Image(systemName: symbol).font(.body)
                    .foregroundStyle(selected ? Cinema.accent : Cinema.ink)
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.12), in: Circle())
                    .overlay { Circle().strokeBorder(.white.opacity(0.25)) }
            } else {
                FilmControlLabel(title: selected ? "已收藏" : "收藏", symbol: symbol, selected: selected)
            }
        }
        .buttonStyle(.plain)
        .disabled(store.loading || store.saving || (!store.ready && store.error == nil))
        .accessibilityLabel(store.error != nil ? "重新读取收藏" : selected ? "取消收藏" : "收藏")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(inChart ? "charts.favorite.\(film.key)" : compact ? "festival.favorite" : "detail.favorite")
        // The shelf shares one snapshot across all selections.
        .task(id: compact ? nil : film.key) { if !inChart { await store.reload(session.api) } }
        .onChange(of: phase) { if !inChart && phase == .active { Task { await store.reload(session.api) } } }
    }
}

struct FavoritesPage: View {
    let session: CompanionSession
    @Environment(\.scenePhase) private var phase
    @State private var selected: CompanionFilm?
    private var store: FilmFavorites { session.favorites }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let error = store.error {
                    Button { Task { await store.reload(session.api) } } label: {
                        Label(error, systemImage: "arrow.clockwise").padding()
                    }
                } else if store.items.isEmpty {
                    if store.loading { CinemaLoading("正在加载收藏").padding() }
                    else { ContentUnavailableView("暂无收藏", systemImage: "heart") }
                }
                ForEach(store.items) { film in
                    HStack(spacing: 8) {
                        Button { selected = film } label: {
                            HStack(spacing: 14) {
                                HomeAuthenticatedRemoteImage(path: film.image, baseURL: session.api.baseURL, api: session.api)
                                    .frame(width: 56, height: 84).clipShape(RoundedRectangle(cornerRadius: 7))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(film.title).font(.headline)
                                    Text(filmLine(film.kind, film.released, film.pending == true ? "待入库同步" : nil))
                                        .font(.caption).foregroundStyle(Cinema.quiet)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }
                        Button { Task { await store.toggle(film, api: session.api) } } label: {
                            Image(systemName: "heart.fill").foregroundStyle(Cinema.favorite).frame(width: 46, height: 46)
                        }
                        .disabled(!store.ready).accessibilityLabel("取消收藏《\(film.title)》")
                    }.buttonStyle(.plain).padding(.vertical, 10)
                    Divider()
                }
            }.padding(.horizontal, 20)
        }
        .navigationTitle("我的收藏")
        .background(Cinema.paper).foregroundStyle(Cinema.ink)
        .task(id: phase) { if phase == .active { await store.reload(session.api) } }
        .refreshable { await store.reload(session.api) }
        .sheet(item: $selected) { film in MovieSheet(session: session, film: film) }
    }
}

struct MovieSheet: View {
    let session: CompanionSession
    let film: CompanionFilm
    var originTaskID: Int?
    var shelfFilters: ShelfFilters?
    var initialSection: FilmSummary.Section = .overview
    var sourceTransfer: QueueTransfer?
    @State var size = PresentationDetent.large
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        FilmSummary(session: session, film: film, originTaskID: originTaskID, detent: $size,
                    shelfFilters: shelfFilters, initialSection: initialSection, sourceTransfer: sourceTransfer) {
            dismiss()
        }
        .detailSheet(detent: $size)
    }
}
