import SwiftUI

/// Keep the bright surface for the action the remote will activate.
struct TVDetailAction: ButtonStyle {
    var selected = false
    var inline = false

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if inline {
            TVDetailFocus(pressed: configuration.isPressed, selected: selected, prominent: true, inline: true) {
                configuration.label
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 28, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 32).frame(height: 79)
            }
        } else {
            TVDetailFocus(pressed: configuration.isPressed, selected: selected, prominent: true) {
                configuration.label
                    .labelStyle(ActionLabel())
                    .font(.system(size: 25, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: 304, minHeight: 112)
            }
        }
    }

    private struct ActionLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(spacing: 11) {
                configuration.icon
                    .font(.system(size: 32, weight: .medium))
                    .frame(height: 37)
                configuration.title
            }
        }
    }
}

struct TVDetailLink: ButtonStyle {
    var tint = Cinema.ink

    func makeBody(configuration: Configuration) -> some View {
        TVDetailFocus(pressed: configuration.isPressed, selected: false, prominent: false, tint: tint) {
            configuration.label
        }
    }
}

private struct TVDetailFocus<Content: View>: View {
    let pressed: Bool
    let selected: Bool
    let prominent: Bool
    var inline = false
    var tint = Cinema.ink
    @ViewBuilder let content: () -> Content
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: inline ? 40 : prominent ? 20 : 15, style: .continuous)
        let resting = inline ? Color(white: 0.16).opacity(0.83) : Color.clear
        content()
            .foregroundStyle(focused ? Cinema.paper : (selected ? Cinema.accent : tint))
            .background(focused ? Cinema.ink : resting, in: shape)
            .overlay { if inline { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) } }
            .contentShape(shape)
            .shadow(color: .black.opacity(focused && prominent ? 0.18 : 0), radius: 12, y: 5)
            .scaleEffect(!prominent || reduced ? 1 : pressed ? 0.98 : focused ? (inline ? 1.025 : 1.035) : 1)
            .opacity(!enabled ? 0.45 : pressed ? 0.78 : 1)
            .animation(TVMotion.focus(reduced), value: focused)
            .animation(TVMotion.press(reduced), value: pressed)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TVDetailHeading: View {
    let title: String
    var showRule = true

    var body: some View {
        HStack(spacing: 18) {
            Text(title).font(Cinema.heading(35)).fixedSize()
                .accessibilityAddTraits(.isHeader)
            if showRule {
                Rectangle().stroke(Cinema.quiet.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 6]))
                    .frame(height: 1).accessibilityHidden(true)
            } else {
                Spacer(minLength: 8)
            }
        }
    }
}

/// Dial steps count visible cards, including in a sparse list of missing episodes.
struct TVEpisodeDial: Equatable {
    static let steps = 12
    let id: Int
    let index: Int
    let count: Int
    let selectedIndex: Int?

    init?(rows: [FilmEpisodes.Row], from id: Int, selected: Int?, delta: Int = 0) {
        guard let start = rows.firstIndex(where: { $0.id == id }) else { return nil }
        count = rows.count
        index = start + min(count - start - 1, max(-start, delta))
        self.id = rows[index].id
        selectedIndex = selected.flatMap { number in rows.firstIndex { $0.id == number } }
    }
}

struct TVEpisodePreview {
    let position: TVEpisodeDial
    let title: String
    let details: String
    let overview: String?
    let still: String?

    init(position: TVEpisodeDial, row: FilmEpisodes.Row, season: Int, lastAired: FilmCatalog.Aired?,
         library: FilmHoldings?, firstVersion: Bool) {
        self.position = position
        let info = row.file == nil ? nil : library?.episode_details?[String(row.id)]
        let name = info?.title?.filmText
        let number = "第 \(row.id) 集"
        title = name ?? number
        let status = row.transfer != nil || row.file == nil || name == nil
            ? row.tvState(season: season, lastAired: lastAired).status : nil
        details = filmLine(name == nil ? nil : number, firstVersion ? info?.duration : nil,
                           status, position.selectedIndex == position.index ? "已选" : "预览")
        overview = info?.overview?.filmText
        still = info?.imagePath
    }
}

struct TVEpisodeProgress: View {
    let position: TVEpisodeDial

