import SwiftUI
import AppIntents
import WidgetKit

struct TicketPoster: View {
    let attributes: DownloadActivityAttributes
    let width: CGFloat
    let height: CGFloat
    @Environment(\.displayScale) private var scale

    // WidgetKit archives the underlying bitmap before it applies SwiftUI's frame.
    // A lock-screen-sized bitmap can be replaced with a gray tile in the island.
    private var thumbnail: UIImage? {
        guard let image = TicketArtwork.image(attributes.posterKey)
            ?? attributes.posterFallbackImageData.flatMap({ UIImage(data: $0) })
            ?? UIImage(named: "Row9Horizon") else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(scale, height < 90 ? 216 / height : 3)
        format.opaque = true
        let ratio = max(width / image.size.width, height / image.size.height)
        let w = image.size.width * ratio, h = image.size.height * ratio
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
            image.draw(in: CGRect(x: (width - w) / 2, y: (height - h) / 2, width: w, height: h))
        }
    }

    var body: some View {
        Group {
            if let image = thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(Cinema.accent)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: min(width * 0.19, 8), style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct TicketCut: Shape {
    let seam: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: 25, style: .continuous)
        for y in [rect.minY, rect.maxY] {
            path.addEllipse(in: CGRect(x: seam - 4, y: y - 4, width: 8, height: 8))
        }
        return path
    }
}

struct TransferTicket: View {
    let display: DownloadPresentation

    var body: some View {
        HStack(spacing: 13) {
            TicketPoster(attributes: display.attributes, width: 60, height: 90)
            Path { line in
                line.move(to: .zero)
                line.addLine(to: CGPoint(x: 0, y: 100))
            }
            .stroke(Cinema.quiet.opacity(0.34), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
            .frame(width: 1, height: 100)
            TicketText(display: display)
        }
        .padding(.leading, 14).padding(.trailing, 17).padding(.vertical, 11)
        .background(Cinema.surface)
        .mask { TicketCut(seam: 87.5).fill(style: FillStyle(eoFill: true)) }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

struct ExpandedTicket: View {
    let display: DownloadPresentation
    let activityID: String
    var body: some View {
        HStack(spacing: 13) {
            TicketPoster(attributes: display.attributes, width: 52, height: 78)
            TicketText(display: display, activityID: activityID)
        }
        .padding(.horizontal, 6).padding(.bottom, 5)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

private struct TicketText: View {
    let display: DownloadPresentation
    var activityID: String?
    private var expanded: Bool { activityID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 5 : 6) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(display.title)
                            .font(Cinema.heading(expanded ? 19 : 21))
                            .minimumScaleFactor(0.83)
                            .foregroundStyle(Cinema.ink)
                        if !display.subtitle.isEmpty {
                            Text(display.subtitle).font(.caption.weight(.medium)).monospacedDigit()
                                .foregroundStyle(Cinema.quiet).layoutPriority(1)
                        }
                    }
                    if !display.formats.isEmpty {
                        FilmListFormats(formats: display.formats, singleLine: true, constrained: expanded)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let activityID, display.canControl {
                    Button(intent: TransferIntent(activityID: activityID, resume: display.paused)) {
                        Image(systemName: display.paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .foregroundStyle(Cinema.accent)
                            .background(Cinema.accent.opacity(0.17), in: Circle())
                            .frame(width: 44, height: 44)
                    }.buttonStyle(.plain)
                    .accessibilityLabel(display.paused ? "继续下载" : "暂停下载")
                }
            }
            HStack(spacing: 8) {
                GeometryReader { bounds in
                    Capsule().fill(Cinema.line)
                        .overlay(alignment: .leading) {
                            Capsule().fill(display.paused ? Cinema.quiet : Cinema.vermilion)
                                .frame(width: bounds.size.width * display.progress / 100)
                        }
                }.frame(height: 4)
                if !expanded {
                    Text(display.percentage).font(.caption.monospacedDigit()).foregroundStyle(Cinema.quiet)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("下载进度").accessibilityValue(display.percentage)
            HStack(spacing: 5) {
                Text(display.status).font(.footnote.weight(.semibold))
                    .foregroundStyle(expanded ? Cinema.ink : Cinema.accent).layoutPriority(1)
                Spacer(minLength: 0)
                if !display.speed.isEmpty {
                    Label(display.speed, systemImage: "arrow.down").font(.caption)
                        .foregroundStyle(Cinema.quiet)
                }
            }
            .minimumScaleFactor(0.83).monospacedDigit()
        }
        .lineLimit(1)
    }
}
