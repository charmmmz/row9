import SwiftUI

struct CompanionColumns<Item: Identifiable, Master: View, Detail: View>: View {
    let items: [Item]
    @Binding var selected: Item.ID?
    var compactSheet = false
    var fullWidthWhenEmpty = false
    @ViewBuilder let master: (Item.ID?) -> Master
    @ViewBuilder let detail: (Item, Bool) -> Detail
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geometry in
            let wide = size == .regular && geometry.size.width >= 680 && !typeSize.isAccessibilitySize
                && !(fullWidthWhenEmpty && items.isEmpty)
            let active = items.first { $0.id == selected } ?? (wide ? items.first : nil)
            let useSheet = compactSheet && !wide
            let inline = useSheet ? nil : active
            HStack(alignment: .top, spacing: 0) {
                master(inline?.id)
                    .frame(width: wide ? geometry.size.width * 0.44 : geometry.size.width)
                    .frame(width: !wide && inline != nil ? 0 : nil)
                    .clipped().accessibilityHidden(!wide && inline != nil)
                if wide { Divider() }
                if let active = inline {
                    detail(active, wide)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .id(active.id)
                } else if wide {
                    // Wide layouts select the first result automatically. Only the master has a status.
                    Color.clear.accessibilityHidden(true)
                }
            }
            .sheet(item: Binding(
                get: { useSheet ? active : nil },
                set: { if useSheet { selected = $0?.id } }
            )) { item in
                detail(item, false)
            }
        }
        .foregroundStyle(Cinema.ink)
        .background(Cinema.paper)
    }
}

struct CompanionHeader<Actions: View>: View {
    let title: String
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        HStack(spacing: 0) {
            Text(title).font(Cinema.heading(30)).accessibilityAddTraits(.isHeader)
            Spacer()
            actions().font(.body).foregroundStyle(Cinema.quiet)
        }.buttonStyle(.plain).padding(.leading, 20).padding(.trailing, 10)
            .padding(.top, 14).padding(.bottom, 6)
    }
}

/// Apply only to the changing control or value. Async page updates keep their own transactions.
struct CinemaMotion {
    let reduced: Bool

    var press: Animation? { reduced ? nil : .easeOut(duration: 0.1) }
    var change: Animation? { reduced ? nil : .easeInOut(duration: 0.18) }
    var progress: Animation? { reduced ? nil : .easeInOut(duration: 0.22) }
    var text: ContentTransition { reduced ? .identity : .opacity }
    func digits(_ value: Double) -> ContentTransition { reduced ? .identity : .numericText(value: value) }
}

extension EnvironmentValues {
    var cinemaMotion: CinemaMotion { CinemaMotion(reduced: accessibilityReduceMotion) }
}

struct CinemaControlPress: ButtonStyle {
    @Environment(\.cinemaMotion) private var motion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(configuration.isPressed ? nil : motion.press, value: configuration.isPressed)
    }
}

struct FilmFilters: View {
    let entries: [(String, String)]
    @Binding var selection: String
    @Namespace private var indicator
    @Environment(\.cinemaMotion) private var motion

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 23) {
                ForEach(entries, id: \.0) { value, label in
                    Button {
                        selection = value
                    } label: {
                        Text(label).font(.subheadline.weight(.medium))
                            .foregroundStyle(value == selection ? Cinema.ink : Cinema.quiet)
                            .frame(minWidth: 40, minHeight: 44)
                            .overlay(alignment: .bottom) {
                                if selection == value {
                                    Capsule().fill(Cinema.vermilion).frame(height: 2)
                                        .matchedGeometryEffect(id: "selection", in: indicator)
                                        .transition(.identity)
                                }
                            }
                    }.buttonStyle(CinemaControlPress())
                        .accessibilityAddTraits(value == selection ? .isSelected : [])
                }
            }
            .animation(motion.change, value: selection)
        }.scrollIndicators(.hidden).background(alignment: .bottom) { Divider() }.padding(.horizontal, 20)
    }
}

