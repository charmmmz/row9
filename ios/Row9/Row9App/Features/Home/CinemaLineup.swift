import SwiftUI

extension ForYouItem {
    var playbackLink: URL? {
        guard let url = mediaServerURL, let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme), url.host != nil
        else { return nil }
        return url
    }

    var heroPath: String? {
        if let path = backdropPath?.nilIfEmpty { return path }
        guard local, !itemID.isEmpty, ["emby", "jellyfin"].contains(mediaServer?.lowercased()) else {
            return imagePath
        }
        var parts = URLComponents()
        parts.path = "/mediaserver/image"
        parts.queryItems = [
            URLQueryItem(name: "item_id", value: itemID), URLQueryItem(name: "image_type", value: "Backdrop"),
        ]
        return parts.string ?? imagePath
    }

    var lineupNote: String {
        let duration = runtimeMinutes > 0 ? "\(runtimeMinutes) 分钟" : nil
        return [duration, visibleRating?.displayText.nilIfEmpty].compactMap { $0 }.joined(separator: " · ")
    }

    var posterFacts: String { filmLine(year?.nilIfEmpty, visibleRating?.displayText.nilIfEmpty) }

    var programFacts: String {
        let minutes = runtimeMinutes > 0 ? "\(runtimeMinutes) 分钟" : nil
        return [
            year?.nilIfEmpty, minutes, genres.prefix(2).joined(separator: " / ").nilIfEmpty,
            visibleRating?.displayText.nilIfEmpty,
        ].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

private let lineupDuration = 0.22

#if os(iOS)
struct LineupSelection {
    static let previewCount = 5
    let visible: ArraySlice<ForYouItem>
    let current: ForYouItem?

    init(items: [ForYouItem], selection: String?, full: Bool) {
        let visible = items.prefix(full ? items.count : Self.previewCount)
        self.visible = visible
        current = visible.first { $0.key == selection } ?? visible.first
    }
}

struct CinemaLineup: View {
    enum Display {
        case preview(open: (String) -> Void)
        case full(start: String)
    }

    let store: ForYouStore
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let display: Display
    let artwork: LineupArtwork
    var posterDensity: HomeDensity?
    let show: (ForYouItem) -> Void
    @State private var selection: String?

    var body: some View {
        let items = store.lineup
        let lineup = visibleLineup(items)
        VStack(alignment: .leading, spacing: 10) {
            if let message = store.errorMessage {
                Text(message).font(.footnote).foregroundStyle(Cinema.quiet).padding(.horizontal, 18)
            }
            if store.canUndoFeedback {
                Button("撤销隐藏", systemImage: "arrow.uturn.backward") { Task { await store.undoLastFeedback() } }
                    .font(.subheadline).frame(minHeight: 44).padding(.horizontal, 18)
            }
            if let active = lineup.current {
                HStack(spacing: 8) {
                    switch display {
                    case .preview(let open):
                        HomeSectionButton(title: store.lineupTitle) { open(active.key) }
                            .accessibilityLabel("\(store.lineupTitle)，查看全部 \(items.count) 部电影")
                            .accessibilityIdentifier("cinema.all")
                    case .full:
                        Text("电影  ·  共 \(items.count) 部")
                            .font(.subheadline).foregroundStyle(Cinema.quiet)
                    }
                    Spacer(minLength: 4)
                    if posterDensity == nil { controls(active) }
                }
                .padding(.leading, 18).padding(.trailing, 6)
                if let posterDensity {
                    HomeFilmStrip(items: items, density: posterDensity) { item in
                        FilmPosterButton(title: item.headline, year: item.posterFacts, image: item.imagePath,
                                         api: api, baseURL: baseURL, layout: .strip) { show(item) }
                            .accessibilityLabel(filmLine(item.headline, item.programFacts))
                            .overlay(alignment: .topTrailing) {
                                controls(item)
                                    .font(.caption.bold()).dynamicTypeSize(...DynamicTypeSize.xLarge)
                                    .background(.black.opacity(0.65), in: Circle().inset(by: 10))
                            }
                    }
                } else {
                    LineupRows(lineup: lineup, selection: $selection, api: api, baseURL: baseURL,
                               artwork: artwork, identifier: "cinema", show: show)
                }
            } else if !store.canUndoFeedback {
                ContentUnavailableView("暂无推荐影片", systemImage: "film")
            }
        }
    }

    private func visibleLineup(_ items: [ForYouItem]) -> LineupSelection {
        switch display {
        case .preview:
            LineupSelection(items: items, selection: selection, full: false)
        case .full(let start):
            LineupSelection(items: items, selection: selection ?? start, full: true)
        }
    }

    private func controls(_ active: ForYouItem) -> some View {
        Menu {
            if let url = active.playbackLink {
                Link(destination: url) { MediaServerBrandLabel(mediaServer: active.mediaServer) }
            }
            if active.mediaServer?.lowercased() == "emby" {
                let added = store.isInContinueWatching(active)
                Button(added ? "已在继续观看" : "加入继续观看", systemImage: added ? "checkmark" : "text.badge.plus") {
                    Task {
                        store.select(active)
                        guard store.currentCard?.item.key == active.key else { return }
                        await store.addCurrentToContinueWatching()
                    }
                }
                .disabled(added)
            }
            Button("不感兴趣", systemImage: "hand.thumbsdown") {
                Task {
                    store.select(active)
                    guard store.currentCard?.item.key == active.key else { return }
                    await store.hideCurrent()
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("影片操作，\(active.headline)")
        .disabled(store.isSendingFeedback || store.isAddingToContinue || store.isLoading)
        .foregroundStyle(posterDensity == nil ? Cinema.quiet : .white)
    }
}

struct HomeSectionFilms: View {
    enum Source {
        case continueWatching([ForYouItem])
        case festival(WeeklyFestival, start: String)

        func lineup(selection: String?, preview: Bool = false) -> LineupSelection {
            switch self {
            case .continueWatching(let items):
                LineupSelection(items: items, selection: selection, full: !preview)
            case .festival(let festival, let start):
                LineupSelection(items: festival.films, selection: selection ?? start, full: true)
            }
        }
    }

    let source: Source
    var preview = false
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let artwork: LineupArtwork
    let show: (MediaDetailItem) -> Void
    @State private var selection: String?

    var body: some View {
        let lineup = source.lineup(selection: selection, preview: preview)
        VStack(alignment: .leading, spacing: 10) {
            if !preview {
                HStack {
                    if case .festival(let festival, _) = source { Text(festival.label) }
                    Text("共 \(lineup.visible.count) 部")
                }
                .font(.subheadline).foregroundStyle(Cinema.quiet).padding(.horizontal, 18)
            }
            LineupRows(lineup: lineup, selection: $selection, api: api, baseURL: baseURL,
                       artwork: artwork, identifier: showsProgress ? "continue" : "festival",
                       showsProgress: showsProgress, show: { show($0.resumeDetailItem) })
        }
    }

    private var showsProgress: Bool {
        if case .continueWatching = source { return true }
        return false
    }
}

struct LineupRows: View {
    let lineup: LineupSelection
    @Binding var selection: String?
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let artwork: LineupArtwork
    let identifier: String
    var showsProgress = false
    let show: (ForYouItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(lineup.visible.enumerated()), id: \.element.key) { offset, item in
                let selected = lineup.current?.key == item.key
                let progress = min(100, max(0, item.progressPercent))
                LineupPreviewRow(item: .library(item), number: offset + 1, active: selected,
                                 followsActive: offset > 0 && lineup.visible[offset - 1].key == lineup.current?.key,
                                 api: api, baseURL: baseURL, artwork: artwork,
                                 expand: { selection = item.key }, open: { show(item) })
                    .overlay(alignment: .bottom) {
                        if showsProgress && progress > 0 {
                            ProgressView(value: progress, total: 100)
                                .tint(Cinema.vermilion).padding(.horizontal, 18)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel([String(offset + 1), item.headline, item.secondTitle,
                                         selected ? item.programFacts : item.year,
                                         showsProgress && progress > 0 ? "已看 \(Int(progress))%" : nil]
                        .compactMap { $0 }.joined(separator: "，"))
                    .accessibilityIdentifier("\(identifier).row.\(offset + 1)")
            }
        }
    }
}

struct LineupPreviewRow: View {
    enum Item {
        case library(ForYouItem)
        case explore(HomePosterItem, source: String)

        var paths: (poster: String?, scene: String?) {
            switch self {
            case .library(let film): (film.imagePath, film.heroPath)
            case .explore(let film, _): (film.posterPath, film.backdropPath)
            }
        }
    }

    let item: Item
    let number: Int?
    let active: Bool
    var followsActive = false
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let artwork: LineupArtwork
    let expand: () -> Void
    let open: () -> Void
    @Environment(\.displayScale) private var scale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ScaledMetric(relativeTo: .body) private var expandedHeight = 94.0
    @ScaledMetric(relativeTo: .body) private var rowHeight = 66.0
    @State private var poster: CGImage?
    @State private var scene: StillImage?
    @State private var loadedScene: URL?

    var body: some View {
        let paths = item.paths
        let posterURL = HomeImageURLResolver.resolvedURL(path: paths.poster, baseURL: baseURL)
        let sceneURL = HomeImageURLResolver.resolvedURL(path: paths.scene, baseURL: baseURL)
        Button {
            if active { open() }
            else { withAnimation(reduced ? nil : .easeInOut(duration: lineupDuration)) { expand() } }
        } label: {
            // Keep the inner layout at its final size. Only the outer clip changes height.
            GeometryReader { proxy in
                let width = proxy.size.width
                // The trailing inset, chevron and spacing already reserve 44 points.
                let titleInset = max(0, width * 0.48 - 44)
                HStack(spacing: 11) {
                    if let number {
                        Text(String(format: "%02d", number)).font(.custom("Baskerville-Italic", fixedSize: 19))
                            .foregroundStyle(active ? Cinema.accent : Cinema.quiet).fixedSize().frame(minWidth: 23)
                    }
                    // Each title stays at its own origin, even while the other layout fades away.
                    ZStack(alignment: .leading) {
                        HStack(spacing: 11) {
                            portrait
                            titles(expanded: false, wide: width >= 610)
                            if !typeSize.isAccessibilitySize {
                                year.font(.caption).monospacedDigit().fixedSize()
                            }
                        }
                        .opacity(active ? 0 : 1)
                        .accessibilityHidden(active)
                        .animation(layerFade(appearing: !active), value: active)

                        titles(expanded: true, wide: width >= 610)
                            .padding(.trailing, typeSize.isAccessibilitySize ? 0 : titleInset)
                            .opacity(active ? 1 : 0)
                            .accessibilityHidden(!active)
                            .animation(layerFade(appearing: active), value: active)
                    }
                    Image(systemName: active ? "arrow.up.right" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 15)
                        .foregroundStyle(active && !typeSize.isAccessibilitySize ? .white : Cinema.quiet)
                        .shadow(color: active ? .black.opacity(0.7) : .clear, radius: 2)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 18)
                .frame(width: width, height: expandedHeight)
                .background {
                    let size = CGSize(width: width, height: expandedHeight)
                    let photo = LineupLayout(size: size, ratio: 16 / 9, region: nil).frame.size
                    let pixels = active ? BackdropSize.pixels(photo, scale: scale, mode: .lineup) : 0
                    LineupBackdrop(scene: scene, active: active, width: width)
                        .task(id: StillRequest(source: sceneURL, pixels: pixels), priority: .utility) {
                            if loadedScene != sceneURL { scene = nil }
                            guard pixels > 0, let sceneURL else { return }
                            if case .explore = item {
                                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                            }
                            let image = await artwork.backdrop(sceneURL, poster: posterURL, scale: scale,
                                                               api: api, pixels: pixels)
                            guard !Task.isCancelled, let image else { return }
                            scene = image
                            loadedScene = sceneURL
                        }
                }
            }
            .frame(height: expandedHeight)
            .animation(nil, value: active)
            .frame(height: active ? expandedHeight : max(56, rowHeight))
            .clipped().contentShape(Rectangle())
            .overlay(alignment: .top) {
                if !active && !followsActive {
                    Rectangle().fill(Cinema.line).frame(height: 1 / scale).padding(.horizontal, 18)
                }
            }
        }
        .foregroundStyle(Cinema.quiet).buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint(active ? "查看影片详情" : "展开影片")
        .onDisappear {
            guard case .explore = item else { return }
            poster = nil
            scene = nil
        }
        .task(id: posterURL) {
            poster = nil
            let image = await artwork.thumbnail(posterURL, size: 100, scale: scale, api: api)
            if !Task.isCancelled { poster = image }
        }
    }

    private func layerFade(appearing: Bool) -> Animation? {
        guard !reduced else { return nil }
        let out = lineupDuration * 0.4
        return appearing ? .easeOut(duration: lineupDuration - out).delay(out) : .easeIn(duration: out)
    }

    @ViewBuilder private var year: some View {
        switch item {
        case .library(let film): Text(film.year ?? "")
        case .explore(let film, _): ExploreYear(item: film)
        }
    }

    private func titles(expanded: Bool, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                switch item {
                case .library(let film): Text(film.headline)
                case .explore(let film, _): ExploreTitle(item: film)
                }
            }
            .font(.body.weight(.semibold)).lineLimit(2).foregroundStyle(Cinema.ink)
            .multilineTextAlignment(.leading)

            switch item {
            case .library(let film):
                if let original = film.secondTitle, !typeSize.isAccessibilitySize {
                    Text(original).font(.custom("Baskerville-Italic", size: 14, relativeTo: .subheadline))
                        .lineLimit(1)
                } else if !expanded && !film.lineupNote.isEmpty && !typeSize.isAccessibilitySize {
                    Text(film.lineupNote).font(.caption).lineLimit(1)
                }
                if expanded {
                    let facts = [film.year?.nilIfEmpty, film.genres.first?.nilIfEmpty,
                                 film.runtimeMinutes > 0 ? "\(film.runtimeMinutes) 分钟" : nil]
                        .compactMap { $0 }.joined(separator: " · ")
                    Text(wide ? film.programFacts : facts)
                        .font(.caption).lineLimit(typeSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.8)
                }
            case .explore(let film, let source):
                HStack(spacing: 10) {
                    if expanded || typeSize.isAccessibilitySize { year }
                    ExploreScore(item: film, source: source)
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var portrait: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Cinema.wash)
            if let poster {
                Image(decorative: poster, scale: scale).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.caption).foregroundStyle(Cinema.quiet)
            }
        }
        .frame(width: 32, height: 46).clipShape(RoundedRectangle(cornerRadius: 4))
        .rotationEffect(.degrees(-4))
        .accessibilityHidden(true)
    }
}

#endif

#if os(iOS) || os(tvOS)
struct LineupBackdrop: View {
    let scene: StillImage?
    let active: Bool
    let width: CGFloat
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var fade: Animation? { reduced ? nil : .easeOut(duration: lineupDuration) }

    var body: some View {
        ZStack {
            if active {
                LinearGradient(colors: [Cinema.wash, Cinema.quiet], startPoint: .leading, endPoint: .trailing)
                    .overlay {
                        if let scene {
                            FramedStill(scene, mode: .lineup).transition(.opacity)
                        }
                    }
                    .animation(fade, value: scene != nil)
                    .overlay {
                        LinearGradient(colors: [.clear, .black.opacity(0.45)],
                                       startPoint: UnitPoint(x: 0.89, y: 0.5), endPoint: .trailing)
                    }
                    .mask { LineupLayout.gradient(width: width) }
                    .opacity(typeSize.isAccessibilitySize ? 0.18 : 1)
                    .transition(.opacity)
            }
        }
        .animation(fade, value: active)
        .accessibilityHidden(true)
    }
}

// Scoped to the current home screen so navigation can reuse decoded images without sharing across accounts.
@MainActor
final class LineupArtwork {
    private let images = NSCache<NSString, StillImage>()
    private var pending: [String: (task: Task<StillImage?, Never>, readers: Set<UUID>)] = [:]

    init() {
        images.totalCostLimit = 24 * 1024 * 1024
    }

    func backdrop(_ url: URL?, poster: URL?, scale: CGFloat, api: any AuthenticatedImageAPI,
                  pixels: Int? = nil) async -> StillImage? {
        guard let url, url != poster else { return nil }
        // Speculative loads stay small. Visible banners provide their own pixel budget.
        let budget = pixels ?? min(780, Int(420 * scale))
        guard budget > 0 else { return nil }
        let base = budget <= 780 ? Self.previewURL(url) : url
        for source in BackdropSize.sources(base, pixels: budget) {
            guard !Task.isCancelled else { return nil }
            if let image = await load(source, pixels: budget, api: api, framed: true),
               image.pixels.width > image.pixels.height { return image }
        }
        return nil
    }

    static func previewURL(_ url: URL) -> URL {
        guard url.path == "/tmdb/image",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.count == 1, items[0].name == "url",
              let target = items[0].value, !target.contains("?"), !target.contains("#"),
              target.contains("/t/p/original/") || target.contains("/t/p/w1280/") else { return url }
        parts.queryItems = items + [URLQueryItem(name: "size", value: "w780")]
        return parts.url ?? url
    }

    func thumbnail(_ url: URL?, size: CGFloat, scale: CGFloat, api: any AuthenticatedImageAPI) async -> CGImage? {
        await load(url, pixels: Int(size * scale), api: api, framed: false)?.pixels
    }

    private func load(_ url: URL?, pixels: Int,
                      api: any AuthenticatedImageAPI, framed: Bool) async -> StillImage? {
        guard let url, !Task.isCancelled else { return nil }
        let key = "\(framed):\(pixels):\(url.absoluteString)"
        if let image = images.object(forKey: key as NSString),
           !framed || Date().timeIntervalSince(image.created) < (image.region == nil ? 30 : 300) {
            return image
        }

        // A speculative load can become a visible row before the transfer finishes.
        let reader = UUID()
        let task: Task<StillImage?, Never>
        if let flight = pending[key] {
            task = flight.task
            pending[key]?.readers.insert(reader)
        } else {
            task = Task {
                guard !Task.isCancelled else { return nil }
                let response: StillResponse
                do {
                    if framed { response = try await api.fetchFramedImage(from: url, portrait: false) }
                    else { response = StillResponse(try await api.fetchAuthenticatedImage(from: url)) }
                } catch { return nil }
                guard !Task.isCancelled,
                      let pixels = await StillImage.decode(response.data, maxPixels: pixels) else { return nil }
                return StillImage(pixels, region: response.region)
            }
            pending[key] = (task, [reader])
        }
        return await withTaskCancellationHandler {
            defer { release(reader, key: key) }
            guard let image = await task.value, !Task.isCancelled else { return nil }
            images.setObject(image, forKey: key as NSString, cost: image.pixels.bytesPerRow * image.pixels.height)
            return image
        } onCancel: {
            Task { @MainActor in self.release(reader, key: key) }
        }
    }

    private func release(_ reader: UUID, key: String) {
        guard pending[key]?.readers.remove(reader) != nil, pending[key]?.readers.isEmpty == true else { return }
        pending.removeValue(forKey: key)?.task.cancel()
    }
}

#endif

#if os(iOS)
struct LineupPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeSectionTitle(title: "片库精选").frame(minHeight: 44)
            VStack(spacing: 0) {
                ForEach(0..<5) { index in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 4).frame(width: 32, height: 46)
                        Capsule().frame(width: index.isMultiple(of: 2) ? 112 : 156, height: 10)
                    }
                    .foregroundStyle(Cinema.wash).frame(height: index == 0 ? 94 : 66)
                }
            }.padding(.leading, 34)
        }
        .padding(.horizontal, 18)
        .redacted(reason: .placeholder)
        .accessibilityElement(children: .ignore).accessibilityLabel("正在加载片单")
    }
}

