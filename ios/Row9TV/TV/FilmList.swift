import SwiftUI

enum TVListPage: String {
    case search, library

    func storageKey(for api: NastoolAPIClient) -> String {
        // A signed-in workspace provides a key scoped by both server and account.
        (api.homeLayoutKey ?? "tv.guest") + "." + rawValue + ".list"
    }
}

/// Keep the caption baselines together when a search mixes films and tasks.
struct TVResultCaption<Detail: View>: View {
    let title: String
    let focused: Bool
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 31, weight: .semibold))
                .truncationMode(.middle)
                .foregroundStyle(focused ? Cinema.accent : Cinema.ink)
                .frame(height: 37)
            detail().font(.system(size: 26, weight: .medium)).monospacedDigit()
                .foregroundStyle(Cinema.ink.opacity(0.80))
                .frame(height: 32)
        }
        .lineLimit(1).minimumScaleFactor(0.86)
        .padding(.top, 16)
    }
}

struct TVListFilm: Identifiable {
    let film: CompanionFilm
    var program: ForYouItem?
    var showsLibraryStatus = true
    var id: String { film.id }
    var poster: String? { program?.imagePath?.filmText ?? film.image?.filmText }
    var backdrop: String? { program?.heroPath?.filmText ?? film.art }

    private var originalName: String? {
        program?.secondTitle?.trimmingCharacters(in: .whitespacesAndNewlines).filmText
            ?? film.original_title?.trimmingCharacters(in: .whitespacesAndNewlines).filmText
    }

    var displayTitle: String {
        film.title.trimmingCharacters(in: .whitespacesAndNewlines).filmText ?? originalName ?? "未命名作品"
    }

    var coverTitle: String {
        let title = displayTitle
        return title.count <= 10 || (title.count <= 16 && title.allSatisfy(\.isASCII))
            ? title : String(title.prefix(4)) + "…" + String(title.suffix(3))
    }

    var accessibilityTitle: String {
        let formats = film.listFormats
        let marks = formats?.marks.map(\.label).joined(separator: " ")
        return filmLine(displayTitle, original, facts, status, formats?.text, marks, formats?.codec, formats?.channels)
    }

    var season: String? {
        guard film.isTV else { return nil }
        if let number = film.specSeason {
            return String(format: "S%02d", number) + (film.spec_episode.map { String(format: "E%02d", $0) } ?? "")
        }
        return film.spec_episode.map { "第 \($0) 集" }
    }

    var facts: String {
        let context = program?.programFacts.filmText ?? filmLine(film.released, film.rating?.displayText)
        return filmLine(context, film.kind, season)
    }

    var editions: String? {
        guard !showsLibraryStatus, program == nil, let count = film.version_count, count > 1 else { return nil }
        return "\(count) 个版本"
    }

    var status: String {
        if let editions { return editions }
        if let progress = program?.progressPercent, progress.isFinite, progress > 0 {
            return "已看 \(Int(min(100, progress)))%"
        }
        if (program?.local ?? film.local) == true {
            return showsLibraryStatus ? "已入库" : ""
        }
        return film.task?.summary ?? ""
    }

    var original: String? {
        guard let name = originalName, name != displayTitle else { return nil }
        return name
    }
}

/// Keep the intended column when the last row is short. A horizontal move
/// leaves the projected cell and therefore changes the intended column.
struct TVGridStep {
    let index: Int
    let column: Int

    init?(from index: Int, direction: MoveCommandDirection, count: Int, columns: Int, preferredColumn: Int?) {
        guard columns > 0, index >= 0, index < count, direction == .up || direction == .down else { return nil }
        let start = index - index % columns
        let next = start + (direction == .down ? columns : -columns)
        guard next >= 0, next < count else { return nil }
        if let preferredColumn, (0..<columns).contains(preferredColumn),
           min(start + preferredColumn, count - 1) == index {
            column = preferredColumn
        } else {
            column = index - start
        }
        self.index = min(next + column, count - 1)
    }
}

struct TVGridRowID: Hashable {
    let index: Int
}

/// tvOS needs a focus section spanning the empty columns of a short row to even
/// propose a vertical move. Keep the full row lazy and independently addressable.
struct TVGridRows<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    let columns: Int
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat
    @ViewBuilder let cell: (Item) -> Cell

    var body: some View {
        LazyVStack(spacing: rowSpacing) {
            ForEach(Array(stride(from: 0, to: items.count, by: columns)), id: \.self) { start in
                let end = min(start + columns, items.count)
                HStack(alignment: .top, spacing: columnSpacing) {
                    ForEach(items[start..<end]) { item in
                        cell(item).frame(minWidth: 0, maxWidth: .infinity)
                    }
                    ForEach(end..<(start + columns), id: \.self) { _ in
                        Color.clear.frame(minWidth: 0, maxWidth: .infinity).frame(height: 1)
                    }
                }
                .focusSection()
                .id(TVGridRowID(index: start / columns))
            }
        }
    }
}