struct CompanionField: View {
    @Binding var text: String
    let placeholder: String
    var autofocus = false
    var onClear: () -> Void = {}
    var submit: () -> Void = {}
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(Cinema.quiet)
            TextField(placeholder, text: $text).focused($focused).autocorrectionDisabled()
                .submitLabel(.search).onSubmit(submit).accessibilityIdentifier("companion.field")
            if !text.isEmpty {
                Button {
                    text = ""
                    onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Cinema.quiet).frame(
                        width: 44, height: 44)
                }.accessibilityLabel("清空")
            }
        }.padding(.leading, 12).frame(minHeight: 44)
            .background(Cinema.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(focused ? Cinema.accent : Cinema.line) }
            .padding(.horizontal, 20).padding(.vertical, 5)
            .onChange(of: autofocus, initial: true) { _, active in focused = active }
    }
}

struct MediaRowSelection: View {
    @Environment(\.cinemaMotion) private var motion
    let selected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 12).fill(Cinema.wash)
            .overlay(alignment: .trailing) {
                Capsule().fill(Cinema.accent).frame(width: 3).padding(.vertical, 12)
            }
            .opacity(selected ? 1 : 0)
            .animation(motion.change, value: selected)
            .accessibilityHidden(true)
    }
}

struct StageMark: View {
    @Environment(\.cinemaMotion) private var motion
    let state: String
    var progress: Double?
    static func isFailure(_ state: String) -> Bool {
        ["conflict", "transfer_error", "download_error", "missing", "unlinked"].contains(state)
    }

    var color: Color {
        if Self.isFailure(state) { return Cinema.failure }
        switch state {
        case "ready", "watched", "running": return Cinema.mark
        case "identify": return Cinema.accent
        default: return Cinema.quiet
        }
    }
    private var symbol: String {
        switch state {
        case "ready": "checkmark.circle"
        case "watched": "eye"
        case "match": "bookmark"
        case "queued", "awaiting": "clock"
        case "paused": "pause.circle"
        case "sorted", "indexed": "folder"
        case "submitted": "paperplane"
        case "running", "complete": "arrow.down.circle"
        case "manual": "plus"
        default: "exclamationmark.circle"
        }
    }
    var body: some View {
        ZStack {
            if state == "running", let progress {
                ZStack {
                    Circle().stroke(color.opacity(0.22), lineWidth: 2.4)
                    Circle().trim(from: 0, to: min(1, max(0, progress / 100)))
                        .stroke(color, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(motion.progress, value: progress)
                }.frame(width: 14, height: 14)
                    .transition(.opacity)
            } else {
                Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(color)
                    .contentTransition(motion.text)
                    .transition(.opacity)
            }
        }
        .animation(motion.change, value: state)
        .frame(width: 17, height: 17)
        .accessibilityLabel(InboxItem.label(state))
        .accessibilityValue(progress.map { "\(Int($0))%" } ?? "")
    }
}

enum FilmActionMetrics {
    static let height: CGFloat = 36
    static let target: CGFloat = 46
}

private extension EnvironmentValues {
    @Entry var detailSheetDetent: Binding<PresentationDetent>?
}

extension View {
    func detailSheet(detent: Binding<PresentationDetent>? = nil) -> some View {
        modifier(DetailSheetStyle(detent: detent))
    }

    func detailSheetCover(underGrabber: Bool = false) -> some View {
        modifier(DetailSheetCover(underGrabber: underGrabber))
    }
}

@available(iOS 18.0, *)
private struct DetailPageSize: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: 980, height: 800)
    }
}

private struct DetailSheetStyle: ViewModifier {
    let detent: Binding<PresentationDetent>?
    @State private var localDetent = PresentationDetent.large

