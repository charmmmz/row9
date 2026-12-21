import SwiftUI

struct WeeklyFestival {
    let genre: String
    let films: [ForYouItem]
    let posters: [ForYouItem]
    let caption: String

    var label: String {
        let translated = HomeDetailSubtitle.genres([genre])
        return translated == genre ? "类型精选" : translated ?? "类型精选"
    }

    init?(sections: [ForYouSection], available: Set<String>, date: Date = Date(), timeZone: TimeZone = .current) {
        // Match discoverModel.festival: Monday in the viewer's local calendar, not elapsed hours.
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        guard let start = calendar.date(from: DateComponents(year: 1969, month: 12, day: 29)),
              let days = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day,
              days >= 0 else { return nil }
        let week = days / 7
        var groups: [String: [String: ForYouItem]] = [:]
        for section in sections where !["continue", "saved", "trending"].contains(section.id) {
            // Web displays ten per shelf. The larger mobile feed also supplies Tonight's draw.
            for item in section.items.prefix(10) where item.local && !item.isTV && item.progressPercent == 0
                && available.contains(item.key) {
                let identity = item.tmdbID.nilIfEmpty.map { "MOV:" + $0 } ?? "local:" + item.itemID
                for name in item.genres {
                    let genre = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !genre.isEmpty { groups[genre, default: [:]][identity] = item }
                }
            }
        }
        let genres = groups.filter { $0.value.count >= 3 }.keys.sorted()
        guard !genres.isEmpty else { return nil }
        let genre = genres[week % genres.count]
        guard let candidates = groups[genre] else { return nil }
        let all = candidates.values.sorted { $0.key < $1.key }
        let startIndex = week % all.count
        let films = Array((all[startIndex...] + all[..<startIndex]).prefix(6))
        self.genre = genre
        self.films = films
        let illustrated = films.filter { $0.imagePath?.filmText != nil }
        posters = Array((illustrated + films.filter { $0.imagePath?.filmText == nil }).prefix(3))
        let years = films.compactMap { $0.year?.filmText }.filter { $0.wholeMatch(of: /[1-9][0-9]{3}/) != nil }
        let count = "\(films.count) 部"
        if years.count == films.count, let first = years.min(), let last = years.max() {
            caption = (first == last ? first : "\(first) – \(last)") + "　·　" + count
        } else {
            caption = count
        }
    }
}