/// Geometry of one horizontal strip, measured in its own scroll view.
/// Its content index and the column currently on screen are different after scrolling.
struct TVShelfViewport: Equatable {
    static let spacing: CGFloat = 30
    let offset: CGFloat
    let width: CGFloat
    let stride: CGFloat

    private var firstCenter: CGFloat { (stride - Self.spacing) / 2 - offset }

    func center(_ index: Int) -> CGFloat {
        min(width, max(0, firstCenter + CGFloat(index) * stride))
    }

    func nearest(to x: CGFloat, count: Int) -> Int {
        // A partially visible card must not pull the whole strip sideways on entry.
        let first = max(0, Int(ceil(-firstCenter / stride)))
        let last = min(count - 1, Int(floor((width - firstCenter) / stride)))
        let index = Int(((x - firstCenter) / stride).rounded())
        return min(max(0, last), max(first, index))
    }
}

/// The same film can occur on several home shelves.
struct TVShelfNavigation {
    enum Stop: Hashable {
        case feature, item(String, String), topic(String), charts, allSaved, refresh
    }
    let shelf: String
    let focus: FocusState<Stop?>.Binding
    var libraryAccess = false
    var viewport: ((TVShelfViewport) -> Void)? = nil
    let move: (String, MoveCommandDirection) -> Void

    func hint(for film: CompanionFilm) -> String {
        let playable = shelf == HomeShelf.resume.rawValue || (film.local == true && film.tvMovieShortcut)
        return libraryAccess && playable ? "按确定查看作品详情，按播放键在 Infuse 打开" : "按确定查看作品详情"
    }
}

extension View {
    @ViewBuilder func tvShelfViewport(_ count: Int, in navigation: TVShelfNavigation?) -> some View {
        if let update = navigation?.viewport, count > 0 {
            self.onGeometryChange(for: TVShelfViewport?.self) { proxy in
                guard let bounds = proxy.bounds(of: .scrollView(axis: .horizontal)),
                      bounds.minX.isFinite, bounds.width.isFinite, bounds.width > 0,
                      proxy.size.width.isFinite, proxy.size.width > 0 else { return nil }
                return TVShelfViewport(offset: bounds.minX, width: bounds.width,
                                       stride: (proxy.size.width + TVShelfViewport.spacing) / CGFloat(count))
            } action: { view in
                if let view { update(view) }
            }
        } else { self }
    }

    @ViewBuilder func tvShelfItem(_ item: TVListFilm, in navigation: TVShelfNavigation?) -> some View {
        if let navigation {
            self.focused(navigation.focus, equals: .item(navigation.shelf, item.id))
                .onMoveCommand { navigation.move(item.id, $0) }
                .tvFilmMenu(navigation.shelf == "related" ? nil : item.film, shelf: navigation.shelf)
                .accessibilityHint(navigation.hint(for: item.film))
        } else { self }
    }
}

/// Each shelf owns its preview. Leaving it for the toolbar or a detail page keeps the last still.
struct TVFilmRows: View {
    static let inlineLimit = 10
    static let spacing: CGFloat = 8

    // In the settled layout exactly one film is expanded. Count back from the
    // bottom so the shelf heading and the expansion in flight don't affect it.
    static func selectedCenter(bottom: CGFloat, following: Int) -> CGFloat {
        bottom - TVFilmBand.expandedHeight / 2 - CGFloat(following) * (TVFilmBand.collapsedHeight + spacing)
    }

    let items: [TVListFilm]
    let identifier: String
    var navigation: TVShelfNavigation? = nil
    let open: (CompanionFilm) -> Void
    @FocusState private var focused: String?
    @State private var selected: String?
    @State private var returnTo: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var entries: some View {
        let active = items.contains(where: { $0.id == selected }) ? selected : items.first?.id
        return ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let expanded = active == item.id
            Button {
                returnTo = item.id
                open(item.film)
            } label: {
                TVFilmBand(item: item, index: index + 1, expanded: expanded)
            }
            .buttonStyle(TVButton(tile: true, zoom: false))
            .overlay(alignment: .bottom) {
                if !expanded {
                    Rectangle().fill(Cinema.line).frame(height: 1)
                        .padding(.horizontal, 24).allowsHitTesting(false)
                }
            }
            .focused($focused, equals: item.id)
            .tvShelfItem(item, in: navigation)
            .accessibilityLabel(filmLine(String(index + 1), item.accessibilityTitle))
            .accessibilityIdentifier(identifier + "." + item.id)
        }
    }

    var body: some View {
        // Short home lists need their first and last focus targets even when
        // arriving from a poster strip after a previous trip through the list.
        Group {
            if navigation != nil, items.count <= Self.inlineLimit {
                VStack(spacing: Self.spacing) { entries }
            } else {
                LazyVStack(spacing: Self.spacing) { entries }
            }
        }
        .focusSection()
        .onAppear {
            guard let returnTo else { return }
            self.returnTo = nil
            if items.contains(where: { $0.id == returnTo }) { focused = returnTo }
        }
        .onChange(of: focused) { _, next in
            guard let next else { return }
            withAnimation(CinemaDisclosure.motion(reduceMotion: reduced)) { selected = next }
        }
    }
}