    func body(content: Content) -> some View {
        let selection = detent ?? $localDetent
        let card = content
            .environment(\.detailSheetDetent, selection)
            .presentationBackground(Cinema.paper)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(28)
            .presentationContentInteraction(.resizes)
        sized(card).presentationDetents([.medium, .large], selection: selection)
    }

    @ViewBuilder private func sized(_ card: some View) -> some View {
        if #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .pad {
            card.presentationSizing(DetailPageSize())
        } else {
            card
        }
    }
}

enum DetailSheetGesture {
    static let grabber = CGSize(width: 108, height: 44)

    static func startsInHeader(_ point: CGPoint, sheet: CGRect, cover: CGRect) -> Bool {
        let handle = CGRect(x: sheet.midX - grabber.width / 2, y: sheet.minY,
                            width: grabber.width, height: grabber.height)
        return handle.contains(point) || cover.contains(point)
    }

    static func shouldCollapse(_ detent: PresentationDetent, translation: CGPoint) -> Bool {
        detent == .large && translation.y >= 56 && translation.y > abs(translation.x)
    }
}

private struct DetailSheetCover: ViewModifier {
    let underGrabber: Bool
    @Environment(\.detailSheetDetent) private var detent
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        if let detent, verticalSizeClass != .compact {
            content
                .overlay(alignment: .top) {
                    // Scroll away with the cover so the hit area never blocks pinned tabs.
                    if underGrabber {
                        let size = DetailSheetGesture.grabber
                        Color.clear.frame(width: size.width, height: size.height).contentShape(Rectangle())
                            .onTapGesture {
                                detent.wrappedValue = detent.wrappedValue == .large ? .medium : .large
                            }
                            .accessibilityHidden(true)
                    }
                }
                .background(DetailPullArea(detent: detent))
        } else {
            content
        }
    }
}

// Observe only this presentation. A SwiftUI drag on the cover can consume the sheet's own pan.
private struct DetailPullArea: UIViewRepresentable {
    let detent: Binding<PresentationDetent>

    func makeUIView(context: Context) -> Area {
        let area = Area()
        area.isUserInteractionEnabled = false
        return area
    }

    func updateUIView(_ area: Area, context: Context) {
        area.detent = detent
    }

    final class Area: UIView, UIGestureRecognizerDelegate {
        var detent: Binding<PresentationDetent>?
        private lazy var pull = UIPanGestureRecognizer(target: self, action: #selector(finished))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pull.view?.removeGestureRecognizer(pull)
            guard window != nil else { return }
            var responder = next
            while let current = responder {
                if let controller = current as? UIViewController,
                   let sheet = controller.sheetPresentationController?.presentedView, isDescendant(of: sheet) {
                    pull.delegate = self
                    pull.cancelsTouchesInView = false
                    pull.maximumNumberOfTouches = 1
                    sheet.addGestureRecognizer(pull)
                    return
                }
                responder = current.next
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard detent?.wrappedValue == .large, let sheet = pull.view else { return false }
            return DetailSheetGesture.startsInHeader(touch.location(in: sheet), sheet: sheet.bounds,
                                                     cover: convert(bounds, to: sheet))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc private func finished() {
            // Use the stationary window, since the sheet itself moves with the finger.
            guard pull.state == .ended, let window, let detent else { return }
            if DetailSheetGesture.shouldCollapse(detent.wrappedValue, translation: pull.translation(in: window)) {
                detent.wrappedValue = .medium
            }
        }
    }
}

/// The cover fills the column. Only the content below it receives horizontal insets.
struct DetailCard<Cover: View, Content: View>: View {
    let cover: Cover
    var columnWidth: CGFloat?
    var backTitle: String?
    var close: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
                .frame(height: columnWidth.map { min(390, $0 * 0.94) })
                .detailSheetCover(underGrabber: columnWidth == nil)
                .overlay(alignment: backTitle == nil ? .topTrailing : .topLeading) {
                    if let close {
                        Button(action: close) {
                            Image(systemName: backTitle == nil ? "xmark" : "chevron.left")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                .frame(width: FilmActionMetrics.height, height: FilmActionMetrics.height)
                                .background(.black.opacity(0.44), in: Circle())
                                .frame(width: FilmActionMetrics.target, height: FilmActionMetrics.target)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(backTitle.map { "返回" + $0 } ?? "关闭").padding(9)
                    }
                }
            content().padding(.horizontal, FilmBanner.inset)
        }
        .frame(width: columnWidth)
        .background(Cinema.paper).foregroundStyle(Cinema.ink)
    }
}

// A preference keeps the mask tied to the currently displayed pixels, including
// on resize, image failure and replacement. Poster fallbacks have no preference.
struct DetailShadeKey: PreferenceKey {
    static let defaultValue: DetailShade? = nil
    static func reduce(value: inout DetailShade?, nextValue: () -> DetailShade?) {
        value = value ?? nextValue()
    }
}

// Match detailShade in framing.ts. X-Row9-Faces includes padding for crops.
struct DetailShade: Equatable {
    let size: CGSize
    let box: CGRect
    let scale: CGFloat
    private var bar: CGFloat { size.height - StillLayout.detailBarHeight }
    var crossesDivider: Bool { box.maxY >= bar - 12 * scale }

