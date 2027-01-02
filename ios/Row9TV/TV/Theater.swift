import SwiftUI

enum TVMotion {
    static func focus(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.10) }
    static func press(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.07) }
    static func change(_ reduced: Bool) -> Animation? { reduced ? nil : .easeInOut(duration: 0.20) }
}

extension View {
    func tvPageButton() -> some View {
        anchorPreference(key: TVPageButtons.self, value: .bounds) { [$0] }
    }

    func tvPage() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Cinema.paper.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
    }
}

struct TVBrand: View {
    let width: CGFloat
    var body: some View {
        Image("Row9Wordmark").resizable().scaledToFit().frame(width: width).accessibilityLabel("Row 9")
    }
}

// Keep the selected value visible when the remote is focused elsewhere.
private struct TVSelectionMark: View {
    let focused: Bool

    var body: some View {
        Capsule().fill(Cinema.accent)
            .environment(\.colorScheme, focused ? .light : .dark)
            .frame(width: 32, height: 5).padding(.bottom, 5)
            .accessibilityHidden(true)
    }
}

struct TVSegmentButton: ButtonStyle {
    let selected: Bool
    var selectionAnimation: Namespace.ID?

    func makeBody(configuration: Configuration) -> some View {
        Face(selected: selected, selectionAnimation: selectionAnimation, configuration: configuration)
    }

    private struct Face: View {
        let selected: Bool
        let selectionAnimation: Namespace.ID?
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduced

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
                .background(focused ? Cinema.ink : selected ? Cinema.wash : .clear, in: .capsule)
                .overlay(alignment: .bottom) {
                    if selected {
                        if let selectionAnimation {
                            TVSelectionMark(focused: focused).matchedGeometryEffect(id: "page", in: selectionAnimation)
                        } else {
                            TVSelectionMark(focused: focused)
                        }
                    }
                }
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .animation(TVMotion.focus(reduced), value: focused)
                .animation(TVMotion.press(reduced), value: configuration.isPressed)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

struct TVButton: ButtonStyle {
    var selected = false
    var tile = false
    var zoom = true
    var restingFill = Cinema.surface

    func makeBody(configuration: Configuration) -> some View {
        Face(selected: selected, tile: tile, zoom: zoom, restingFill: restingFill, configuration: configuration)
    }

    private struct Face: View {
        let selected, tile, zoom: Bool
        let restingFill: Color
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var fill: Color {
            if focused && !tile { return Cinema.ink }
            if selected { return Cinema.wash }
            return focused ? Cinema.surface : restingFill
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: tile ? 24 : 50, style: .continuous)
            let pressed = configuration.isPressed
            configuration.label
                .font(.system(size: 28, weight: .medium))
                .padding(.horizontal, tile ? 0 : 27)
                .padding(.vertical, tile ? 0 : 17)
                .foregroundStyle(focused && !tile ? Cinema.paper : (tile && selected ? Cinema.accent : Cinema.ink))
                .background(fill, in: shape)
                .clipShape(shape)
                .contentShape(shape)
                .overlay {
                    if tile {
                        shape.strokeBorder(focused ? Cinema.paper.opacity(0.8) : .clear, lineWidth: 7)
                    }
                    shape.strokeBorder(focused ? Cinema.ink : (tile && selected ? Cinema.accent : .clear),
                                       lineWidth: focused ? 5 : 2)
                }
                .overlay(alignment: .bottom) {
                    if selected && !tile { TVSelectionMark(focused: focused) }
                }
                .shadow(color: .black.opacity(focused && zoom ? 0.17 : 0), radius: 12, y: 6)
                .scaleEffect(!zoom || reduceMotion ? 1 : pressed ? 0.985 : focused ? 1.025 : 1)
                .opacity(!enabled ? 0.45 : pressed ? 0.78 : 1)
                .animation(TVMotion.focus(reduceMotion), value: focused)
                .animation(TVMotion.press(reduceMotion), value: pressed)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

// The card draws its own focus state. Keep cropped artwork inside its accessible bounds.
struct TVMediaButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape([.interaction, .accessibility], Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct TVPagedScrollView<Content: View>: View {
    let label: String
    let inset: CGFloat
    @ViewBuilder let content: Content
    @State private var viewport: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .backgroundPreferenceValue(TVPageButtons.self) { buttons in
                    GeometryReader { proxy in
                        let pages = TVPageButtons.pages(height: proxy.size.height, viewport: viewport,
                                                        buttons: buttons.map { proxy[$0] })
                        ForEach(pages.indices, id: \.self) { index in
                            let page = pages[index]
                            TVReadOnlyPage(label: label).frame(height: page.upperBound - page.lowerBound)
                                .offset(y: page.lowerBound)
                        }
                    }
                }
                .padding(.vertical, inset)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 - 2 * inset }
    }
}

// tvOS scrolls to focus targets. Span long stretches without buttons by page,
// keeping individual read-only rows out of the remote's focus path.
struct TVPageButtons: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }

