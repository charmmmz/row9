import SwiftUI

enum TVListPage: String {
    case search, library

    func storageKey(for api: NastoolAPIClient) -> String {
        // A signed-in workspace provides a key scoped by both server and account.
        (api.homeLayoutKey ?? "tv.guest") + "." + rawValue + ".list"
    }
}

struct TVLayoutButton: View {
    let list: Bool
    let name: String
    let identifier: String
    var alternative = "网格"
    let change: () -> Void

    var body: some View {
        let destination = list ? alternative : "列表"
        Button(destination, systemImage: list ? "square.grid.2x2" : "list.bullet", action: change)
            .buttonStyle(TVButton())
            .fixedSize()
            .accessibilityLabel(name + "切换到" + destination)
            .accessibilityIdentifier("layout." + identifier)
    }
}

struct TVListFilm: Identifiable {
    let film: CompanionFilm
    var program: ForYouItem?
    var showsLibraryStatus = true
    var id: String { film.id }
    var poster: String? { program?.imagePath?.filmText ?? film.image?.filmText }
    var backdrop: String? { program?.heroPath?.filmText ?? film.art }

    var accessibilityTitle: String {
        let formats = film.listFormats
        let marks = formats?.marks.map(\.label).joined(separator: " ")
        return filmLine(film.title, original, facts, status, formats?.text, marks, formats?.codec, formats?.channels)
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

    var status: String {
        if let progress = program?.progressPercent, progress.isFinite, progress > 0 {
            return "已看 \(Int(min(100, progress)))%"
        }
        if (program?.local ?? film.local) == true {
            return showsLibraryStatus ? "已入库" : ""
        }
        return film.task?.summary ?? ""
    }

    var original: String? {
        let name = program?.secondTitle ?? film.original_title?.filmText
        return name == film.title ? nil : name
    }
}

/// Each shelf owns its preview. Leaving it for the toolbar or a detail page keeps the last still.
struct TVFilmRows: View {
    let items: [TVListFilm]
    let identifier: String
    let open: (CompanionFilm) -> Void
    @FocusState private var focused: String?
    @State private var selected: String?
    @State private var returnTo: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let active = items.contains(where: { $0.id == selected }) ? selected : items.first?.id
        LazyVStack(spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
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
                .accessibilityLabel(filmLine(String(index + 1), item.accessibilityTitle))
                .accessibilityHint("按确定查看作品详情")
                .accessibilityIdentifier(identifier + "." + item.id)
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

private struct TVFilmBand: View {
    let item: TVListFilm
    let index: Int
    let expanded: Bool
    private let height: CGFloat = 248
    private var film: CompanionFilm { item.film }

    var body: some View {
        HStack(spacing: 28) {
            Text(String(format: "%02d", index))
                .font(.custom("Baskerville-Italic", fixedSize: expanded ? 56 : 41))
                .foregroundStyle(expanded ? Cinema.accent : Cinema.quiet)
                .lineLimit(1).minimumScaleFactor(0.6).frame(width: 79)
            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    Text(film.title).font(Cinema.heading(47)).lineLimit(item.original == nil ? 2 : 1)
                        .minimumScaleFactor(0.72)
                    if let original = item.original {
                        Text(original).font(.custom("Baskerville-Italic", fixedSize: 30)).lineLimit(1)
                    }
                    Text(item.facts).font(.system(size: 27)).foregroundStyle(Cinema.quiet).lineLimit(1)
                    information
                }.frame(maxWidth: 760, alignment: .leading)
            } else {
                TVArtwork(path: item.poster ?? item.backdrop, size: .thumbnail)
                    .frame(width: 66, height: 90).clipShape(.rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 7) {
                    Text(film.title).font(.system(size: 33, weight: .semibold)).lineLimit(1)
                    Text(filmLine(film.kind, item.season, item.original))
                        .font(.system(size: 25)).foregroundStyle(Cinema.quiet).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                information
                Text(film.released ?? "").font(.custom("Baskerville", fixedSize: 34)).monospacedDigit()
                    .foregroundStyle(Cinema.quiet).frame(width: 95)
            }
            if expanded { Spacer(minLength: 0) }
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
        .frame(height: height)
        .background {
            if expanded {
                TVListBackdrop(path: item.backdrop, poster: item.poster)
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
        .frame(height: expanded ? height : 115)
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
    let path: String?
    let poster: String?
    @Environment(CompanionSession.self) private var session
    @Environment(TVNavigation.self) private var nav
    @State private var scene: StillImage?
    @State private var loaded: URL?

    var body: some View {
        let api = session.api
        let url = TVArtwork.url(for: path, baseURL: api.baseURL)
        GeometryReader { proxy in
            LineupBackdrop(scene: scene, active: true, width: proxy.size.width)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            guard url != loaded else { return }
            scene = nil
            loaded = nil
            guard let url else { return }
            // Avoid loading each intermediate backdrop during a fast remote scroll.
            do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
            let posterURL = TVArtwork.url(for: poster, baseURL: api.baseURL)
            let image = await nav.artwork.lineup.backdrop(url, poster: posterURL, scale: 2, api: api)
            guard !Task.isCancelled, let image else { return }
            scene = image
            loaded = url
        }
    }
}