    init?(size: CGSize, ratio: CGFloat, faces: CGRect?) {
        guard let faces else { return nil }
        let shot = StillLayout(size: size, ratio: ratio, mode: .detail, region: nil).frame
        let left = shot.minX + (faces.minX == 0 ? 0 : faces.minX + 0.05) * shot.width
        let right = shot.minX + (faces.maxX == 1 ? 1 : faces.maxX - 0.05) * shot.width
        let top = (faces.minY == 0 ? 0 : faces.minY + 0.10) * shot.height
        let bottom = (faces.maxY == 1 ? 1 : faces.maxY - 0.08) * shot.height
        guard right > left, bottom > top, top < size.height - StillLayout.detailBarHeight + 3 else { return nil }
        self.size = size
        box = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        scale = min(1, shot.width / 580, shot.height / 326)
    }

    // Keep the slot fixed. Move a wide logo only when it fits above the faces.
    func logoOffset(in slot: CGRect, ratio: CGFloat) -> CGFloat {
        let height = slot.width / ratio
        let room = (slot.height - height) / 2
        guard room > 0, box.minX < slot.maxX, box.maxX > slot.minX,
              box.maxY > slot.minY + room, box.minY >= slot.minY + height else { return 0 }
        return max(-room, min(0, box.minY - 6 - (slot.minY + room + height)))
    }

    var mask: some View {
        let l = box.minX, r = box.maxX, t = box.minY, b = min(box.maxY, bar + 3)
        let s = scale
        let clearTop = min(t + 6*s, b)
        let title = StillLayout.detailTitleEdge(size.width)
        let ink = min(8, ((bar - t - 26) / 6).rounded())
        return ZStack {
            fade([(l - 146*s, 15), (l - 113*s, 14), (l - 66*s, 7), (l - 18*s, 1), (l + 4*s, 0),
                  (r + 14*s, 0), (r + 56*s, 1), (r + 118*s, 5), (r + 212*s, 12), (r + 308*s, 15)])
            fade([(t - 97*s, 15), (t - 62*s, 14), (t - 40*s, 11), (t - 12*s, 6),
                  (clearTop, 3), (max(clearTop, b - 5*s), 3), (b, 4),
                  (b + 17*s, 11), (b + 29*s, 14), (b + 43*s, 15)], vertical: true)
            if ink > 0 { fade([(title * 0.8, ink), (title + 50, 0)]) }
        }
    }

    @MainActor var dividerMask: LinearGradient {
        let l = box.minX, r = box.maxX, s = scale
        return fade([(l - 76*s, 15), (l - 4*s, 0), (r + 24*s, 0), (r + 102*s, 15)], inset: FilmBanner.inset)
    }