    static func pages(height: CGFloat, viewport: CGFloat, buttons: [CGRect]) -> [Range<CGFloat>] {
        guard viewport > 0, height > viewport else { return [] }
        // Leave a quarter screen of context when paging through rows.
        let step = viewport * 0.75
        var start: CGFloat = 0
        var pages = [Range<CGFloat>]()
        for button in buttons {
            while button.minY - start > step {
                pages.append(start..<(start + step))
                start += step
            }
            start = button.maxY
        }
        // No next button can scroll the trailing text into view. Divide it evenly
        // so the last focus target is never just a few pixels tall.
        if height > start {
            let count = Int(ceil((height - start) / step))
            let length = (height - start) / CGFloat(count)
            for index in 0..<count {
                let top = start + CGFloat(index) * length
                pages.append(top..<(top + length))
            }
        }
        return pages
    }
}

private struct TVReadOnlyPage: View {
    let label: String
    @FocusState private var focused: Bool

    var body: some View {
        Capsule().fill(focused ? Cinema.accent : Color.clear).frame(width: 4)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
            .focusable().focused($focused)
            .accessibilityLabel(label)
    }
}

struct TVHeading: View {
    let title: String
    var note: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 26) {
            Text(title).font(Cinema.heading(46)).lineLimit(1)
            Spacer()
            if let note, !note.isEmpty { Text(note).font(.system(size: 27)).foregroundStyle(Cinema.quiet).lineLimit(1) }
        }
    }
}

struct TVMessage: View {
    let text: String
    var action = "重试"
    var retry: (() -> Void)?
    var body: some View {
        VStack(spacing: 30) {
            Text(text).multilineTextAlignment(.center).foregroundStyle(Cinema.quiet)
            if let retry { Button(action, action: retry).buttonStyle(TVButton()) }
        }.frame(maxWidth: .infinity, minHeight: 200)
    }
}

// Images live only in the authenticated workspace. Downsample before presenting a shelf of posters.
@MainActor
final class TVArtworkCache {
    let cards = CoverArtwork(countLimit: 200)
    let lineup = LineupArtwork()
}

extension View {
    // Avoid separate requests from a lazy row, the next selection and the background fallback.
    // Only prefetch known same-origin movie artwork. No metadata or file lookups.
    func prefetchPosters(_ paths: [String?], cache: CoverArtwork, api: NastoolAPIClient) -> some View {
        let assets = TVArtwork.candidates(paths, baseURL: api.baseURL,
                                          pixels: TVArtwork.Size.thumbnail.rawValue, wide: false)
            .filter { $0.canPreload(from: api.baseURL) }
        return task(id: assets, priority: .utility) {
            guard !assets.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            var remaining = 2
            for asset in assets where cache.cached(asset) == nil {
                guard !Task.isCancelled, remaining > 0 else { break }
                _ = await cache.load(asset, api: api, preload: true)
                remaining -= 1
            }
        }
    }
}

struct TVArtwork: View {
    enum Size: Int {
        case thumbnail = 180, card = 720, large = 1920

        func pixels(in box: CGSize, scale: CGFloat) -> Int {
            guard box.width > 0, box.height > 0 else { return 0 }
            guard box.width > box.height else { return rawValue }
            if self == .thumbnail { return scale > 1 ? 320 : rawValue }
            return BackdropSize.pixels(box, scale: scale)
        }
    }

