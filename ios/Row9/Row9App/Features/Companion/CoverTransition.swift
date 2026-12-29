import SwiftUI

/// The same file can appear in many tasks. Never key a cover on progress, task ID or episode.
struct CoverSource: Hashable, Sendable {
    let path: String?
    let poster: String?
    let target: FilmLogoTarget?
    let alternate: String?

    init(path: String?, poster: String? = nil, target: FilmLogoTarget? = nil, alternate: String? = nil) {
        self.path = path?.filmText ?? alternate?.filmText
        self.poster = poster?.filmText
        self.target = target
        self.alternate = alternate?.filmText == self.path ? nil : alternate?.filmText
    }

    @MainActor init(film: CompanionFilm?, path: String?, poster: String?, session: CompanionSession,
                    alternate: String? = nil) {
        let target = film.flatMap { !session.legacy && $0.mediaID != nil
            ? FilmLogoTarget($0, library: session.can("我的媒体库")) : nil }
        self.init(path: path, poster: poster, target: target, alternate: alternate)
    }

    var identity: [String?] { [path ?? poster, target?.key] }

    @MainActor static func record(_ item: InboxItem, session: CompanionSession) -> Self {
        Self(film: CompanionFilm(task: item), path: item.backdrop, poster: item.image, session: session)
    }

    @MainActor static func job(_ job: QueueTransfer, session: CompanionSession) -> Self {
        Self(film: job.task.mediaDetailItem.map(CompanionFilm.init(home:)),
             path: job.info?.backdrop, poster: job.task.imagePath, session: session)
    }
}

struct CoverRequest: Hashable, Sendable {
    struct Asset: Hashable, Sendable {
        let url: URL
        let pixels: Int
        let framed: Bool
        var key: NSString { "\(pixels):\(framed):\(url.absoluteString)" as NSString }

        func canPreload(from base: URL) -> Bool {
            url.path == "/tmdb/image" && url.host == base.host && url.scheme == base.scheme && url.port == base.port
        }
    }

    let source: CoverSource
    let pixels: Int
    let framed: Bool

    func assets(baseURL: URL, alternate: Bool = false) -> [Asset] {
        let path = alternate ? source.alternate : source.path
        guard pixels > 0, let url = HomeImageURLResolver.resolvedURL(path: path, baseURL: baseURL),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil else { return [] }
        return BackdropSize.sources(url, pixels: pixels).map { Asset(url: $0, pixels: pixels, framed: framed) }
    }
}

/// Session-local decoded artwork. A prefetch and a selection join the same request.
@MainActor
final class CoverArtwork {
    private let images = NSCache<NSString, StillImage>()
    private struct Flight {
        let task: Task<StillImage?, Never>
        var readers: Set<UUID>
    }
    private var pending: [CoverRequest.Asset: Flight] = [:]

    init(countLimit: Int = 8) {
        images.countLimit = countLimit
        #if os(tvOS)
        images.totalCostLimit = 84 * 1024 * 1024
        #else
        images.totalCostLimit = 48 * 1024 * 1024
        #endif
    }

    func cached(_ asset: CoverRequest.Asset) -> StillImage? {
        guard let image = images.object(forKey: asset.key), Date().timeIntervalSince(image.created) < 300 else { return nil }
        return image
    }

