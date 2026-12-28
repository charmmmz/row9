import SwiftUI

extension TVListFilm {
    var spotlightFacts: String {
        guard let program else { return filmLine(film.released, film.kind, season, film.rating?.displayText) }
        let minutes = program.runtimeMinutes
        let duration: String?
        if minutes >= 60 {
            duration = "\(minutes / 60) 小时" + (minutes % 60 == 0 ? "" : " \(minutes % 60) 分")
        } else {
            duration = minutes > 0 ? "\(minutes) 分钟" : nil
        }
        let genres = program.genres.compactMap(\.filmText).prefix(2).joined(separator: " / ")
        return filmLine(program.year, duration, genres.filmText ?? film.kind, season)
    }
}

// A page publishes the exact pixels committed with its heading. The workspace
// must not start a second request when the focus changes.
struct TVBackdropFrame: Sendable {
    let identity: [String?]
    let still: StillImage?
    let poster: String?
    let shadeBottom: Bool
}

struct TVSpotlightArtwork: PreferenceKey {
    static let defaultValue: TVBackdropFrame? = nil
    static func reduce(value: inout TVBackdropFrame?, nextValue: () -> TVBackdropFrame?) {
        value = nextValue() ?? value
    }
}

struct TVPreparedStill: View {
    let frame: TVBackdropFrame

    var body: some View {
        GeometryReader { box in
            CoverLayers(identity: frame.identity) {
                Group {
                    if let image = frame.still {
                        Image(decorative: image.pixels, scale: 1).resizable().scaledToFill()
                    } else if let poster = frame.poster {
                        TVArtwork(path: poster, size: .thumbnail).blur(radius: 26)
                    } else {
                        Color(red: 0.04, green: 0.043, blue: 0.05)
                    }
                }
                .frame(width: box.size.width, height: box.size.height)
                .clipped()
            }
        }
    }
}

extension TVNavigation {
    func coverPixels(activity: Bool, scale: CGFloat) -> Int {
        let fraction: CGFloat = activity ? 0.705 : 0.8
        return BackdropSize.pixels(CGSize(width: canvas.width * fraction, height: canvas.height * fraction), scale: scale)
    }
}

extension TVListFilm {
    var pageCover: CoverSource { CoverSource(path: backdrop, poster: poster) }

    func neighbours(in items: [Self]) -> [CoverSource] {
        let index = items.firstIndex { $0.id == id } ?? -1
        return [index + 1, index - 1, index + 2].compactMap { i in
            items.indices.contains(i) ? items[i].pageCover : nil
        }
    }
}

extension View {
    func tvCover<Value>(_ stage: CoverStage<Value>, value: Value?, source: CoverSource?,
                        neighbours: [CoverSource], pixels: Int, session: CompanionSession,
                        active: Bool, shadeBottom: Bool = false) -> some View {
        let request = source.map { CoverRequest(source: $0, pixels: pixels, framed: false) }
        let frame = value.flatMap { value in source.map { stage.frame(value, source: $0) } }
        let background = frame.flatMap { frame -> TVBackdropFrame? in
            guard frame.source.path != nil || frame.source.poster != nil else { return nil }
            return TVBackdropFrame(identity: frame.source.identity, still: frame.still,
                                   poster: frame.settled ? frame.source.poster : nil, shadeBottom: shadeBottom)
        }
        return preference(key: TVSpotlightArtwork.self, value: active ? background : nil)
            .task(id: active ? request : nil) {
                guard active, let request, let value, pixels > 0 else { return }
                let hit = request.assets(baseURL: session.api.baseURL).first.flatMap(session.covers.cached)
                if hit == nil, source?.path != nil, stage.shown != nil, stage.shown?.source.identity != source?.identity {
                    // A sweep across the remote should not start a full-size request per row.
                    do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                }
                await stage.present(value, request: request, session: session)
            }
            .preloadCovers(active ? CoverArtwork.neighbours(neighbours, excluding: source) : [],
                           pixels: pixels, framed: false, session: session)
    }
}

