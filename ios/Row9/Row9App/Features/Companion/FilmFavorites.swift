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

    func toggle(_ film: CompanionFilm, api: NastoolAPIClient, expectingSaved: Bool? = nil) async {
        guard ready, let revision = snapshot?.revision, let key = film.favoriteKey else { return }
        let existing = entry(film)
        // A menu may outlive the snapshot used to label its action.
        if let expectingSaved, expectingSaved != (existing != nil) { return }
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

#if os(iOS)
extension View {
    func prepareListFavorites(_ session: CompanionSession, enabled: Bool = true) -> some View {
        let allowed = enabled && session.canFavorite
        return task(id: allowed) {
            let store = session.favorites
            guard allowed, !store.ready, !store.saving, !store.loading, store.error == nil else { return }
            await store.reload(session.api)
        }
    }
}

struct FilmFavoriteShortcut: ViewModifier {
    let session: CompanionSession
    let film: CompanionFilm
    var enabled = true
    @State private var pending = false
    @State private var failed = false
    private var store: FilmFavorites { session.favorites }

    @ViewBuilder func body(content: Content) -> some View {
        if enabled, session.canFavorite, film.favoriteKey != nil {
            let saved = store.error == nil && store.entry(film) != nil
            let action = menu(saved: saved)
            content
                .padding(.trailing, saved || pending ? 28 : 0)
                .overlay(alignment: .trailing) {
                    if pending {
                        CinemaLoading("正在更新收藏", iconOnly: true).padding(.trailing, 8)
                    } else if saved {
                        Image(systemName: "heart.fill").font(.footnote).foregroundStyle(Cinema.favorite)
                            .padding(.trailing, 10).accessibilityHidden(true)
                    }
                }
                .accessibilityValue(saved ? "已收藏" : "")
                .contextMenu { action }
                .accessibilityActions { action }
                .onChange(of: store.error) { if store.error == nil { failed = false } }
            if failed, let error = store.error {
                Button { perform(saved: nil) } label: {
                    Label(error, systemImage: "arrow.clockwise").font(.footnote).frame(minHeight: 44)
                }
                .foregroundStyle(Cinema.failure)
                .disabled(pending || store.loading || store.saving)
                .accessibilityHint("重新读取收藏")
            }
        } else {
            content
        }
    }

    @ViewBuilder private func menu(saved: Bool) -> some View {
        if store.ready {
            Button(saved ? "取消收藏" : "收藏", systemImage: saved ? "heart.slash" : "heart") {
                perform(saved: saved)
            }
        } else if store.error != nil {
            Button("刷新收藏", systemImage: "arrow.clockwise") { perform(saved: nil) }
                .disabled(store.loading || store.saving)
        }
    }

    private func perform(saved: Bool?) {
        guard !pending, session.canFavorite else { return }
        pending = true
        Task {
            if let saved {
                await store.toggle(film, api: session.api, expectingSaved: saved)
            } else {
                await store.reload(session.api)
            }
            pending = false
            failed = store.error != nil
        }
    }
}

struct FavoriteHeart: View {
    let session: CompanionSession
    let film: CompanionFilm
    var compact = false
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
            if compact {
                Image(systemName: symbol).font(.body)
                    .foregroundStyle(selected ? Cinema.accent : Cinema.ink)
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.12), in: Circle())
                    .overlay { Circle().strokeBorder(.white.opacity(0.25)) }
            } else {
                FilmControlLabel(title: store.error != nil ? "刷新收藏" : selected ? "已收藏" : "收藏",
                                 symbol: symbol, selected: selected)
            }
        }
        .buttonStyle(.plain)
        .disabled(store.loading || store.saving || (!store.ready && store.error == nil))
        .accessibilityLabel(store.error != nil ? "重新读取收藏" : selected ? "取消收藏" : "收藏")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(compact ? "festival.favorite" : "detail.favorite")
        // The shelf shares one snapshot across all selections.
        .task(id: compact ? nil : film.key) { await store.reload(session.api) }
        .onChange(of: phase) { if phase == .active { Task { await store.reload(session.api) } } }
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
#endif
