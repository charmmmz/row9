import SwiftUI
import ImageIO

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
            configuration.label
                .font(.system(size: 28, weight: .medium))
                .padding(.horizontal, tile ? 0 : 27)
                .padding(.vertical, tile ? 0 : 17)
                .foregroundStyle(focused && !tile ? Cinema.paper : (selected ? Cinema.accent : Cinema.ink))
                .background(focused && !tile ? Cinema.ink : (selected ? Cinema.wash : Cinema.surface), in: shape)
                .clipShape(shape)
                .contentShape(shape)
                .overlay(shape.strokeBorder(focused ? Cinema.ink : (selected ? Cinema.accent : .clear),
                                            lineWidth: focused ? 5 : 2))
                .scaleEffect(!zoom ? 1 : configuration.isPressed ? 0.98 : focused && !reduceMotion ? 1.025 : 1)
                .opacity(enabled ? 1 : 0.45)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focused)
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
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var image: UIImage?
    @State private var loaded: String?

    static func url(for path: String?, baseURL: URL) -> URL? {
        guard let url = HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    var body: some View {
        GeometryReader { size in
            ZStack {
                Image("Row9Horizon").resizable().scaledToFill()
                if loaded == path, let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: size.size.width, height: size.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: path) {
            guard let path, path != loaded, let url = Self.url(for: path, baseURL: session.api.baseURL) else { return }
            let pixels = size.rawValue
            let key = "\(pixels):\(url.absoluteString)" as NSString
            let cache = nav.artwork.cache
            if let hit = cache.object(forKey: key) {
                image = hit
                loaded = path
                return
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TVArtwork(path: film.art ?? film.image).frame(height: 202)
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

struct TVShelf: View {
    let title: String
    let films: [CompanionFilm]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(Cinema.heading(36))
            TVFilmStrip(films: films)
        }
    }
}

struct TVFilmStrip: View {
    let films: [CompanionFilm]
    @Environment(TVNavigation.self) private var nav

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 30) {
                ForEach(films) { film in
                    Button { nav.push(.detail(film)) } label: { TVFilmCard(film: film).frame(width: 392) }
                        .buttonStyle(TVButton(tile: true))
                }
            }.padding(.vertical, 10)
        }.scrollClipDisabled().focusSection()
    }
}