struct TVSpotlightBackdrop: View {
    var path: String? = nil
    var frame: TVBackdropFrame? = nil
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { bounds in
            let base = Color(red: 0.04, green: 0.043, blue: 0.05)
            ZStack(alignment: .topTrailing) {
                base
                Group {
                    if let frame {
                        TVPreparedStill(frame: frame)
                    } else if let path {
                        TVArtwork(path: path, size: .large, previewPath: path)
                            .id(path).transition(.opacity)
                    }
                }
                    .frame(width: bounds.size.width * 0.8, height: bounds.size.height * 0.8)
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black.opacity(0.32), location: 0.18),
                                               .init(color: .black, location: 0.53)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
                LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0),
                                       .init(color: .clear, location: 0.26),
                                       .init(color: .clear, location: 0.41),
                                       .init(color: base.opacity(0.66), location: 0.61),
                                       .init(color: base, location: 0.77)],
                               startPoint: .top, endPoint: .bottom)
            }
            .animation(TVMotion.change(reduced), value: path)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TVSpotlight<Heading: View>: View {
    let title: String
    let lead: TVListFilm
    let films: [TVListFilm]
    let navigation: TVShelfNavigation
    let enter: () -> Void
    @ViewBuilder let heading: Heading
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var returnTo: TVShelfNavigation.Stop?
    @State private var logos: [String: UIImage] = [:]
    @State private var nearTop = true
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @State private var cover = CoverStage<TVListFilm>()

    private var preview: TVListFilm {
        guard case let .item(shelf, id) = navigation.focus.wrappedValue, shelf == navigation.shelf,
              let item = films.first(where: { $0.id == id }) else { return lead }
        return item
    }

    private var targets: [FilmLogoTarget] {
        guard session.logoPreload, !session.legacy else { return [] }
        return ([lead] + films.prefix(9)).compactMap { FilmLogoTarget($0.film, library: session.can("我的媒体库")) }
    }

    private func logo(_ item: TVListFilm) -> UIImage? {
        logos[item.film.logoKey(library: session.can("我的媒体库"), legacy: session.legacy)]
    }

    private func source(_ item: TVListFilm) -> CoverSource {
        guard session.logoPreload else { return item.pageCover }
        return CoverSource(film: item.film, path: item.backdrop, poster: item.poster, session: session)
    }

    var body: some View {
        let item = preview
        let batch = targets
        VStack(alignment: .leading, spacing: 10) {
            feature(item)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 480)
                .focusSection()
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.frame(in: .scrollView).maxY > proxy.size.height / 2
                } action: { nearTop = $0 }
            heading.padding(.top, 15)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 30) {
                    ForEach(films) { film in
                        card(film)
                            .containerRelativeFrame(.horizontal, count: 5, spacing: 30)
                    }
                }
                .padding(.vertical, 12)
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .focusSection()
        }
        .padding(.bottom, 106)
        .tvCover(cover, value: item, source: source(item), neighbours: item.neighbours(in: films),
                 pixels: nav.coverPixels(activity: false, scale: scale), session: session,
                 active: nearTop && nav.tab == .home && nav.path.isEmpty && phase == .active)
        .onAppear {
            guard let stop = returnTo else { return }
            returnTo = nil
            if stop == .feature || films.contains(where: { stop == .item(navigation.shelf, $0.id) }) {
                navigation.focus.wrappedValue = stop
            }
        }
        .task(id: batch) {
            let cache = session.filmLogos
            let keys = Set(batch.map(\.key))
            logos = logos.filter { keys.contains($0.key) }
            // The first title can appear without waiting for the rest of the shelf.
            for group in [Array(batch.prefix(1)), Array(batch.dropFirst())] where !group.isEmpty {
                await cache.preload(group, using: session.api)
                guard !Task.isCancelled, session.filmLogos === cache else { return }
                for target in group {
                    logos[target.key] = cache.cached(target.key)
                }
            }
        }
    }

    private func feature(_ item: TVListFilm) -> some View {
        let frame = cover.frame(item, source: source(item))
        return VStack(alignment: .leading, spacing: 0) {
            CoverLayers(identity: frame.source.identity) {
                TVSpotlightTitle(item: frame.value, logo: frame.settled ? frame.logo : logo(frame.value))
            }
            Button {
                returnTo = .feature
                nav.push(.detail(item.film))
            } label: {
                Label("查看详情", systemImage: "info.circle")
                    .font(.system(size: 29, weight: .semibold))
                    .padding(.horizontal, 33).frame(height: 74)
                    .foregroundStyle(Cinema.paper).background(Cinema.ink, in: .capsule)
            }
            .buttonStyle(TVMastButton())
            .focused(navigation.focus, equals: .feature)
            .onMoveCommand { direction in
                if direction == .down { enter() }
                if direction == .right { navigation.move(lead.id, direction) }
            }
            .accessibilityIdentifier("home.featured")
            .accessibilityLabel(filmLine(title, item.accessibilityTitle, "查看详情"))
            .padding(.top, 41)
        }
    }

    private func card(_ item: TVListFilm) -> some View {
        Button {
            returnTo = .item(navigation.shelf, item.id)
            nav.push(.detail(item.film))
        } label: {
            TVSpotlightTile(item: item, logo: logo(item))
        }
        .buttonStyle(TVButton(tile: true))
        .tvShelfItem(item.id, in: navigation)
        .accessibilityLabel(item.accessibilityTitle)
        .accessibilityHint("按确定查看作品详情")
        .accessibilityIdentifier("poster." + navigation.shelf + "." + item.id)
    }
}

struct TVSpotlightTitle: View {
    let item: TVListFilm
    let logo: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let image = logo {
                    Image(uiImage: image).renderingMode(.original).resizable().scaledToFit()
                } else {
                    Text(item.film.title).font(Cinema.heading(83)).lineLimit(2).minimumScaleFactor(0.54)
                }
            }
            .frame(width: 645, height: 172, alignment: .bottomLeading)
            .shadow(color: .black.opacity(0.58), radius: 8, y: 4)
            .accessibilityHidden(true)
            Text(item.spotlightFacts)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.white.opacity(0.9)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 730, alignment: .leading)
                .shadow(color: .black.opacity(0.7), radius: 6)
                .padding(.top, 29)
                .accessibilityHidden(true)
        }
    }
}

struct TVSpotlightTile: View {
    let item: TVListFilm
    let logo: UIImage?

    var body: some View {
        ZStack(alignment: .bottom) {
            TVArtwork(path: item.backdrop ?? item.poster, previewPath: item.poster, backdropFallback: item)
            LinearGradient(colors: [.clear, .black.opacity(0.08), .black.opacity(0.76)],
                           startPoint: .top, endPoint: .bottom)
            Group {
                if let image = logo {
                    Image(uiImage: image).renderingMode(.original).resizable().scaledToFit()
                } else {
                    Text(item.film.title).font(Cinema.heading(31)).multilineTextAlignment(.center)
                        .foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.66)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 68, alignment: .bottom)
            .shadow(color: .black.opacity(0.85), radius: 5, y: 2)
            .padding(.horizontal, 22).padding(.bottom, 17)
        }
        .aspectRatio(1.7, contentMode: .fit)
    }
}