    // Map the full ramp, including offscreen stops, onto the visible rectangle.
    private func fade(_ stops: [(CGFloat, CGFloat)], vertical: Bool = false, inset: CGFloat = 0) -> LinearGradient {
        let length = max(1, (vertical ? size.height : size.width) - 2 * inset)
        let start = stops[0].0, end = stops[stops.count - 1].0
        func point(_ offset: CGFloat) -> UnitPoint {
            let position = (offset - inset) / length
            return vertical ? UnitPoint(x: 0.5, y: position) : UnitPoint(x: position, y: 0.5)
        }
        return LinearGradient(stops: stops.map {
            .init(color: .black.opacity(Double($1) / 15), location: ($0 - start) / (end - start))
        }, startPoint: point(start), endPoint: point(end))
    }
}

/// The title, metadata and playback controls share fixed space with StillLayout.detail.
/// Keep the poster and text fallback independent of the async artwork's dimensions.
struct FilmDetailCover: View {
    let api: NastoolAPIClient
    let image: String?
    let backdrop: String?
    let title: String
    let kind: String
    let year: String?
    let genres: String
    let runtime: String?
    var titleLogo: UIImage?
    var waitingForLogo = false
    var fallbackPoster: String?
    var onBackdropFailure: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var textHeight: CGFloat = 156

    var body: some View {
        HomeAuthenticatedRemoteImage(
            path: backdrop ?? image, baseURL: api.baseURL, api: api,
            fallbackPath: backdrop == nil ? fallbackPoster : image,
            onPrimaryFailure: backdrop == nil ? nil : onBackdropFailure,
            framing: backdrop == nil ? nil : .detail
        )
        .blur(radius: backdrop == nil ? 18 : 0)
        .accessibilityHidden(true)
        .frame(idealHeight: typeSize.isAccessibilitySize ? textHeight + 128 : 310)
        .overlayPreferenceValue(DetailShadeKey.self) { shade in
            ZStack {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.79), location: 0),
                    .init(color: .black.opacity(0.58), location: 0.25),
                    .init(color: .clear, location: 0.64)
                ], startPoint: .leading, endPoint: .trailing)
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.3),
                    .init(color: .black.opacity(0.18), location: 0.52),
                    .init(color: .black.opacity(0.88), location: 0.8),
                    .init(color: .black.opacity(0.97), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .mask {
                if let shade { shade.mask } else { Color.black }
            }
            heading(shade)
        }
        .coordinateSpace(.named("detailCover"))
        .background(.black).clipped()
    }

    private func heading(_ shade: DetailShade?) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let inset = FilmBanner.inset
            let edge = backdrop == nil && image == nil ? size.width - inset : StillLayout.detailTitleEdge(size.width)
            let column = max(0, edge - inset)
            let height = max(0, size.height - StillLayout.detailBarHeight)
            let logoRatio = titleLogo.map { $0.size.width / max(1, $0.size.height) }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: size.width > 500 ? 14 : 10) {
                    HStack(spacing: 11) {
                        Text(kind).font(.footnote.bold()).tracking(1.6).foregroundStyle(Cinema.accent)
                        if let year {
                            Rectangle().fill(Cinema.accent).frame(width: 26, height: 1)
                            Text(year).font(.custom("Baskerville", size: 18, relativeTo: .subheadline)).tracking(1)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityElement(children: .combine)
                    Group {
                        if let titleLogo {
                            Image(uiImage: titleLogo).resizable().scaledToFit().transition(.opacity)
                        } else {
                            Text(title).font(Cinema.heading(size.width > 500 ? 38 : 31))
                                .lineLimit(3).minimumScaleFactor(0.6)
                                .opacity(waitingForLogo ? 0 : 1)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(title))
                    .accessibilityAddTraits(.isHeader)
                    .frame(width: column, height: min(height * 0.4, textHeight * 0.5), alignment: .leading)
                    .visualEffect { content, geometry in
                        let slot = geometry.frame(in: .named("detailCover"))
                        let offset = logoRatio.flatMap { shade?.logoOffset(in: slot, ratio: $0) }
                        return content.offset(y: offset ?? 0)
                    }
                    byline
                }
                .frame(width: column, alignment: .leading)
                .shadow(color: .black.opacity(0.5), radius: 4)
                Spacer(minLength: 0)
                if backdrop == nil, let image {
                    HomeAuthenticatedRemoteImage(path: image, baseURL: api.baseURL, api: api, fallbackPath: fallbackPoster)
                        .frame(width: 82, height: 123).clipShape(RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, inset)
            .padding(.top, 30)
            .frame(width: size.width, height: height, alignment: .leading)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
        }
    }

    private var byline: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 13) {
                genre
                if !genres.isEmpty, runtime != nil {
                    Rectangle().fill(.white.opacity(0.4)).frame(width: 1, height: 14)
                }
                duration
            }.fixedSize()
            VStack(alignment: .leading, spacing: 4) {
                genre
                duration
            }
        }
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var genre: some View {
        if !genres.isEmpty {
            Text(genres).font(.custom("Baskerville-Italic", size: 19, relativeTo: .body)).lineLimit(1)
        }
    }

    @ViewBuilder private var duration: some View {
        if let runtime {
            Text(runtime).font(.footnote).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
        }
    }
}

