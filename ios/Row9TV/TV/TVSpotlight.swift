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

// Only the backdrop reads this value. Scrolling must not invalidate the cards
// or change the identity of the image being loaded.
@MainActor @Observable
final class TVHomeBackdropFade {
    var opacity = 1.0

    nonisolated static func opacity(for frame: CGRect, reduced: Bool) -> Double {
        guard frame.height > 0 else { return 0 }
        let visible = Double(frame.maxY / frame.height)
        if reduced { return visible > 0.5 ? 1 : 0 }
        // Leave both resting positions steady. Follow the scroll in either
        // direction with a smooth transition through the middle of the hero.
        let t = min(1, max(0, (visible - 0.2) / 0.6))
        return t * t * (3 - 2 * t)
    }
}

// A page publishes the exact pixels committed with its heading. The workspace
// must not start a second request when the focus changes.
struct TVBackdropFrame: Sendable {
    struct Identity: Hashable {
        let source: [String?]
        let image: ObjectIdentifier?
        let poster: String?
    }

    let identity: Identity
    let still: StillImage?
    let poster: String?
    let shadeBottom: Bool
    fileprivate var homeFade: TVHomeBackdropFade?

    init<Value>(_ frame: CoverFrame<Value>, shadeBottom: Bool = false) {
        still = frame.still
        poster = frame.settled && frame.still == nil ? frame.source.poster : nil
        identity = Identity(source: frame.source.identity, image: still.map(ObjectIdentifier.init), poster: poster)
        self.shadeBottom = shadeBottom
    }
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
            // A preview, its HD upgrade and a late first image share the same film identity.
            CoverLayers(identity: frame.identity) {
                Group {
                    if let image = frame.still {
                        Image(decorative: image.pixels, scale: 1).resizable().scaledToFill()
                    } else if let poster = frame.poster {
                        TVArtwork(path: poster, size: .thumbnail, previewPath: poster).blur(radius: 26)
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
    var pageCover: CoverSource { CoverSource(path: backdrop, poster: poster, alternate: film.backdrop) }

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
                        active: Bool, shadeBottom: Bool = false, inline: Bool = false,
                        awaitingBackdrop: Bool = false) -> some View {
        let frame = value.flatMap { value in source.map { stage.frame(value, source: $0) } }
        let background = frame.map { TVBackdropFrame($0, shadeBottom: shadeBottom) }
        return preference(key: TVSpotlightArtwork.self, value: active && !inline ? background : nil)
            .prepareTVCover(stage, value: value, source: source, neighbours: neighbours,
                            pixels: pixels, session: session, active: active, awaitingBackdrop: awaitingBackdrop)
    }

    fileprivate func prepareTVCover<Value>(_ stage: CoverStage<Value>, value: Value?, source: CoverSource?,
                                          neighbours: [CoverSource], pixels: Int, session: CompanionSession,
                                          active: Bool, awaitingBackdrop: Bool = false) -> some View {
        let request = source.map { CoverRequest(source: $0, pixels: pixels, framed: false) }
        let nearby = active ? CoverArtwork.neighbours(neighbours, excluding: source, includePosters: true) : []
        return task(id: active ? request : nil) {
            guard active, let request, let value, pixels > 0 else { return }
            let hit = request.assets(baseURL: session.api.baseURL).first.flatMap(session.covers.cached)
            if awaitingBackdrop {
                stage.releasePrevious(for: request.source)
                // A confirmed title without a still is being resolved. Give that lookup
                // one bounded chance before enlarging its poster; a new path cancels this wait.
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            } else if hit == nil, stage.shown != nil, stage.shown?.source.identity != source?.identity {
                // A sweep across the remote should not start a full-size request per row.
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                // Once the row settles, present its own text and actions even if the
                // still is slow. The image can arrive later without replaying the title.
                guard !Task.isCancelled else { return }
                stage.releasePrevious(for: request.source)
            }
            await stage.present(value, request: request, session: session, progressive: true)
        }
        .preloadCovers(nearby, pixels: pixels, framed: false, session: session,
                       logoTargets: active ? neighbours.compactMap(\.target).filter { $0.key != source?.target?.key } : [])
    }
}

// Nested pages do not publish a backdrop to the tab bar. They still share the decoded
// images, timing and cancellation rules with the main screens.
struct TVPageBackdrop: View {
    let source: CoverSource
    var neighbours: [CoverSource] = []
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @State private var stage = CoverStage<CoverSource>()

    var body: some View {
        TVSpotlightBackdrop(frame: TVBackdropFrame(stage.frame(source, source: source)))
            .prepareTVCover(stage, value: source, source: source, neighbours: neighbours,
                            pixels: nav.coverPixels(activity: false, scale: scale),
                            session: session, active: phase == .active)
    }
}

struct TVSpotlightBackdrop: View {
    let frame: TVBackdropFrame

    var body: some View {
        GeometryReader { bounds in
            let base = Color(red: 0.04, green: 0.043, blue: 0.05)
            ZStack(alignment: .topTrailing) {
                base
                TVPreparedStill(frame: frame)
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
        }
        .opacity(frame.homeFade?.opacity ?? 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TVSpotlight<Heading: View>: View {
    let title: String
    let lead: TVListFilm
    let films: [TVListFilm]
    let navigation: TVShelfNavigation
    @ViewBuilder let heading: Heading
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var returnTo: TVShelfNavigation.Stop?
    @State private var logos: [String: UIImage] = [:]
    @State private var backdropFade = TVHomeBackdropFade()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @State private var cover = CoverStage<TVListFilm>()

    private var preview: TVListFilm {
        let stop = navigation.focus.wrappedValue
        if case let .item(shelf, id) = stop, shelf == navigation.shelf {
            return films.first { $0.id == id } ?? lead
        }
        // Keep the visible card while the user browses lower shelves. Otherwise the
        // lead briefly flashes over the returning row before its artwork is ready.
        if stop != .feature, let id = cover.shown?.value.id,
           let film = films.first(where: { $0.id == id }) { return film }
        return lead
    }

    private var targets: [FilmLogoTarget] {
        guard session.logoPreload, !session.legacy else { return [] }
        return ([lead] + films.prefix(9)).compactMap { FilmLogoTarget($0.film, library: session.can("我的媒体库")) }
    }

    private func logo(_ item: TVListFilm) -> UIImage? {
        let key = item.film.logoKey(library: session.can("我的媒体库"), legacy: session.legacy)
        if let shown = cover.shown, shown.source.target?.key == key, let image = shown.logo { return image }
        return logos[key] ?? session.filmLogos.cached(key)
    }

    private func source(_ item: TVListFilm) -> CoverSource {
        guard session.logoPreload else { return item.pageCover }
        return CoverSource(film: item.film, path: item.backdrop, poster: item.poster, session: session, alternate: item.film.backdrop)
    }

    var body: some View {
        let item = preview
        let batch = targets
        VStack(alignment: .leading, spacing: 10) {
            feature(item)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Seat the first strip at the bottom safe edge, leaving its
                // focus zoom visible and the next heading below the fold.
                .frame(height: 538)
                .focusSection()
                .onGeometryChange(for: Double.self) { [reduced] proxy in
                    TVHomeBackdropFade.opacity(for: proxy.frame(in: .scrollView), reduced: reduced)
                } action: { backdropFade.opacity = $0 }
            heading.padding(.top, 15)
            ScrollView(.horizontal) {
                // At most nine cards. Recycling one can momentarily lose focus and
                // replace the current preview with the lead while scrolling sideways.
                HStack(spacing: TVShelfViewport.spacing) {
                    ForEach(films) { film in
                        card(film)
                            .containerRelativeFrame(.horizontal, count: 5, spacing: TVShelfViewport.spacing)
                    }
                }
                .tvShelfViewport(films.count, in: navigation)
                .padding(.vertical, 12)
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .focusSection()
        }
        .padding(.bottom, 24)
        .tvCover(cover, value: item, source: source(item), neighbours: item.neighbours(in: films),
                 pixels: nav.coverPixels(activity: false, scale: scale), session: session,
                 active: nav.tab == .home && nav.path.isEmpty && phase == .active)
        .transformPreference(TVSpotlightArtwork.self) { [backdropFade] frame in
            frame?.homeFade = backdropFade
        }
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
        let focused = navigation.focus.wrappedValue == .feature
        return VStack(alignment: .leading, spacing: 0) {
            TVSpotlightTitle(item: frame.value, logo: frame.logo ?? logo(frame.value))
            Button {
                returnTo = .feature
                nav.push(.detail(item.film))
            } label: {
                Label("查看详情", systemImage: "info.circle")
                    .font(.system(size: 29, weight: .semibold))
                    .padding(.horizontal, 33).frame(height: 74)
                    .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
                    .background(focused ? Cinema.ink : .black.opacity(0.60), in: .capsule)
            }
            .buttonStyle(TVMastButton())
            .focused(navigation.focus, equals: .feature)
            .onMoveCommand { navigation.move(lead.id, $0) }
            .tvFilmMenu(item.film, shelf: navigation.shelf)
            .accessibilityIdentifier("home.featured")
            .accessibilityLabel(filmLine(title, item.accessibilityTitle, "查看详情"))
            .accessibilityHint(navigation.hint(for: item.film))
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
        .tvCardTilt(focused: navigation.focus.wrappedValue == .item(navigation.shelf, item.id), radius: 24)
        .tvShelfItem(item, in: navigation)
        .accessibilityLabel(item.accessibilityTitle)
        .accessibilityIdentifier("poster." + navigation.shelf + "." + item.id)
    }
}

struct TVSpotlightTitle: View {
    let item: TVListFilm
    let logo: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TVTitleMark(logo: logo, alignment: .bottomLeading) {
                Text(item.displayTitle).font(Cinema.heading(83)).lineLimit(2).minimumScaleFactor(0.54)
                    .frame(width: 645, height: 172, alignment: .bottomLeading)
            }
            .shadow(color: .black.opacity(0.58), radius: 8, y: 4)
            .accessibilityHidden(true)
            Text(item.spotlightFacts)
                .font(.system(size: 30, weight: .medium)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.9)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 730, alignment: .leading)
                .shadow(color: .black.opacity(0.7), radius: 6)
                .padding(.top, 22)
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
            LinearGradient(stops: [
                .init(color: .clear, location: 0.25),
                .init(color: .black.opacity(0.26), location: 0.54),
                .init(color: .black.opacity(0.76), location: 0.84),
                .init(color: .black.opacity(0.84), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            TVTitleMark(logo: logo, alignment: .bottom) {
                Text(item.displayTitle).font(.system(size: 32, weight: .semibold)).multilineTextAlignment(.center)
                    .foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, maxHeight: 80, alignment: .bottom)
            }
            .shadow(color: .black.opacity(0.85), radius: 5, y: 2)
            .padding(.horizontal, 22).padding(.bottom, 23)
        }
        .aspectRatio(1.7, contentMode: .fit)
    }
}