    var body: some View {
        HStack(spacing: 24) {
            // Bound the drawing work and keep marks legible even for very long seasons.
            Canvas { context, size in
                let ticks = min(position.count, 48)
                let stride = size.width / CGFloat(ticks)
                let width = min(36, stride * 0.76)
                func tick(_ index: Int) -> Int {
                    (index * (ticks - 1) + (position.count - 1) / 2) / max(1, position.count - 1)
                }
                let here = tick(position.index)
                for index in 0..<ticks {
                    let height: CGFloat = index == here ? 19 : 8
                    let rect = CGRect(x: (CGFloat(index) + 0.5) * stride - width / 2, y: size.height / 2 - height / 2,
                                      width: width, height: height)
                    let color = index == here ? Cinema.accent : index < here ? Cinema.accent.opacity(0.54) : .white.opacity(0.28)
                    context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(color))
                }
                if let selected = position.selectedIndex {
                    let x = (CGFloat(tick(selected)) + 0.5) * stride
                    context.fill(Path(ellipseIn: CGRect(x: x - 4, y: size.height / 2 + 14, width: 8, height: 8)),
                                 with: .color(.white))
                }
            }
            .frame(width: min(560, CGFloat(position.count) * 46), height: 46)
            .accessibilityHidden(true)
            Text("\(position.index + 1) / \(position.count)")
                .font(.system(size: 27, weight: .medium)).monospacedDigit().fixedSize()
                .accessibilityIdentifier("episode.preview.position")
        }
    }
}