    func load(_ asset: CoverRequest.Asset, api: any AuthenticatedImageAPI, preload: Bool = false) async -> StillImage? {
        if let image = cached(asset) { return image }
        guard !Task.isCancelled else { return nil }
        let reader = UUID()
        let task: Task<StillImage?, Never>
        if let existing = pending[asset] {
            pending[asset]?.readers.insert(reader)
            task = existing.task
        } else {
            task = Self.start(asset, api: api, preload: preload)
            pending[asset] = Flight(task: task, readers: [reader])
        }
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(asset, reader: reader) }
        }
        if pending[asset]?.task == task {
            pending[asset] = nil
            if let image {
                images.setObject(image, forKey: asset.key, cost: image.pixels.bytesPerRow * image.pixels.height)
            }
        }
        return Task.isCancelled ? nil : image
    }

    func firstAvailable(_ assets: [CoverRequest.Asset], api: any AuthenticatedImageAPI) async -> StillImage? {
        for asset in assets {
            guard !Task.isCancelled else { break }
            if let image = await load(asset, api: api) { return image }
        }
        return nil
    }

    private func cancel(_ asset: CoverRequest.Asset, reader: UUID) {
        guard pending[asset]?.readers.remove(reader) != nil, pending[asset]?.readers.isEmpty == true else { return }
        pending.removeValue(forKey: asset)?.task.cancel()
    }

    private static func start(_ asset: CoverRequest.Asset, api: any AuthenticatedImageAPI,
                              preload: Bool) -> Task<StillImage?, Never> {
        Task(priority: preload ? .utility : .userInitiated) {
            let response: StillResponse
            do {
                if asset.framed {
                    response = try await api.fetchFramedImage(from: asset.url, portrait: false)
                } else {
                    response = StillResponse(try await api.fetchAuthenticatedImage(from: asset.url))
                }
            } catch { return nil }
            guard !Task.isCancelled, let pixels = await StillImage.decode(response.data, maxPixels: asset.pixels)
            else { return nil }
            return StillImage(pixels, region: response.region)
        }
    }

    static func neighbours(_ candidates: [CoverSource], excluding active: CoverSource?,
                           includePosters: Bool = false) -> [CoverSource] {
        var seen = Set<[String?]>()
        if let active { seen.insert(active.identity) }
        var neighbours: [CoverSource] = []
        for candidate in candidates {
            guard candidate.path != nil || (includePosters && (candidate.poster != nil || candidate.target != nil)),
                  seen.insert(candidate.identity).inserted else { continue }
            neighbours.append(candidate)
            if neighbours.count == 2 { break }
        }
        return neighbours
    }
}

extension View {
    func preloadCovers(_ sources: [CoverSource], pixels: Int, framed: Bool, session: CompanionSession,
                       logoTargets: [FilmLogoTarget]? = nil) -> some View {
        let requests = sources.prefix(2).map { CoverRequest(source: $0, pixels: pixels, framed: framed) }
        let targets = session.logoPreload && !session.legacy ? (logoTargets ?? requests.compactMap(\.source.target)) : []
        return task(id: targets, priority: .utility) {
            guard !targets.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            #if os(iOS)
            guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            #endif
            await session.filmLogos.preload(targets, using: session.api)
        }
        .task(id: requests, priority: .utility) {
            guard !requests.isEmpty, pixels > 0 else { return }
            #if os(iOS)
            guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            #endif
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let api = session.api
            for request in requests {
                guard !Task.isCancelled else { break }
                // Only warm same-server TMDB stills, never speculative library or external URLs.
                guard let asset = request.assets(baseURL: api.baseURL).first,
                      asset.canPreload(from: api.baseURL) else { continue }
                _ = await session.covers.load(asset, api: api, preload: true)
            }
        }
    }
}

/// A single presentation for a work, including any late image upgrades.
struct CoverFrame<Value> {
    let source: CoverSource
    let value: Value
    let still: StillImage?
    let logo: UIImage?
    let settled: Bool
}

@MainActor @Observable
final class CoverStage<Value> {
    private(set) var shown: CoverFrame<Value>?
    @ObservationIgnored private var generation = 0

    func frame(_ value: Value, source: CoverSource) -> CoverFrame<Value> {
        if let shown, shown.source.identity != source.identity { return shown }
        return CoverFrame(source: source, value: value, still: shown?.still, logo: shown?.logo, settled: shown?.settled ?? false)
    }

    // The user can enter a new task before its picture arrives. Release the outgoing
    // frame without cancelling the pending artwork or replacing its generation.
    @discardableResult
    func releasePrevious(for source: CoverSource) -> Bool {
        guard let shown, shown.source.identity != source.identity else { return false }
        self.shown = nil
        return true
    }

    private enum Part: Sendable {
        case full(StillImage?), preview(StillImage?), title(UIImage?), titleLimit, previewTime, deadline
    }

