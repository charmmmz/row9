import SwiftUI

struct WeeklyFestival {
    let genre: String
    let films: [ForYouItem]
    var label: String { HomeDetailSubtitle.genres([genre]) ?? genre }

    func index(for key: String?) -> Int {
        films.firstIndex { $0.key == key } ?? (films.count - 1) / 2
    }

    var initialPosters: ArraySlice<ForYouItem> {
        let center = index(for: nil)
        return films[(center - 1)...(center + 1)]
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
    }
}

// Match festivalSlide.ts. The active film moves to the leading or trailing slot at the ends.
struct FestivalPosterPosition {
    let x: CGFloat
    let opacity: Double
    let depth: CGFloat
    let tilt: Double

    init(index: Int, position: CGFloat, count: Int) {
        func slot(_ focus: Int) -> (x: CGFloat, opacity: CGFloat) {
            let offset = index - max(1, min(focus, count - 2))
            if abs(offset) > 1 { return (offset < 0 ? -1.48 : 1.48, 0) }
            if focus == 0 { return ([-0.61, 0.37, 1.06][offset + 1], 1) }
            if focus == count - 1 { return ([-1.06, -0.37, 0.61][offset + 1], 1) }
            return (CGFloat(offset), 1)
        }
        let from = slot(Int(floor(position)))
        let to = slot(Int(ceil(position)))
        let t = position - floor(position)
        x = from.x + (to.x - from.x) * t
        opacity = from.opacity + (to.opacity - from.opacity) * t
        let delta = CGFloat(index) - position
        let distance = min(2.2, abs(delta))
        depth = min(distance, 1) + max(0, distance - 1) * 0.76
        tilt = (delta < 0 ? -1 : 1) * depth * 5.72
    }
}

struct FestivalShelf: View {
    let festival: WeeklyFestival
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let artwork: LineupArtwork
    let show: (ForYouItem) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 180
    @State private var selected: String?
    @State private var wide = false
    @State private var drag: CGFloat = 0

    private var index: Int { festival.index(for: selected) }
    private var last: Int { festival.films.count - 1 }
    private var motion: Animation? { reduced ? nil : .easeInOut(duration: 0.22) }