struct LineupRow: View {
    let item: ForYouItem
    let number: Int
    let active: Bool
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Text(String(format: "%02d", number)).font(.custom("Baskerville-Italic", size: 18))
                    .foregroundStyle(active ? Cinema.accent : Cinema.quiet).fixedSize().frame(minWidth: 23)
                HomeAuthenticatedRemoteImage(path: item.imagePath, baseURL: baseURL, api: api)
                    .frame(width: 36, height: 51)
                    .clipShape(RoundedRectangle(cornerRadius: 4)).rotationEffect(.degrees(active ? -4 : 0))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.headline).font(.body.weight(.semibold)).lineLimit(2)
                    if let original = item.secondTitle {
                        Text(original).font(.custom("Baskerville-Italic", size: 16, relativeTo: .subheadline))
                            .foregroundStyle(Cinema.quiet).lineLimit(1)
                    } else if !item.lineupNote.isEmpty {
                        Text(item.lineupNote).font(.caption).foregroundStyle(Cinema.quiet).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(item.year ?? "").font(.caption).monospacedDigit().fixedSize()
                Image(systemName: active ? "checkmark" : "chevron.right").font(.caption).fixedSize()
            }
            .foregroundStyle(active ? Cinema.accent : Cinema.ink)
            .padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint("选中影片")
    }
}

struct ContinueRail: View {
    let items: [ForYouItem]
    var density = HomeDensity.standard
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let openAll: () -> Void
    let show: (MediaDetailItem) -> Void

    var body: some View {
        let width = (density.width * 1.7).rounded()
        VStack(alignment: .leading, spacing: 12) {
            HomeSectionButton(title: "继续观看", action: openAll)
                .accessibilityIdentifier("continue.all")
                .padding(.horizontal, 18)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(items) { item in
                        Button {
                            show(item.resumeDetailItem)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HomeAuthenticatedRemoteImage(
                                    path: item.heroPath, baseURL: baseURL, api: api,
                                    fallbackPath: item.imagePath, isBackdrop: item.heroPath != item.imagePath
                                )
                                .frame(width: width, height: width * 9 / 16).clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .bottom) {
                                    ProgressView(value: min(100, max(0, item.progressPercent)), total: 100)
                                        .tint(Cinema.vermilion).padding(.horizontal, 10).padding(.bottom, 7)
                                }
                                Text(item.headline).font(.subheadline.weight(.semibold)).lineLimit(1)
                            }.frame(width: width, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("查看影片详情")
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 18, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
        }
    }
}
#endif