struct FilmServerLink: View {
    let url: URL
    let server: String?

    var body: some View {
        let key = server?.lowercased()
        let name = ["jellyfin": "Jellyfin", "emby": "Emby", "plex": "Plex"][key ?? ""] ?? "媒体服务器"
        Link(destination: url) {
            FilmControlLabel(title: name, symbol: "play.tv", mediaServer: key)
        }
        .accessibilityLabel("在 \(name) 中打开")
    }
}

struct BannerPreload<Item: Identifiable>: ViewModifier {
    let session: CompanionSession
    let rows: [Item]
    let selected: Item.ID?
    let source: (Item) -> CoverSource?
    @Environment(\.displayScale) private var scale
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        let wide = size == .regular && width >= 680 && !typeSize.isAccessibilitySize
        let index = rows.firstIndex { $0.id == selected } ?? (wide ? 0 : -1)
        let next = [index + 1, index + 2, index - 1].compactMap { i in
            rows.indices.contains(i) ? source(rows[i]) : nil
        }
        let active = rows.indices.contains(index) ? source(rows[index]) : nil
        let box = CGSize(width: wide ? width * 0.56 : width, height: 220)
        content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .preloadCovers(phase == .active ? CoverArtwork.neighbours(next, excluding: active) : [],
                           pixels: BackdropSize.pixels(box, scale: scale), framed: true, session: session)
    }
}

struct BannerData {
    let original: String?
    let title: String
    let subtitle: String
    let kind: String?
    let linked: Bool
    let formats: FilmFormats?
}

extension View {
    // The disabled button style dims the outgoing image before the fade begins.
    func coverInteraction(_ enabled: Bool) -> some View {
        allowsHitTesting(enabled).accessibilityHidden(!enabled)
    }
}

struct FilmBanner: View {
    static let inset: CGFloat = 18
    let session: CompanionSession
    let film: CompanionFilm?
    let image: String?
    let backdrop: String?
    let original: String?
    let title: String
    let subtitle: String
    var formats: FilmFormats?
    var stage: CoverStage<BannerData>?
    @State private var local = CoverStage<BannerData>()
    @State private var pixels = 0
    @Environment(\.displayScale) private var scale

    private var source: CoverSource {
        CoverSource(film: film, path: backdrop, poster: image, session: session)
    }

    var holdingPrevious: Bool {
        if let previous = stage?.shown { return previous.source.identity != source.identity }
        return false
    }