struct FestivalShelf: View {
    let festival: WeeklyFestival
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let show: (ForYouItem) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded = false
    @State private var hasExpanded = false
    @State private var wideGrid = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("本周影展").font(Cinema.heading(23)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("取自个人片库").font(.caption).foregroundStyle(Cinema.quiet)
            }
            .padding(.bottom, 12)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 22) {
                        copy(compact: false)
                        toggle
                    }
                    .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 24)
                    fan(compact: false).frame(minWidth: 250)
                }
                .padding(.horizontal, 32)
                .frame(minWidth: 530)
                VStack(spacing: 12) {
                    copy(compact: true)
                    fan(compact: true)
                    toggle
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 26)
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color(red: 1, green: 0.985, blue: 0.94))
            .background { backdrop }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            let columns = typeSize.isAccessibilitySize ? 2 : wideGrid ? festival.films.count : 3
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading),
                                     count: columns), spacing: 18) {
                ForEach(festival.films) { film in
                    FilmPosterButton(title: film.headline, year: film.year, image: expanded || hasExpanded ? film.imagePath : nil,
                                     api: api, baseURL: baseURL) { show(film) }
                }
            }
            .padding(.top, 18)
            .cinemaReveal(expanded)
            .onChange(of: expanded) { if expanded { hasExpanded = true } }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > 720 } action: { wideGrid = $0 }
        .foregroundStyle(Cinema.ink)
        .padding(.horizontal, 18)
    }

    private func copy(compact: Bool) -> some View {
        VStack(alignment: compact ? .center : .leading, spacing: 7) {
            HStack(spacing: 10) {
                rule
                Text(festival.label).font(.footnote.weight(.semibold)).tracking(1.4)
                if compact { rule }
            }
            .foregroundStyle(Color(red: 1, green: 0.9, blue: 0.83))
            Text(festival.genre)
                .font(.custom("Baskerville-Italic", size: compact ? 49 : 64, relativeTo: .largeTitle))
                .tracking(-1.5).lineLimit(2).minimumScaleFactor(0.6)
                .multilineTextAlignment(compact ? .center : .leading)
            Text(festival.caption).font(.subheadline).monospacedDigit().opacity(0.9)
        }
        .accessibilityElement(children: .combine)
    }

    private var rule: some View {
        Color(red: 1, green: 0.59, blue: 0.4).frame(width: 24, height: 2).accessibilityHidden(true)
    }

    private var toggle: some View {
        CinemaDisclosureButton(expanded: $expanded, title: expanded ? "收起片单" : "展开片单",
                               color: Color(red: 0.13, green: 0.1, blue: 0.08))
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 18)
            .background(Color(red: 1, green: 0.98, blue: 0.94), in: Capsule())
    }

    private var backdrop: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.52, green: 0.36, blue: 0.22),
                                    Color(red: 0.15, green: 0.1, blue: 0.09)],
                           center: UnitPoint(x: 0.76, y: 0.28), startRadius: 0, endRadius: 440)
            if let film = festival.posters.first, let path = film.heroPath, path != film.imagePath {
                HomeAuthenticatedRemoteImage(path: path, baseURL: baseURL, api: api, framing: .cover)
                    .opacity(0.45)
            }
            LinearGradient(colors: [.black.opacity(0.78), .black.opacity(0.12)], startPoint: .topLeading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }

    private func fan(compact: Bool) -> some View {
        Color.clear.aspectRatio(compact ? 1.2 : 1.36, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let size = proxy.size
                    ForEach(Array(festival.posters.enumerated()), id: \.element.key) { index, film in
                        let center = index == 0
                        let side: CGFloat = center ? 0 : index == 1 ? -1 : 1
                        let width = size.width * (center ? (compact ? 0.46 : 0.4) : (compact ? 0.41 : 0.38))
                        FestivalPrint(film: film, api: api, baseURL: baseURL, side: side, width: width) { show(film) }
                            .frame(width: width, height: width * 1.5)
                            .rotationEffect(.degrees(center ? -2 : 12 * side), anchor: UnitPoint(x: 0.5, y: 0.85))
                            .position(x: size.width / 2 + side * width * 0.57,
                                      y: size.height * (center ? 0.085 : 0.15) + width * 0.75)
                            .zIndex(center ? 1 : 0)
                    }
                }
            }
            .frame(maxWidth: 470)
    }
}

private struct FestivalPrint: View {
    let film: ForYouItem
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let side: CGFloat
    let width: CGFloat
    let action: () -> Void
    @State private var failedPath: String?

    var body: some View {
        Button(action: action) {
            ZStack {
                LinearGradient(colors: [Color(red: 0.4, green: 0.25, blue: 0.2),
                                        Color(red: 0.15, green: 0.1, blue: 0.09)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image = film.imagePath?.filmText, image != failedPath {
                    HomeAuthenticatedRemoteImage(path: image, baseURL: baseURL, api: api, onPrimaryFailure: { failedPath = image })
                } else {
                    Text(film.headline)
                        .font(.custom("Baskerville-SemiBold", size: min(20, width * 0.14), relativeTo: .headline))
                        .lineLimit(5).minimumScaleFactor(0.75)
                        .frame(width: width * (side == 0 ? 0.84 : 0.52))
                        .offset(x: side * width * 0.19)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .shadow(color: .black.opacity(0.5), radius: 10, y: 9)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filmLine(film.headline, film.year))
        .accessibilityHint("查看详情")
    }
}
