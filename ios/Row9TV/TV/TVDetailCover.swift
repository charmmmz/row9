import SwiftUI

/// Derive the artwork request from the two detail responses already in flight.
/// A missing library logo and a library request that hasn't finished are different.
struct TVTitleSource: Equatable {
    let key: String
    let local: String?
    let online: String?
    let pending: Bool

    init(film: CompanionFilm, canReadLibrary: Bool, legacy: Bool, local: String?, online: String?,
         loadingLibrary: Bool, loadingCatalog: Bool) {
        key = film.logoKey(library: canReadLibrary, legacy: legacy)
        let waitForLibrary = canReadLibrary && loadingLibrary
        self.local = canReadLibrary && !legacy ? local : nil
        self.online = waitForLibrary || legacy ? nil : online
        pending = !legacy && (waitForLibrary || loadingCatalog)
    }

    func url(baseURL: URL, failed: Set<URL>) -> URL? {
        FilmCatalog.titleLogo(local: local, online: online, baseURL: baseURL, failed: failed)
    }
}

struct TVDetailCover: View {
    let film: CompanionFilm
    let catalog: FilmCatalog?
    let episodeLabel: String?
    let details: String
    let formats: FilmFormats?
    let versionNumber: Int?
    let source: TVTitleSource
    @Environment(CompanionSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var choice: FilmLogoChoice?
    @State private var failed = Set<URL>()

    private var title: String { catalog?.title?.filmText ?? film.title }
    private var logo: UIImage? {
        choice?.key == source.key ? choice?.image : session.filmLogos.cached(source.key)
    }

    var body: some View {
        Group {
            if film.isTV { seriesHeading } else { movieHeading }
        }
        .task(id: source) { await resolveTitle() }
    }

    private var movieHeading: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleMark
            originalTitle
            let facts = filmLine(catalog?.year?.filmText ?? film.released, catalog?.detailRuntime,
                                 catalog?.genres?.prefix(2).joined(separator: " / "),
                                 catalog?.countries?.joined(separator: "、"), catalog?.languages?.joined(separator: "、"))
            if !facts.isEmpty {
                Text(facts).font(.system(size: 29, weight: .medium))
                    .lineLimit(2).minimumScaleFactor(0.85).padding(.top, 20)
            }
            formatLine
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
        .frame(width: 855, alignment: .leading)
        .frame(minHeight: 364)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.movie.hero")
    }

    private var seriesHeading: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleMark
            HStack(spacing: 10) {
                if let episodeLabel {
                    Text(episodeLabel).monospacedDigit().fixedSize()
                    if !details.isEmpty { Text("·") }
                }
                if !details.isEmpty { Text(details).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .font(.system(size: 30, weight: .medium))
            .frame(height: 40, alignment: .leading)
            .padding(.top, 30)
            // Keep the actions and the strip still when selecting a file with different marks.
            formatLine.frame(minHeight: 51, alignment: .bottomLeading)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 7, y: 3)
        .frame(width: 855, height: 315, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.series.hero")
    }

    private var titleMark: some View {
        Group {
            if let logo {
                Image(uiImage: logo).renderingMode(.original).resizable().scaledToFit()
            } else {
                Text(title).font(Cinema.heading(68)).lineLimit(2).minimumScaleFactor(0.52)
            }
        }
        .frame(width: film.isTV ? 590 : 615, height: film.isTV ? 134 : 150,
               alignment: .bottomLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title)).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(logo == nil ? "detail.title.text" : "detail.title.logo")
    }

    @ViewBuilder private var originalTitle: some View {
        if let original = (catalog?.original_title ?? film.original_title)?.filmText, original != title {
            Text(original).font(.system(size: 28, design: .serif).italic())
                .lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white.opacity(0.86))
                .padding(.top, 16)
        }
    }

    @ViewBuilder private var formatLine: some View {
        if versionNumber != nil || formats?.isEmpty == false {
            HStack(spacing: 15) {
                if let versionNumber {
                    Text("版本 \(versionNumber)")
                        .font(.system(size: 25, weight: .semibold)).foregroundStyle(Cinema.accent)
                        .fixedSize().accessibilityIdentifier("detail.cover.version")
                }
                if let formats, !formats.isEmpty {
                    if versionNumber != nil {
                        Circle().fill(Cinema.quiet).frame(width: 5, height: 5).accessibilityHidden(true)
                    }
                    FilmListFormats(formats: formats, detail: true)
                }
            }.padding(.top, film.isTV ? 16 : 21)
        }
    }

    private func resolveTitle() async {
        let cache = session.filmLogos
        if choice?.key != source.key {
            failed.removeAll()
            choice = FilmLogoChoice(key: source.key, cached: cache.cached(source.key))
        }
        guard choice?.ready == false else { return }
        while let url = source.url(baseURL: session.api.baseURL, failed: failed) {
            let image = await cache.load(url, for: source.key, using: session.api)
            guard !Task.isCancelled, choice?.key == source.key, session.filmLogos === cache else { return }
            if let image {
                withAnimation(TVMotion.change(reduced)) { choice?.finish(image) }
                return
            }
            failed.insert(url)
        }
        if !source.pending { choice?.finish(nil) }
    }
}