    var body: some View {
        let item = festival.films[index]
        GeometryReader { proxy in
            let size = proxy.size
            let margin = max(12, size.width * 0.045)
            let center = size.width * (wide ? 0.77 : 0.74)
            let width = min(size.width * (wide ? 0.138 : 0.159), wide ? 94 : 55)
            ZStack(alignment: .topLeading) {
                copy(item)
                    .frame(width: size.width * (wide ? 0.49 : 0.45), height: size.height - 85, alignment: .topLeading)
                    .padding(.top, 16).padding(.leading, margin)
                posters(width: width)
                    .position(x: center, y: size.height * (wide ? 0.42 : 0.34))
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(alignment: .top) {
                FestivalSwipe { pan in
                    let stride = max(44, width * 0.84)
                    let distance = -pan.translation(in: pan.view).x
                    switch pan.state {
                    case .changed:
                        if !reduced { drag = max(-1, min(1, distance / stride)) }
                    case .ended:
                        drag = 0
                        if abs(distance) >= stride * 0.38 || abs(pan.velocity(in: pan.view).x) > 350 {
                            select(index + (distance > 0 ? 1 : -1))
                        }
                    default:
                        drag = 0
                    }
                }
                .frame(height: size.height - 60)
            }
            .overlay(alignment: .bottomLeading) {
                FestivalActions(item: item)
                    .padding(.horizontal, margin).padding(.bottom, 15)
            }
            .overlay {
                controls
                    .position(x: center, y: wide ? size.height - 22 : size.height * 0.64)
            }
            .background {
                FestivalBackdrop(item: item, api: api, baseURL: baseURL, artwork: artwork)
                    .id(item.heroPath)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(height: max(wide ? 200 : 180, height))
        .onGeometryChange(for: Bool.self) { $0.size.width >= 530 } action: { wide = $0 }
        .foregroundStyle(Cinema.ink)
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 18)
    }

    private func copy(_ item: ForYouItem) -> some View {
        let duration = item.runtimeMinutes > 0 ? "\(item.runtimeMinutes) 分钟" : nil
        let note = wide ? item.secondTitle ?? duration ?? "已入库" : "已入库"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: wide ? 10 : 6) {
                Cinema.accent.frame(width: wide ? 23 : 15, height: 2)
                Text("本周影展").font(.footnote.weight(.semibold)).tracking(0.6)
                    .layoutPriority(1).accessibilityAddTraits(.isHeader)
                Rectangle().fill(.white.opacity(0.4)).frame(width: 1, height: 12)
                Text(festival.label).font(.caption).opacity(0.9)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            Spacer(minLength: 4)
            Button { show(item) } label: {
                Text(item.headline)
                    .font(.custom("Baskerville-SemiBold", size: wide ? 35 : 23, relativeTo: .title))
                    .lineLimit(wide ? 1 : 2).minimumScaleFactor(0.68)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看影片详情")
            .accessibilityIdentifier("festival.details")
            Text(filmLine(item.year, typeSize.isAccessibilitySize && item.year?.nilIfEmpty != nil ? nil : note))
                .font(wide ? .subheadline : .caption).lineLimit(1).minimumScaleFactor(0.8)
                .opacity(0.88).padding(.top, 4)
            if wide, !typeSize.isAccessibilitySize, let overview = item.overview?.filmText {
                Text(overview).font(.subheadline).lineLimit(1).padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
    }

    private func posters(width: CGFloat) -> some View {
        let position = max(0, min(CGFloat(last), CGFloat(index) + drag))
        return ZStack {
            ForEach(Array(festival.films.enumerated()), id: \.element.key) { i, item in
                let slot = FestivalPosterPosition(index: i, position: position, count: festival.films.count)
                let visible = abs(i - max(1, min(index, last - 1))) <= 1
                Button { select(i) } label: {
                    FestivalPrint(item: item, api: api, baseURL: baseURL, artwork: artwork, width: width)
                        .overlay(.black.opacity(slot.depth * 0.24))
                        .clipShape(RoundedRectangle(cornerRadius: wide ? 7 : 4))
                        .shadow(color: .black.opacity(0.4), radius: 6, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(i + 1) 部，\(item.headline)")
                .accessibilityIdentifier("festival.poster.\(i + 1)")
                .accessibilityAddTraits(i == index ? .isSelected : [])
                .accessibilityHidden(!visible)
                .allowsHitTesting(visible)
                .scaleEffect(1 - slot.depth * 0.19)
                .rotationEffect(.degrees(slot.tilt))
                .offset(x: width * slot.x, y: slot.depth * width * 0.045)
                .opacity(slot.opacity)
                .zIndex(3 - slot.depth)
            }
        }
        .animation(drag == 0 ? motion : nil, value: position)
    }

    private func select(_ next: Int) {
        guard festival.films.indices.contains(next) else { return }
        selected = festival.films[next].key
    }

    private var controls: some View {
        HStack(spacing: 7) {
            if wide { arrow(-1) }
            Text(String(format: "%02d / %02d", index + 1, last + 1))
                .font(.caption2.weight(.medium)).monospacedDigit().lineLimit(1)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .accessibilityLabel("第 \(index + 1) 部，共 \(last + 1) 部")
            if wide { arrow(1) }
        }
        .fixedSize()
    }

    private func arrow(_ step: Int) -> some View {
        Button { select(index + step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.footnote.weight(.semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(step < 0 ? "上一部" : "下一部")
        .disabled(!festival.films.indices.contains(index + step))
    }
}

// Observe only the artwork band. A competing SwiftUI drag can swallow vertical scrolling
// in the feed, and the action buttons need their own gestures.
private struct FestivalSwipe: UIViewRepresentable {
    let handle: (UIPanGestureRecognizer) -> Void

    func makeUIView(context: Context) -> Area {
        let area = Area()
        area.isUserInteractionEnabled = false
        return area
    }

    func updateUIView(_ area: Area, context: Context) { area.handle = handle }

    final class Area: UIView, UIGestureRecognizerDelegate {
        var handle: ((UIPanGestureRecognizer) -> Void)?
        private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pan.view?.removeGestureRecognizer(pan)
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    pan.maximumNumberOfTouches = 1
                    pan.delegate = self
                    scroll.addGestureRecognizer(pan)
                    return
                }
                ancestor = view.superview
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            bounds.contains(touch.location(in: self))
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let v = pan.velocity(in: self)
            return abs(v.x) > abs(v.y) * 1.2
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            otherGestureRecognizer === (pan.view as? UIScrollView)?.panGestureRecognizer
        }

        @objc private func dragged() { handle?(pan) }
    }
}

private struct FestivalActions: View {
    let item: ForYouItem
    @Environment(CompanionSession.self) private var session: CompanionSession?

    var body: some View {
        if let session {
            let film = CompanionFilm(home: item.resumeDetailItem)
            let target = session.canWatchLater ? WatchTarget(movie: item) : nil
            let favorite = session.canFavorite && film.favoriteKey != nil
            VStack(alignment: .leading, spacing: 4) {
                if target != nil {
                    WatchLaterError(store: session.watchLater)
                }
                if favorite, let error = session.favorites.error {
                    Text(error).font(.footnote).padding(6)
                        .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 8))
                }
                HStack(spacing: 9) {
                    if let target {
                        WatchLaterButton(store: session.watchLater, target: target, season: 1,
                                         placement: .festival)
                    }
                    if favorite {
                        FavoriteHeart(session: session, film: film, compact: true)
                    }
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 380, alignment: .leading)
        }
    }
}

private struct FestivalBackdrop: View {
    let item: ForYouItem
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let artwork: LineupArtwork
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var scene: StillImage?

    var body: some View {
        let path = HomeImageURLResolver.resolvedURL(path: item.heroPath, baseURL: baseURL)
        let poster = HomeImageURLResolver.resolvedURL(path: item.imagePath, baseURL: baseURL)
        ZStack {
            LinearGradient(colors: [Color(red: 0.13, green: 0.09, blue: 0.1),
                                    Color(red: 0.45, green: 0.27, blue: 0.21),
                                    Color(red: 0.13, green: 0.09, blue: 0.08)],
                           startPoint: .leading, endPoint: .trailing)
            if let scene {
                FramedStill(scene, mode: .cover)
                    .mask(LinearGradient(colors: [.clear, .black, .black, .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .opacity(0.9)
            }
            LinearGradient(colors: [.black.opacity(0.7), .black.opacity(0.56), .black.opacity(0.13), .black.opacity(0.28)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.black.opacity(0.77), .clear],
                           startPoint: .bottom, endPoint: UnitPoint(x: 0.5, y: 0.26))
        }
        .accessibilityHidden(true)
        .task(id: path, priority: .utility) {
            let loaded = await artwork.backdrop(path, poster: poster, scale: scale, api: api)
            guard !Task.isCancelled else { return }
            withAnimation(reduced ? nil : .easeInOut(duration: 0.22)) { scene = loaded }
        }
    }
}

private struct FestivalPrint: View {
    let item: ForYouItem
    let api: any AuthenticatedImageAPI
    let baseURL: URL?
    let artwork: LineupArtwork
    let width: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var poster: CGImage?

    var body: some View {
        let path = HomeImageURLResolver.resolvedURL(path: item.imagePath, baseURL: baseURL)
        LinearGradient(colors: [Color(red: 0.4, green: 0.25, blue: 0.2), Color(red: 0.15, green: 0.1, blue: 0.09)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: width, height: width * 1.5)
            .overlay {
                if let poster {
                    Image(decorative: poster, scale: scale).resizable().scaledToFill()
                } else {
                    Text(item.headline)
                        .font(.custom("Baskerville-SemiBold", size: max(10, width * 0.16), relativeTo: .caption))
                        .multilineTextAlignment(.center)
                        .lineLimit(5).minimumScaleFactor(0.75).padding(4)
                }
            }
            .task(id: path) {
                poster = nil
                let image = await artwork.thumbnail(path, size: 144, scale: scale, api: api)
                if !Task.isCancelled { poster = image }
            }
    }
}
