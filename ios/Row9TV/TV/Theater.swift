import SwiftUI

enum TVMotion {
    static func focus(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.17) }
    static func press(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.10) }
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

struct TVButton: ButtonStyle {
    var selected = false
    var tile = false
    var zoom = true

    func makeBody(configuration: Configuration) -> some View {
        Face(selected: selected, tile: tile, zoom: zoom, configuration: configuration)
    }

    private struct Face: View {
        let selected, tile, zoom: Bool
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: tile ? 24 : 50, style: .continuous)
            let pressed = configuration.isPressed
            configuration.label
                .font(.system(size: 28, weight: .medium))
                .padding(.horizontal, tile ? 0 : 27)
                .padding(.vertical, tile ? 0 : 17)
                .foregroundStyle(focused && !tile ? Cinema.paper : (selected ? Cinema.accent : Cinema.ink))
                .background(focused && !tile ? Cinema.ink : (selected ? Cinema.wash : Cinema.surface), in: shape)
                .clipShape(shape)
                .contentShape(shape)
                .overlay {
                    if tile {
                        shape.strokeBorder(focused ? Cinema.paper.opacity(0.8) : .clear, lineWidth: 7)
                    }
                    shape.strokeBorder(focused ? Cinema.ink : (selected ? Cinema.accent : .clear),
                                       lineWidth: focused ? 5 : 2)
                }
                .overlay(alignment: .bottom) {
                    if focused && selected && !tile {
                        Capsule().fill(Cinema.vermilion).frame(width: 24, height: 5).padding(.bottom, 6)
                    }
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
    let cache = NSCache<NSString, UIImage>()
    let lineup = LineupArtwork()
    init() { cache.totalCostLimit = 80 * 1024 * 1024 }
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
    var onFailure: ((String) -> Void)?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    @State private var loaded: StillRequest?

    static func url(for path: String?, baseURL: URL) -> URL? {
        guard let url = HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private func cacheKey(_ url: URL, pixels: Int) -> NSString {
        "\(pixels):\(url.absoluteString)" as NSString
    }

    private func preview(_ path: String) -> UIImage? {
        guard let url = Self.url(for: path, baseURL: session.api.baseURL) else { return nil }
        if size == .large, let card = nav.artwork.cache.object(forKey: cacheKey(url, pixels: Size.card.rawValue)) {
            return card
        }
        return nav.artwork.cache.object(forKey: cacheKey(url, pixels: Size.thumbnail.rawValue))
    }

    var body: some View {
        GeometryReader { box in
            let wide = size != .thumbnail && box.size.width > box.size.height
            let request = StillRequest(source: Self.url(for: path, baseURL: session.api.baseURL),
                                       pixels: size.pixels(in: box.size, scale: scale))
            Group {
                if loaded?.source == request.source, let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let previewPath, let preview = preview(previewPath) {
                    Image(uiImage: preview).resizable().scaledToFill()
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
                        Text(initials).font(Cinema.heading(box.size.width * 0.38)).foregroundStyle(Cinema.accent)
                    }
                } else {
                    Image("Row9Horizon").resizable().scaledToFill()
                }
            }
            .frame(width: box.size.width, height: box.size.height)
            .clipped()
            .animation(previewPath == nil ? nil : TVMotion.focus(reduced), value: loaded)
            .task(id: request) {
                if request.pixels > 0 { await load(request, wide: wide) }
            }
        }
        .accessibilityHidden(true)
    }

    private func load(_ request: StillRequest, wide: Bool) async {
        guard let path, loaded != request else { return }
        guard let source = request.source else { onFailure?(path); return }
        let cache = nav.artwork.cache
        let sources = wide ? BackdropSize.sources(source, pixels: request.pixels) : [source]
        for url in sources {
            guard !Task.isCancelled else { return }
            let key = cacheKey(url, pixels: request.pixels)
            if let hit = cache.object(forKey: key) {
                image = hit
                loaded = request
                return
            }
            // Let a rapid pass over the task list use just the row's existing thumbnail.
            if previewPath != nil && url == sources.first {
                do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
            }
            guard let data = try? await session.api.fetchAuthenticatedImage(from: url), !Task.isCancelled,
                  let decoded = await StillImage.decode(data, maxPixels: request.pixels), !Task.isCancelled else { continue }
            let result = UIImage(cgImage: decoded)
            cache.setObject(result, forKey: key, cost: decoded.bytesPerRow * decoded.height)
            image = result
            loaded = request
            return
        }
        if !Task.isCancelled && loaded?.source != source { onFailure?(path) }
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

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            TVArtwork(path: path, size: .large)
            LinearGradient(colors: [.clear, .black.opacity(0.32), .black.opacity(0.93)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 19) {
                if let film, let logo = session.filmLogos.cached(film.logoKey(library: session.can("我的媒体库"), legacy: session.legacy)) {
                    Image(uiImage: logo).resizable().scaledToFit()
                        .frame(maxWidth: 465, maxHeight: 116, alignment: .leading)
                        .accessibilityLabel(Text(title)).accessibilityAddTraits(.isHeader)
                } else {
                    Text(title).font(Cinema.heading(55)).minimumScaleFactor(0.7).lineLimit(2)
                }
                if let note, !note.isEmpty { Text(note).font(.system(size: 29)).lineLimit(2) }
                if let overview, !overview.isEmpty {
                    Text(overview).font(.system(size: 26)).lineSpacing(6).lineLimit(3)
                }
                if let formats, !formats.isEmpty { FilmListFormats(formats: formats, detail: true) }
            }
            .padding(38).foregroundStyle(.white)
        }.frame(height: height).clipShape(.rect(cornerRadius: 32))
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
                    .scaleEffect(focused && !reduced ? 1.036 : 1)
                    .animation(TVMotion.focus(reduced), value: focused)
                Text(film.title).font(.system(size: 29, weight: .semibold)).lineLimit(1)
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
        .accessibilityLabel(caption == .filmography ? filmLine(film.title, film.released, film.role) : item.accessibilityTitle)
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

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 30) {
                ForEach(items) { item in
                    if resume {
                        Button {
                            returnTo = item.id
                            nav.push(.detail(item.film))
                        } label: {
                            TVFilmCard(film: item.film, caption: filmLine(item.season, item.status),
                                       progress: item.program?.progressPercent).frame(width: 392)
                        }.buttonStyle(TVButton(tile: true))
                        .focused($focused, equals: item.id)
                        .tvShelfItem(item.id, in: navigation)
                        .accessibilityLabel(item.accessibilityTitle)
                        .accessibilityIdentifier("resume." + item.id)
                    } else {
                        TVPoster(item: item) { nav.push(.detail($0)) }
                            .tvShelfItem(item.id, in: navigation)
                            .containerRelativeFrame(.horizontal) { width, _ in
                                fillFive ? (width - 120) / 5 : 252
                            }
                            .accessibilityIdentifier("poster." + identifier + "." + item.id)
                    }
                }
            }.padding(.vertical, 10)
        }.scrollClipDisabled().focusSection()
        .onAppear {
            guard let returnTo else { return }
            self.returnTo = nil
            if items.contains(where: { $0.id == returnTo }) { focused = returnTo }
        }
    }
}
