import SwiftUI

#if os(iOS)
struct CreditPortrait: View {
    let api: NastoolAPIClient
    let name: String
    let image: String?
    var fallback: String? = nil
    let size: CGFloat
    @State private var failed = Set<String>()

    var body: some View {
        Group {
            if let path = [image, fallback].compactMap({ $0?.filmText }).first(where: { !failed.contains($0) }) {
                HomeAuthenticatedRemoteImage(path: path, baseURL: api.baseURL, api: api,
                                             onPrimaryFailure: { failed.insert(path) }, framing: .portrait)
            } else {
                let initials = name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
                Cinema.wash.overlay {
                    Text(String(initials).uppercased()).font(.title2.weight(.medium))
                        .foregroundStyle(Cinema.quiet).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
        }
        .frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
}

#endif

struct PersonProfile: Decodable {
    let id: String
    let biography, image: String?
}

#if os(iOS)
struct FilmographySheet: View {
    struct Person: Identifiable {
        let id: Int
        let name: String
        let image: String?
        let link: URL

        init?(_ credit: FilmCatalog.Credit) {
            guard let id = credit.personID, let link = URL(string: "https://www.themoviedb.org/person/\(id)") else { return nil }
            self.id = id
            self.link = link
            name = credit.name
            image = credit.image
        }

        func profile(using api: NastoolAPIClient) async -> PersonProfile? {
            guard let result: PersonProfile = try? await api.companion("discover/people/\(id)/profile"),
                  result.id == String(id), !Task.isCancelled else { return nil }
            return result
        }
    }

    let session: CompanionSession
    let person: Person
    @State private var kind: String
    @State private var profile: PersonProfile?
    @Environment(\.dismiss) private var dismiss

    init(session: CompanionSession, person: Person, isTV: Bool) {
        self.session = session
        self.person = person
        _kind = State(initialValue: isTV ? "TV" : "MOV")
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                header
                if let biography = profile?.biography?.filmText {
                    PersonBiography(text: biography)
                }
                Section {
                    FilmographyList(session: session, personID: person.id, kind: kind).id(kind)
                } header: {
                    CinemaFilter(items: [("MOV", "电影"), ("TV", "剧集")], selection: $kind)
                        .padding(.bottom, 8).background(Cinema.paper)
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 12)
        .foregroundStyle(Cinema.ink).background(Cinema.paper)
        .presentationDragIndicator(.visible)
        .presentationBackground(Cinema.paper)
        .task(id: person.id) {
            guard session.canReadPersonProfile else { return }
            profile = await person.profile(using: session.api)
        }
    }

    private var header: some View {
        Link(destination: person.link) {
            VStack(spacing: 12) {
                CreditPortrait(api: session.api, name: person.name, image: person.image,
                               fallback: profile?.image, size: 80)
                VStack(spacing: 5) {
                    Text(person.name).font(.title2.bold()).foregroundStyle(Cinema.ink)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text("TMDB").tracking(0.5)
                        Image(systemName: "arrow.up.right").imageScale(.small)
                    }.font(.caption.weight(.semibold)).foregroundStyle(Cinema.accent)
                }
            }.contentShape(Rectangle())
        }
        .accessibilityLabel("在 TMDB 查看\(person.name)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("person.tmdb")
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").foregroundStyle(Cinema.quiet)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("关闭作品列表").padding(.trailing, -10)
        }
        .buttonStyle(.plain)
    }
}

private struct PersonBiography: View {
    let text: String
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var previewHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 19

    var body: some View {
        let paragraph = Text(verbatim: text).font(.subheadline).lineSpacing(4).foregroundStyle(Cinema.quiet)
        let truncated = previewHeight > 0 && fullHeight > previewHeight + 1
        let inline = !expanded && !typeSize.isAccessibilitySize
        ZStack(alignment: .bottomTrailing) {
            paragraph
                .lineLimit(previewHeight == 0 || (!expanded && typeSize.isAccessibilitySize) ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    paragraph.lineLimit(3).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                    paragraph.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .frame(height: expanded || !truncated ? nil : previewHeight, alignment: .top)
                .clipped()
                .padding(.bottom, truncated && !inline ? 44 : 0)
            if truncated {
                HStack(spacing: 4) {
                    Text("…").font(.subheadline).foregroundStyle(Cinema.quiet)
                        .opacity(inline ? 1 : 0).accessibilityHidden(true)
                    CinemaDisclosureButton(expanded: $expanded, title: expanded ? "收起" : "展开")
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel(expanded ? "收起简介" : "展开简介")
                }
                .background {
                    if inline {
                        Cinema.paper.frame(height: lineHeight + 2)
                            .background(alignment: .leading) {
                                LinearGradient(colors: [Cinema.paper.opacity(0), Cinema.paper],
                                               startPoint: .leading, endPoint: .trailing)
                                    .frame(width: lineHeight).offset(x: -lineHeight)
                            }
                    }
                }
                .offset(y: inline ? (44 - lineHeight) / 2 : 0)
            }
        }
        .padding(.bottom, truncated && !inline ? 4 : 16)
    }
}

private struct FilmographyList: View {
    let session: CompanionSession
    let personID: Int
    let kind: String
    @State private var works = FilmographyResults()
    @State private var selected: CompanionFilm?

    var body: some View {
        LazyVStack(spacing: 0) { rows }
            .sheet(item: $selected) { film in MovieSheet(session: session, film: film) }
    }

    @ViewBuilder private var rows: some View {
        ForEach(works.items) { film in
            Button { selected = film } label: {
                HStack(spacing: 14) {
                    HomeAuthenticatedRemoteImage(path: film.image, baseURL: session.api.baseURL, api: session.api)
                        .frame(width: 48, height: 72).clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(film.title).font(.headline)
                        let subtitle = filmLine(film.released, film.role)
                        if !subtitle.isEmpty {
                            Text(subtitle).font(.subheadline).foregroundStyle(Cinema.quiet)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet)
                }
                .padding(.vertical, 11).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("work." + film.id)
            .overlay(alignment: .bottom) { Divider() }
        }
        if works.failed {
            Button { works.retry() } label: {
                Label("作品加载失败，点击重试", systemImage: "arrow.clockwise").padding()
            }.tint(Cinema.accent)
        } else if let page = works.nextPage {
            CinemaLoading(works.items.isEmpty ? "正在加载作品" : "正在加载更多").padding()
                .task {
                    await works.loadNext(session.api, personID: personID, kind: kind)
                }
                .id(page)
        } else if works.items.isEmpty {
            ContentUnavailableView("暂无相关作品", systemImage: "film")
        }
    }
}

#endif

@MainActor @Observable
final class FilmographyResults {
    private(set) var items: [CompanionFilm] = []
    private(set) var nextPage: Int? = 1
    private(set) var failed = false
    private var loading = false

    func retry() { failed = false }

    func loadNext(_ api: NastoolAPIClient, personID: Int, kind: String) async {
        guard let page = nextPage, !loading, !failed else { return }
        loading = true
        defer { loading = false }
        do {
            let result: CompanionPage = try await api.companion(
                "discover/people/\(personID)", query: ["kind": kind, "page": String(page)])
            try Task.checkCancellation()
            var seen = Set(items.map(\.id))
            items += result.items.filter { seen.insert($0.id).inserted }
            nextPage = result.more == true && !result.items.isEmpty && page < 500 ? page + 1 : nil
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
