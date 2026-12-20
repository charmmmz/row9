import SwiftUI

struct LibraryShelf: View {
    let api: NastoolAPIClient
    let store: ForYouStore
    @State private var term = ""
    @State private var detail: MediaDetailItem?
    @State private var cache = HomeMediaDetailCache()
    @State private var detent = PresentationDetent.medium
    @Environment(\.openURL) private var openURL

    var body: some View {
        let list = store.localPicks.filter { item in
            term.isEmpty
                || [item.title, item.headline, item.year ?? ""].contains {
                    $0.localizedCaseInsensitiveContains(term)
                }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeading(title: "片库", eyebrow: "馆内选片", detail: "\(list.count)")
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Cinema.quiet)
                    TextField("筛选馆内选片", text: $term).submitLabel(.done)
                    if !term.isEmpty {
                        Button {
                            term = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.accessibilityLabel("清空")
                    }
                }
                .padding(13).background(Cinema.wash, in: RoundedRectangle(cornerRadius: 12))
                Link(destination: api.baseURL.appendingPathComponent("library")) {
                    Label("在网页版浏览完整片库", systemImage: "arrow.up.right")
                        .font(.subheadline)
                }
                if list.isEmpty {
                    if store.isLoading {
                        CinemaLoading("正在加载片库").frame(maxWidth: .infinity)
                    } else {
                        ContentUnavailableView(
                            store.errorMessage ?? (term.isEmpty ? "暂无馆内选片" : "未找到匹配影片"),
                            systemImage: "books.vertical")
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.key) { number, item in
                            LineupRow(
                                item: item, number: number + 1, active: false, api: api,
                                baseURL: api.baseURL, action: { select(item) }
                            )
                            .overlay(alignment: .bottom) { Divider() }
                        }
                    }
                }
            }
            .foregroundStyle(Cinema.ink).padding(18)
        }
        .scrollDismissesKeyboard(.interactively)
        .task { await store.loadIfNeeded() }
        .refreshable { await store.reload() }
        .sheet(item: $detail) { item in
            HomeMediaDetailView(
                item: item, api: api, detailCache: $cache, selectedDetent: $detent
            )
        }
    }

    private func select(_ item: ForYouItem) {
        if let movie = item.mediaDetailItem {
            detent = .medium
            detail = movie
        } else if let link = item.playbackLink {
            openURL(link)
        }
    }
}