struct TVFilmBand: View {
    let item: TVListFilm
    let index: Int
    let expanded: Bool
    @State private var hasBackdrop = false
    static let expandedHeight: CGFloat = 248
    static let collapsedHeight: CGFloat = 115
    private var film: CompanionFilm { item.film }

    var body: some View {
        HStack(spacing: 28) {
            Text(String(format: "%02d", index))
                .font(.system(size: expanded ? 46 : 30, weight: expanded ? .semibold : .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(expanded ? Cinema.accent : Cinema.quiet)
                .lineLimit(1).minimumScaleFactor(0.6).frame(width: 79)
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.displayTitle).font(Cinema.heading(47)).lineLimit(item.original == nil ? 2 : 1)
                        .minimumScaleFactor(0.72)
                    if let original = item.original {
                        Text(original).font(.custom("Baskerville-Italic", fixedSize: 30)).lineLimit(1)
                    }
                    Text(item.facts).font(.system(size: 28, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Cinema.ink.opacity(0.8)).lineLimit(1)
                    information
                }.frame(maxWidth: hasBackdrop ? 760 : .infinity, alignment: .leading)
            } else {
                TVArtwork(path: item.poster ?? item.backdrop, size: .thumbnail, posterFallback: item)
                    .frame(width: 66, height: 90).clipShape(.rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 7) {
                    Text(item.displayTitle).font(.system(size: 33, weight: .semibold)).lineLimit(1)
                    Text(filmLine(film.kind, item.season, item.original))
                        .font(.system(size: 26, weight: .medium)).foregroundStyle(Cinema.ink.opacity(0.80)).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                information
                Text(film.released ?? "").font(.system(size: 29, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Cinema.ink.opacity(0.82)).frame(width: 95, alignment: .trailing)
            }
            if expanded && hasBackdrop { Spacer(minLength: 0) }
            Image(systemName: expanded ? "arrow.up.right" : "chevron.right")
                .font(.system(size: expanded ? 27 : 22, weight: .medium))
                .foregroundStyle(expanded ? Color.white : Cinema.quiet)
                .frame(width: 54, height: 54)
                .background(expanded ? Color.black.opacity(0.52) : Color.clear, in: .circle)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Cinema.ink)
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity)
        .frame(height: Self.expandedHeight)
        .background {
            if expanded {
                TVListBackdrop(source: item.pageCover, visible: $hasBackdrop)
                    .mask {
                        LinearGradient(colors: [.clear, .black],
                                       startPoint: UnitPoint(x: 0.35, y: 0.5),
                                       endPoint: UnitPoint(x: 0.59, y: 0.5))
                    }
            } else {
                Cinema.paper
            }
        }
        .animation(nil, value: expanded)
        .frame(height: expanded ? Self.expandedHeight : Self.collapsedHeight)
    }

    @ViewBuilder private var information: some View {
        if !item.status.isEmpty || film.listFormats != nil {
            HStack(spacing: 26) {
                if let marks = film.listFormats {
                    FilmListFormats(formats: marks, detail: true, singleLine: true)
                }
                if !item.status.isEmpty {
                    Text(item.status).font(.system(size: 26, weight: .medium))
                        .foregroundStyle(expanded ? Cinema.accent : Cinema.quiet).lineLimit(1)
                }
            }
        }
    }
}

private struct TVListBackdrop: View {
    let source: CoverSource
    @Binding var visible: Bool
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var scene: StillImage?
    @Environment(\.displayScale) private var scale
    @State private var loaded: StillRequest?

    var body: some View {
        let api = session.api
        let url = TVArtwork.url(for: source.path, baseURL: api.baseURL)
        GeometryReader { proxy in
            let pixels = BackdropSize.pixels(proxy.size, scale: scale, mode: .lineup)
            let request = StillRequest(source: url, pixels: pixels)
            LineupBackdrop(scene: scene, active: scene != nil, width: proxy.size.width)
                .task(id: request) { await load(request) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func load(_ request: StillRequest) async {
        guard request != loaded, request.pixels > 0 else { return }
        if request.source != loaded?.source {
            scene = nil
            visible = false
            loaded = nil
        }
        guard let url = request.source else { return }
        // Avoid loading each intermediate backdrop during a fast remote scroll.
        do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
        let api = session.api
        let posterURL = TVArtwork.url(for: source.poster, baseURL: api.baseURL)
        let alternate = TVArtwork.url(for: source.alternate, baseURL: api.baseURL)
        for candidate in [url, alternate].compactMap({ $0 }) {
            guard !Task.isCancelled else { return }
            let image = await nav.artwork.lineup.backdrop(candidate, poster: posterURL, scale: scale,
                                                         api: api, pixels: request.pixels)
            guard !Task.isCancelled, let image else { continue }
            scene = image
            visible = true
            loaded = request
            return
        }
    }
}