struct TVEpisodeCard: View {
    let number: Int
    let title: String?
    let status: String
    let duration: String?
    let still: String?
    let wide: Bool
    let selected: Bool
    let action: String?
    let failed: (String) -> Void
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if wide {
                Group {
                    if let still {
                        TVArtwork(path: still, previewPath: still, onFailure: failed)
                            .tvCardTilt(focused: focused)
                    } else {
                        // A gap in a photographed season must occupy the same space as its neighbours.
                        LinearGradient(colors: [Cinema.wash, Cinema.paper], startPoint: .topLeading, endPoint: .bottomTrailing)
                            .overlay {
                                Text(String(format: "%02d", number)).font(Cinema.heading(68))
                                    .foregroundStyle(Cinema.quiet)
                            }
                    }
                }
                .aspectRatio(1.85, contentMode: .fit)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("第 \(number) 集").layoutPriority(1)
                    Spacer(minLength: 0)
                    if wide, focused, let action {
                        Text(action).font(.system(size: 22, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 17))
                    } else if selected {
                        Image(systemName: "checkmark.circle.fill")
                    } else if wide, let duration {
                        Text(duration).font(.system(size: 22)).opacity(0.7)
                    }
                }
                .font(.system(size: wide ? 26 : 30, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.75)
                if !wide, focused, let action {
                    Label(action, systemImage: "chevron.right")
                        .labelStyle(.titleAndIcon).font(.system(size: 24, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(height: 60, alignment: .topLeading)
                } else {
                    Text(title ?? status)
                        .font(.system(size: wide ? 27 : 24, weight: .medium))
                        .opacity(selected ? 1 : 0.86)
                        .lineLimit(wide ? 1 : 2).minimumScaleFactor(0.76)
                        .multilineTextAlignment(.leading)
                        .frame(height: wide ? 34 : 60, alignment: .topLeading)
                }
            }
            .padding(.horizontal, wide ? 20 : 18)
            .padding(.vertical, wide ? 17 : 25)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TVSynopsis: View {
    let text: String
    let title: String
    var compact = false
    var enterRelated: TVMoveAction?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var triggerFocused: Bool
    @State private var reading = false
    @State private var previewHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        let long = previewHeight > 0 && fullHeight > previewHeight + 1
        let paragraph = Text(text).font(.system(size: 29)).lineSpacing(compact ? 5 : 6)
            .foregroundStyle(Cinema.ink.opacity(compact ? 0.87 : 0.92))
        VStack(alignment: .leading, spacing: compact ? 10 : 15) {
            if !compact {
                HStack {
                    TVDetailHeading(title: "简介", showRule: false)
                    if long { expand }
                }
                .frame(height: 68).focusSection()
            }
            paragraph.lineLimit(compact ? 2 : 4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .shadow(color: compact ? .black.opacity(0.75) : .clear, radius: 4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                .background {
                    paragraph.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if compact && long { expand.padding(.leading, -17) }
        }
        .fullScreenCover(isPresented: $reading, onDismiss: { triggerFocused = true }) {
            TVSynopsisReader(text: text, title: title) { present(false) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.66), ignoresSafeAreaEdges: .all)
                .presentationBackground(.clear)
                .preferredColorScheme(.dark)
        }
    }

    private var expand: some View {
        Button { present(true) } label: {
            HStack(spacing: 9) {
                Text(compact ? "展开简介" : "展开")
                Image(systemName: "chevron.down").font(.system(size: 21, weight: .semibold))
            }
            .font(.system(size: 25, weight: .medium))
            .padding(.horizontal, 17).frame(height: 54)
        }
        .buttonStyle(TVDetailLink(tint: Cinema.accent))
        .focused($triggerFocused)
        .accessibilityLabel("展开简介")
        .accessibilityValue(reading ? "已展开" : "已收起")
        .accessibilityIdentifier("detail.synopsis")
        .tvVerticalMove { direction in
            direction == .down && triggerFocused && !reading ? enterRelated : nil
        }
    }

    private func present(_ value: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = reduced
        withTransaction(transaction) { reading = value }
    }
}

private struct TVSynopsisReader: View {
    let text: String
    let title: String
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var height: CGFloat = 0
    @State private var page = 0

    private let font = UIFont.systemFont(ofSize: 32)
    private let spacing: CGFloat = 10
    private var lineHeight: CGFloat { font.lineHeight.rounded() + spacing }
    private var viewport: CGFloat { 12 * lineHeight - spacing + 3 }
    private var overflow: CGFloat { max(0, height - viewport) }
    private var lastPage: Int { Int(ceil(overflow / (10 * lineHeight))) }

    // Keep a little context across pages. Always align the final page with the end of the text.
    private var offset: CGFloat {
        guard page > 0 else { return 0 }
        guard page < lastPage else { return overflow }
        let distance = overflow * CGFloat(page) / CGFloat(lastPage)
        return (distance / lineHeight).rounded() * lineHeight
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 42, style: .continuous)
        VStack(alignment: .leading, spacing: 34) {
            HStack(spacing: 36) {
                Text(title).font(Cinema.heading(46)).lineLimit(2).minimumScaleFactor(0.76)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.synopsis.title")
                if lastPage > 0 {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                        Text(verbatim: "\(page + 1) / \(lastPage + 1)").monospacedDigit()
                            .accessibilityIdentifier("detail.synopsis.position")
                    }
                    .font(.system(size: 25, weight: .medium)).foregroundStyle(Cinema.quiet)
                    .fixedSize()
                }
                Button("关闭", action: close)
                    .buttonStyle(TVButton(zoom: false))
                    .accessibilityIdentifier("detail.synopsis.close")
                    .accessibilityValue(lastPage > 0 ? "第 \(page + 1) 页，共 \(lastPage + 1) 页" : "")
                    .accessibilityHint(lastPage > 0 ? "上下翻页" : "")
            }
            Text(text).font(Font(font)).lineSpacing(spacing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .offset(y: -offset)
                .frame(height: height > 0 ? min(viewport, height) : viewport, alignment: .top)
                .mask {
                    LinearGradient(stops: [
                        .init(color: page > 0 ? .clear : .black, location: 0),
                        .init(color: .black, location: 0.015),
                        .init(color: .black, location: 0.985),
                        .init(color: page < lastPage ? .clear : .black, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .accessibilityIdentifier("detail.synopsis.text")
                .accessibilityScrollAction { edge in
                    if edge == .bottom { turn(1) }
                    if edge == .top { turn(-1) }
                }
        }
        .foregroundStyle(Cinema.ink)
        .frame(width: 1080).padding(.horizontal, 66).padding(.vertical, 52)
        .background(Cinema.surface, in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        .shadow(color: .black.opacity(0.4), radius: 42, y: 16)
        .onChange(of: lastPage) { page = min(page, lastPage) }
        .onMoveCommand { direction in
            if direction == .down { turn(1) }
            if direction == .up { turn(-1) }
        }
        .onExitCommand(perform: close)
    }

    private func turn(_ delta: Int) {
        withAnimation(TVMotion.change(reduced)) {
            page = min(lastPage, max(0, page + delta))
        }
    }
}