    let path: String?
    var size: Size = .card
    var initials: String?
    var previewPath: String?
    var posterFallback: TVListFilm?
    var backdropFallback: TVListFilm?
    var alternatePath: String?
    var onFailure: ((String) -> Void)?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.displayScale) private var scale
    @State private var loaded: (assets: [CoverRequest.Asset], image: StillImage?)?

    static func url(for path: String?, baseURL: URL) -> URL? {
        guard let url = HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    // Try another real image for the same work before showing an initial or a placeholder.
    static func candidates(_ paths: [String?], baseURL: URL, pixels: Int, wide: Bool) -> [CoverRequest.Asset] {
        guard pixels > 0 else { return [] }
        var seen = Set<URL>()
        return paths.compactMap { url(for: $0?.filmText, baseURL: baseURL) }
            .flatMap { wide ? BackdropSize.sources($0, pixels: pixels) : [$0] }
            .filter { seen.insert($0).inserted }
            .map { CoverRequest.Asset(url: $0, pixels: pixels, framed: false) }
    }

    private func preview(_ path: String?) -> StillImage? {
        guard let url = Self.url(for: path, baseURL: session.api.baseURL) else { return nil }
        let cards = nav.artwork.cards
        if size == .large, let card = cards.cached(.init(url: url, pixels: Size.card.rawValue, framed: false)) {
            return card
        }
        return cards.cached(.init(url: url, pixels: Size.thumbnail.rawValue, framed: false))
    }

    var body: some View {
        GeometryReader { box in
            let pixels = size.pixels(in: box.size, scale: scale)
            let wide = size != .thumbnail && box.size.width > box.size.height
            let item = posterFallback ?? backdropFallback
            let paths = [path, alternatePath, item?.backdrop, item?.film.backdrop, item?.poster, previewPath]
            let assets = Self.candidates(paths, baseURL: session.api.baseURL, pixels: pixels, wide: wide)
            let cache = size == .large ? session.covers : nav.artwork.cards
            let resolved = loaded?.assets == assets
            let hit = assets.first.flatMap(cache.cached)
            let image = hit ?? (resolved ? loaded?.image : nil) ?? preview(previewPath)
            ZStack {
                if let image {
                    Image(decorative: image.pixels, scale: 1).resizable().scaledToFill()
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                } else if !resolved && !assets.isEmpty {
                    Cinema.wash
                } else if let backdropFallback {
                    // The title is already drawn over this background.
                    backdropFallback.missingArtwork
                } else if previewPath != nil {
                    Cinema.wash
                } else if let posterFallback {
                    TVMissingPoster(item: posterFallback, width: min(box.size.width, box.size.height))
                } else if let initials {
                    ZStack {
                        Cinema.wash
                        Text(initials).font(Cinema.heading(box.size.width * 0.38)).foregroundStyle(Cinema.ink.opacity(0.80))
                    }
                } else {
                    Image("Row9Horizon").resizable().scaledToFill()
                }
            }
            .frame(width: box.size.width, height: box.size.height)
            .clipped()
            .animation(TVMotion.focus(reduced), value: image.map(ObjectIdentifier.init))
            .task(id: assets) {
                guard pixels > 0, !resolved else { return }
                if let hit { loaded = (assets, hit); return }
                if previewPath != nil && size == .large {
                    do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                }
                let result = await cache.firstAvailable(assets, api: session.api)
                guard !Task.isCancelled else { return }
                loaded = (assets, result)
                if result == nil, let path { onFailure?(path) }
            }
        }
        .accessibilityHidden(true)
    }
}