    var body: some View {
        let data = BannerData(original: original, title: title, subtitle: subtitle,
                              kind: film?.kind, linked: film != nil, formats: formats)
        let presentation = stage ?? local
        let request = CoverRequest(source: source, pixels: pixels, framed: true)
        let frame = presentation.frame(data, source: request.source)
        CoverLayers(identity: frame.source.identity) {
            BannerFace(frame: frame, api: session.api)
        }
        .onGeometryChange(for: Int.self) { [scale] in BackdropSize.pixels($0.size, scale: scale) } action: { pixels = $0 }
        .task(id: request) {
            guard request.pixels > 0 else { return }
            await presentation.present(data, request: request, session: session)
        }
    }
}

private struct BannerFace: View {
    let frame: CoverFrame<BannerData>
    let api: NastoolAPIClient
    private var data: BannerData { frame.value }
    private var showPoster: Bool { frame.source.path == nil || (frame.settled && frame.still == nil) }

    @ViewBuilder private var byline: some View {
        if let kind = data.kind {
            FilmByline(kind: kind, metadata: data.subtitle)
        } else if !data.subtitle.isEmpty {
            Text(data.subtitle).font(.caption).padding(.top, 3)
        }
    }

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                Spacer(minLength: 42)
                TaskBannerTitle(original: data.original, title: data.title, linked: data.linked,
                                reserveLogo: frame.source.target != nil, image: frame.logo)
                if let formats = data.formats, !formats.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            byline
                            FilmListFormats(formats: formats)
                        }.fixedSize()
                        VStack(alignment: .leading, spacing: 4) {
                            byline
                            FilmListFormats(formats: formats)
                        }
                    }
                    .environment(\.colorScheme, .dark)
                } else {
                    byline
                }
            }.foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 6)
            Spacer(minLength: 0)
            if showPoster, let poster = frame.source.poster {
                HomeAuthenticatedRemoteImage(path: poster, baseURL: api.baseURL, api: api)
                    .frame(width: 82, height: 123).clipShape(RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(FilmBanner.inset).frame(maxWidth: .infinity, minHeight: 220, alignment: .leading)
        .background {
            ZStack {
                if let still = frame.still {
                    FramedStill(still, mode: .cover)
                } else if showPoster, let poster = frame.source.poster {
                    HomeAuthenticatedRemoteImage(path: poster, baseURL: api.baseURL, api: api).blur(radius: 18)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
            }
        }
        .background(Color.black)
        .clipped()
    }
}

// The text reserves the same space through an artwork load, including on a narrow sheet.
private struct TaskBannerTitle: View {
    let original: String?
    let title: String
    let linked: Bool
    let reserveLogo: Bool
    let image: UIImage?

    @ViewBuilder private var arrow: some View {
        if linked {
            Image(systemName: "arrow.up.right").font(.headline.bold()).accessibilityHidden(true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let original = original?.filmText, original != title {
                Text(original).font(.system(.callout, design: .serif).italic()).lineLimit(2)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(Cinema.heading(36)).lineLimit(2).minimumScaleFactor(0.8)
                arrow
            }
        }
        .opacity(image == nil ? 1 : 0)
        .frame(maxWidth: .infinity, minHeight: reserveLogo ? 68 : nil, alignment: .bottomLeading)
        .overlay(alignment: .bottomLeading) {
            if let image {
                HStack(alignment: .bottom, spacing: 6) {
                    Image(uiImage: image).resizable().scaledToFit()
                    arrow
                }
                .frame(maxWidth: 320, maxHeight: 80, alignment: .bottomLeading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
    }
}


struct MediaRowTitle: View {
    let title: String
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Text(title).font(.headline).lineSpacing(2)
            .lineLimit(size.isAccessibilitySize ? nil : 2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct FilmListRow: View {
    let film: CompanionFilm
    let api: NastoolAPIClient
    let library: Bool
    let selected: Bool
    let reload: Int
    var shelfFilters: ShelfFilters?
    @State private var verifiedSeason = ""
    @State private var verifiedFormats: FilmFormats?

    var body: some View {
        let formats = verifiedFormats ?? film.listFormats
        HStack(spacing: 13) {
            poster.frame(width: library ? 50 : 40, height: library ? 75 : 60)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 6) {
                MediaRowTitle(title: film.title)
                HStack(spacing: 6) {
                    Image(systemName: film.isTV ? "tv" : "movieclapper").accessibilityLabel(film.kind)
                    let episode = film.isTV ? film.spec_episode.map { String(format: "E%02d", $0) } : nil
                    let subtitle = filmLine(film.released, seasonLabel, episode ?? formats?.episode)
                    if !subtitle.isEmpty { Text(subtitle).monospacedDigit() }
                    if !library, film.isDouban, let score = film.rating?.displayText.filmText {
                        Image(systemName: "star.fill").font(.caption2).accessibilityHidden(true)
                        Text(score).monospacedDigit().accessibilityLabel("豆瓣评分 \(score)")
                    }
                    if !library, film.subscriptions?.isEmpty == false {
                        Image(systemName: "bookmark.fill").foregroundStyle(Cinema.accent)
                            .accessibilityLabel("已订阅")
                    }
                    if !library, film.local == true { StageMark(state: "ready") }
                }.font(.footnote).foregroundStyle(Cinema.quiet)
                if let formats { FilmListFormats(formats: formats) }
                if !library, let task = film.task {
                    HStack(spacing: 5) {
                        StageMark(state: task.state == "match" ? "awaiting" : task.state,
                                  progress: task.progress)
                            .accessibilityHidden(true)
                        Text(task.summary)
                    }.font(.footnote).foregroundStyle(Cinema.quiet)
                        .accessibilityValue(task.progress.map { "\(Int($0))%" } ?? "")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(10)
            .background { MediaRowSelection(selected: selected) }
            .overlay(alignment: .bottom) {
                if library && !selected { Divider().padding(.leading, 73).padding(.trailing, 10) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .task(id: reload) { await verify() }
    }

    private var poster: some View {
        HomeAuthenticatedRemoteImage(path: film.image, baseURL: api.baseURL, api: api)
            .accessibilityHidden(true)
    }

    private var seasonLabel: String? {
        guard film.isTV else { return nil }
        if !verifiedSeason.isEmpty { return verifiedSeason }
        return film.spec_episode == nil ? nil : String(format: "S%02d", film.seasonNumber)
    }

    private func verify() async {
        verifiedSeason = ""
        verifiedFormats = nil
        // Older online results only supplied a resolution. A shelf result can
        // instead represent a particular filter match, so never replace it.
        let needsFormats = film.listFormats == nil || (!library && !film.isTV && film.effect == nil && film.sound == nil)
        guard film.local == true, film.item_id?.filmText != nil,
            film.isTV || needsFormats
        else { return }
        // Only visible rows resolve missing metadata. Don't issue requests while flinging the list.
        do {
            try await Task.sleep(for: .milliseconds(280))
            let season = film.seasonNumber
            let holdings = try await api.holdings(film, season: season)
            var total = film.subscriptions?.first(where: { $0.number == season })?.total
            if film.isTV && total == nil && !holdings.episodes.isEmpty {
                total = try? await api.catalog(film)?.seasons?.first(where: { $0.number == season })?.total
            }
            try Task.checkCancellation()
            if film.isTV {
                verifiedSeason = holdings.label(tv: true, season: season, total: total)
            }
            if needsFormats {
                if let shelfFilters {
                    verifiedFormats = shelfFilters.listFormats(for: film, in: holdings)
                } else {
                    verifiedFormats = holdings.listFormats(tv: film.isTV)
                }
            }
        } catch { /* Keep only confirmed, locally available metadata. */  }
    }
}