    func present(_ value: Value, request: CoverRequest, session: CompanionSession,
                 progressive: Bool = false) async {
        guard !Task.isCancelled else { return }
        generation += 1
        let visit = generation
        let source = request.source
        let cache = session.covers, logos = session.filmLogos, api = session.api
        let assets = request.assets(baseURL: api.baseURL)
        let secondary = request.assets(baseURL: api.baseURL, alternate: true).filter { !assets.contains($0) }
        let same = shown?.source.identity == source.identity
        let cached = assets.first.flatMap(cache.cached)
        var image = cached ?? (same ? shown?.still : nil)
        var logo = source.target.flatMap { logos.cached($0.key) } ?? (same ? shown?.logo : nil)
        var fullDone = cached != nil || assets.isEmpty
        var previewDone = assets.count < 2
        var previewStarted = false
        var alternateStarted = false
        var titleDone = logo != nil || source.target == nil
        var waitForTitle = !titleDone
        var expired = false
        var published = false

        // The deadline releases the previous selection. It is not evidence that a still
        // failed, or a reason to discard a valid logo while the selection is unchanged.
        func publish(settled: Bool) {
            guard !Task.isCancelled, generation == visit, logos === session.filmLogos else { return }
            shown = CoverFrame(source: source, value: value, still: image, logo: logo, settled: settled)
            published = true
        }
        await withTaskGroup(of: Part.self) { group in
            if let target = source.target, !titleDone {
                group.addTask { .title(await logos.taskLogo(target, using: api)) }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(progressive ? 90 : 220))
                    return .titleLimit
                }
            }
            if let primary = assets.first, !fullDone {
                group.addTask { .full(await cache.load(primary, api: api)) }
                if !previewDone && image == nil && primary.url.path == "/tmdb/image" {
                    group.addTask { try? await Task.sleep(for: .milliseconds(150)); return .previewTime }
                }
            }
            if (image != nil || (assets.isEmpty && secondary.isEmpty)) && titleDone {
                publish(settled: true)
            } else {
                group.addTask { try? await Task.sleep(for: .milliseconds(450)); return .deadline }
            }
            while !Task.isCancelled && generation == visit && logos === session.filmLogos {
                if fullDone && previewDone && image == nil && !alternateStarted && !secondary.isEmpty {
                    alternateStarted = true
                    fullDone = false
                    group.addTask { .full(await cache.firstAvailable(secondary, api: api)) }
                }
                let finished = fullDone && (image != nil || previewDone)
                let ready = image != nil || finished
                if !published && (expired || (ready && !waitForTitle)) {
                    publish(settled: ready || !progressive)
                } else if published && ready && shown?.settled == false {
                    publish(settled: true)
                }
                if published && finished && (titleDone || !progressive) { break }
                guard let part = await group.next() else { break }
                var tryPreview = false
                switch part {
                case .full(let result):
                    fullDone = true
                    if let result {
                        image = result
                        if published { publish(settled: true) }
                    } else { tryPreview = true }
                case .previewTime: tryPreview = true
                case .preview(let result):
                    previewDone = true
                    if image == nil, let result {
                        image = result
                        if published { publish(settled: true) }
                    }
                case .title(let result):
                    titleDone = true
                    if (waitForTitle || progressive), let result {
                        logo = result
                        if published { publish(settled: shown?.settled == true) }
                    }
                    waitForTitle = false
                case .titleLimit: waitForTitle = false
                case .deadline: expired = true; waitForTitle = false
                }
                if tryPreview, !previewStarted, image == nil, assets.count > 1 {
                    previewStarted = true
                    let low = assets[1]
                    group.addTask { .preview(await cache.load(low, api: api)) }
                }
            }
            group.cancelAll()
        }
    }
}

struct CoverLayers<Identity: Hashable, Content: View>: View {
    let identity: Identity
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            content.compositingGroup()
                .blendMode(.plusLighter)
                .id(identity)
                .transition(reduced ? .identity : .opacity)
        }
        .compositingGroup()
        .animation(reduced ? nil : .easeInOut(duration: 0.18), value: identity)
    }
}