private extension TVListFilm {
    var missingArtwork: LinearGradient {
        // Keep neighboring covers distinct, including numbered sequels with the same prefix.
        let colors = [Color(red: 0.30, green: 0.17, blue: 0.15), Color(red: 0.13, green: 0.23, blue: 0.28),
                      Color(red: 0.25, green: 0.21, blue: 0.31), Color(red: 0.14, green: 0.25, blue: 0.22)]
        let index = id.utf8.reduce(0) { ($0 + Int($1)) % colors.count }
        return LinearGradient(colors: [colors[index], .black.opacity(0.92)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct TVMissingPoster: View {
    let item: TVListFilm
    let width: CGFloat

    var body: some View {
        ZStack {
            item.missingArtwork
            VStack(spacing: width * 0.08) {
                Text(item.coverTitle).font(Cinema.heading(width * 0.155))
                    .lineLimit(2).minimumScaleFactor(0.55).multilineTextAlignment(.center)
                if let year = item.film.released, width > 100 {
                    Text(year).font(.custom("Baskerville", fixedSize: width * 0.13)).foregroundStyle(.white.opacity(0.74))
                }
            }.foregroundStyle(.white).padding(.horizontal, width * 0.09)
        }
    }
}

struct TVCover: View {
    let title: String
    var path: String?
    var note: String?
    var overview: String?
    var formats: FilmFormats?
    var height: CGFloat = 494
    var film: CompanionFilm?
    @Environment(CompanionSession.self) private var session

    @State private var mark: (key: String, image: UIImage)?

    var body: some View {
        let source = CoverSource(film: film, path: path, poster: film?.image, session: session)
        let logo = source.target.flatMap { target in
            mark?.key == target.key ? mark?.image : session.filmLogos.cached(target.key)
        }
        ZStack(alignment: .bottomLeading) {
            TVArtwork(path: path, size: .large, backdropFallback: film.map { TVListFilm(film: $0) })
            LinearGradient(colors: [.clear, .black.opacity(0.32), .black.opacity(0.93)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 19) {
                TVTitleMark(logo: logo) {
                    Text(title).font(Cinema.heading(55)).minimumScaleFactor(0.7).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityRepresentation { Text(title).accessibilityAddTraits(.isHeader) }
                if let note, !note.isEmpty { Text(note).font(.system(size: 29)).lineLimit(2) }
                if let overview, !overview.isEmpty {
                    Text(overview).font(.system(size: 26)).lineSpacing(6).lineLimit(3)
                }
                if let formats, !formats.isEmpty { FilmListFormats(formats: formats, detail: true) }
            }
            .padding(38).foregroundStyle(.white)
        }.frame(height: height).clipShape(.rect(cornerRadius: 32))
        .task(id: source.target) {
            guard let target = source.target else { return }
            let cache = session.filmLogos
            let image = await cache.taskLogo(target, using: session.api)
            guard !Task.isCancelled, session.filmLogos === cache else { return }
            mark = image.map { (target.key, $0) }
        }
    }
}

struct TVFilmCard: View {
    let film: CompanionFilm
    var caption: String? = nil
    var progress: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TVArtwork(path: film.art ?? film.image, posterFallback: TVListFilm(film: film))
                .frame(height: 202)
                .overlay(alignment: .bottom) {
                    if let progress, progress.isFinite, progress > 0 {
                        GeometryReader { proxy in
                            Rectangle().fill(Cinema.vermilion)
                                .frame(width: proxy.size.width * min(1, progress / 100))
                        }.frame(height: 8).background(.black.opacity(0.6))
                    }
                }
            VStack(alignment: .leading, spacing: 9) {
                Text(film.title).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                if let caption {
                    Text(caption).font(.system(size: 25)).foregroundStyle(Cinema.quiet).lineLimit(1)
                } else if let marks = film.listFormats {
                    FilmListFormats(formats: marks, detail: true, singleLine: true)
                } else {
                    Text(filmLine(film.released, film.kind, film.local == true ? "已入库" : film.task?.summary))
                        .font(.system(size: 25)).foregroundStyle(Cinema.quiet).lineLimit(1)
                }
            }.padding(.horizontal, 22).frame(height: 110, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The artwork, title and short caption form one remote target. Only the cover lifts on focus.
struct TVPoster: View {
    let item: TVListFilm
    enum Caption { case summary, filmography, year }
    var caption: Caption = .summary
    let open: (CompanionFilm) -> Void
    private var film: CompanionFilm { item.film }
    @FocusState private var focused: Bool
    @State private var returning = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button {
            returning = true
            open(film)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                TVArtwork(path: item.poster ?? item.backdrop, posterFallback: item)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(focused ? Cinema.paper : .clear, lineWidth: 8))
                    .overlay(shape.strokeBorder(focused ? Cinema.ink : Cinema.line, lineWidth: focused ? 6 : 1))
                    .shadow(color: .black.opacity(focused ? 0.26 : 0), radius: 12, y: 7)
                    .tvCardTilt(focused: focused)
                    .scaleEffect(focused && !reduced ? 1.036 : 1)
                    .animation(TVMotion.focus(reduced), value: focused)
                Text(item.displayTitle).font(.system(size: 29, weight: .semibold)).lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(focused ? Cinema.accent : Cinema.ink).padding(.top, 18)
                if caption != .summary {
                    let role = caption == .filmography ? film.role?.components(separatedBy: " / ").first : nil
                    Text(filmLine(film.released, role))
                        .font(.system(size: 24)).foregroundStyle(Cinema.quiet)
                        .lineLimit(1).minimumScaleFactor(0.85).padding(.top, 7)
                } else {
                    Text(filmLine(item.editions != nil && item.season != nil ? nil : film.released,
                                  item.season ?? (item.editions == nil ? film.kind : nil),
                                  item.editions ?? item.program?.visibleRating?.displayText ?? film.rating?.displayText))
                        .font(.system(size: 24)).foregroundStyle(Cinema.quiet).lineLimit(1).padding(.top, 7)
                    if let marks = film.listFormats {
                        FilmListFormats(formats: marks)
                    } else if item.program == nil, item.editions == nil, !item.status.isEmpty {
                        Text(item.status).font(.system(size: 24)).foregroundStyle(Cinema.quiet).lineLimit(1)
                            .padding(.top, 7)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(TVPosterStyle()).focused($focused)
        .onAppear {
            if returning { focused = true; returning = false }
        }
        .accessibilityLabel(caption == .filmography ? filmLine(item.displayTitle, film.released, film.role) : item.accessibilityTitle)
        .accessibilityHint("按确定查看作品详情")
    }
}

private struct TVPosterStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
            .animation(TVMotion.press(reduced), value: configuration.isPressed)
    }
}

struct TVShelf: View {
    let title: String
    let films: [CompanionFilm]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TVDetailHeading(title: title)
            TVFilmStrip(items: films.map { TVListFilm(film: $0) })
        }
    }
}

struct TVFilmStrip: View {
    let items: [TVListFilm]
    var resume = false
    var identifier = "related"
    var fillFive = false
    var navigation: TVShelfNavigation? = nil
    @Environment(TVNavigation.self) private var nav
    @FocusState private var focused: String?
    @State private var returnTo: String?

    private var cards: some View {
        ForEach(items) { item in
            if resume {
                Button {
                    returnTo = item.id
                    nav.push(.detail(item.film))
                } label: {
                    TVFilmCard(film: item.film, caption: filmLine(item.season, item.status),
                               progress: item.program?.progressPercent).frame(width: 392)
                }.buttonStyle(TVButton(tile: true))
                .tvCardTilt(focused: focused == item.id, radius: 24)
                .focused($focused, equals: item.id)
                .tvShelfItem(item, in: navigation)
                .accessibilityLabel(item.accessibilityTitle)
                .accessibilityIdentifier("resume." + item.id)
            } else {
                TVPoster(item: item) { nav.push(.detail($0)) }
                    .tvShelfItem(item, in: navigation)
                    .containerRelativeFrame(.horizontal) { width, _ in
                        fillFive ? (width - 4 * TVShelfViewport.spacing) / 5 : 252
                    }
                    .accessibilityIdentifier("poster." + identifier + "." + item.id)
            }
        }
    }

    var body: some View {
        Group {
            if let viewport = navigation?.viewport, !items.isEmpty,
               resume ? items.count <= 4 : !fillFive && items.count <= 5 {
                // These cards fit on screen. Keep all the targets of a short home
                // shelf mounted, including when the previous shelf is wider.
                HStack(alignment: .top, spacing: TVShelfViewport.spacing) { cards }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        guard width > 0 else { return }
                        viewport(TVShelfViewport(offset: 0, width: width,
                                                 stride: (width + TVShelfViewport.spacing) / CGFloat(items.count)))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal) {
                    Group {
                        // A festival can have up to six films. Keep both ends
                        // available as focus targets even in the five-wide layout.
                        if navigation?.viewport != nil, items.count <= 6 {
                            HStack(alignment: .top, spacing: TVShelfViewport.spacing) { cards }
                        } else {
                            LazyHStack(alignment: .top, spacing: TVShelfViewport.spacing) { cards }
                        }
                    }
                    .tvShelfViewport(items.count, in: navigation)
                    .padding(.vertical, 10)
                }.scrollClipDisabled()
            }
        }
        .focusSection()
        .onAppear {
            guard let returnTo else { return }
            self.returnTo = nil
            if items.contains(where: { $0.id == returnTo }) { focused = returnTo }
        }
    }
}
