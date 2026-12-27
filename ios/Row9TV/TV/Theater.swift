import SwiftUI
import ImageIO

enum TVMotion {
    static func focus(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.17) }
    static func press(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.10) }
    static func change(_ reduced: Bool) -> Animation? { reduced ? nil : .easeInOut(duration: 0.20) }
}

extension View {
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

    nonisolated static func thumbnail(_ data: Data, pixels: Int) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct TVArtwork: View {
    enum Size: Int {
        case thumbnail = 180, card = 720, large = 1920
    }

    let path: String?
    var size: Size = .card
    var initials: String?
    var previewPath: String?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var image: UIImage?
    @State private var loaded: String?

    static func url(for path: String?, baseURL: URL) -> URL? {
        guard let url = HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private func cacheKey(_ url: URL, size: Size) -> NSString {
        "\(size.rawValue):\(url.absoluteString)" as NSString
    }

    private func thumbnail(_ path: String) -> UIImage? {
        guard let url = Self.url(for: path, baseURL: session.api.baseURL) else { return nil }
        return nav.artwork.cache.object(forKey: cacheKey(url, size: .thumbnail))
    }

    var body: some View {
        GeometryReader { size in
            Group {
                if loaded == path, let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let previewPath {
                    if let preview = thumbnail(previewPath) {
                        Image(uiImage: preview).resizable().scaledToFill()
                    } else {
                        Cinema.wash
                    }
                } else if let initials {
                    ZStack {
                        Cinema.wash
                        Text(initials).font(Cinema.heading(size.size.width * 0.38)).foregroundStyle(Cinema.accent)
                    }
                } else {
                    Image("Row9Horizon").resizable().scaledToFill()
                }
            }
            .frame(width: size.size.width, height: size.size.height)
            .clipped()
            .animation(previewPath == nil ? nil : TVMotion.focus(reduced), value: loaded)
        }
        .accessibilityHidden(true)
        .task(id: path) {
            guard let path, path != loaded, let url = Self.url(for: path, baseURL: session.api.baseURL) else { return }
            let pixels = size.rawValue
            let key = cacheKey(url, size: size)
            let cache = nav.artwork.cache
            if let hit = cache.object(forKey: key) {
                image = hit
                loaded = path
                return
            }
            // Let a rapid pass over the task list use just the row's existing thumbnail.
            if previewPath != nil {
                do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
            }
            guard let data = try? await session.api.fetchAuthenticatedImage(from: url), !Task.isCancelled,
                  let result = await TVArtworkCache.thumbnail(data, pixels: pixels), !Task.isCancelled else { return }
            cache.setObject(result, forKey: key, cost: Int(result.size.width * result.size.height) * 4)
            image = result
            loaded = path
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

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            TVArtwork(path: path, size: .large)
            LinearGradient(colors: [.clear, .black.opacity(0.32), .black.opacity(0.93)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 19) {
                Text(title).font(Cinema.heading(55)).minimumScaleFactor(0.7).lineLimit(2)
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
            TVArtwork(path: film.art ?? film.image).frame(height: 202)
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
                TVArtwork(path: item.poster ?? item.backdrop)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(focused ? Cinema.paper : .clear, lineWidth: 8))
                    .overlay(shape.strokeBorder(focused ? Cinema.ink : Cinema.line, lineWidth: focused ? 6 : 1))
                    .shadow(color: .black.opacity(focused ? 0.26 : 0), radius: 12, y: 7)
                    .scaleEffect(focused && !reduced ? 1.036 : 1)
                    .animation(TVMotion.focus(reduced), value: focused)
                Text(film.title).font(.system(size: 29, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(focused ? Cinema.accent : Cinema.ink).padding(.top, 18)
                Text(filmLine(film.released, item.season ?? film.kind,
                              item.program?.visibleRating?.displayText ?? film.rating?.displayText))
                    .font(.system(size: 24)).foregroundStyle(Cinema.quiet).lineLimit(1).padding(.top, 7)
                if let marks = film.listFormats {
                    FilmListFormats(formats: marks)
                } else if item.program == nil, !item.status.isEmpty {
                    Text(item.status).font(.system(size: 24)).foregroundStyle(Cinema.quiet).lineLimit(1)
                        .padding(.top, 7)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(TVPosterStyle()).focused($focused)
        .onAppear {
            if returning { focused = true; returning = false }
        }
        .accessibilityLabel(item.accessibilityTitle)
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
            Text(title).font(Cinema.heading(36))
            TVFilmStrip(items: films.map { TVListFilm(film: $0) })
        }
    }
}

struct TVFilmStrip: View {
    let items: [TVListFilm]
    var resume = false
    var identifier = "related"
    var fillFive = false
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
                        .accessibilityLabel(item.accessibilityTitle)
                        .accessibilityIdentifier("resume." + item.id)
                    } else {
                        TVPoster(item: item) { nav.push(.detail($0)) }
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
