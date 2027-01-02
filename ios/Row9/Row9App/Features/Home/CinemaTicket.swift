import SwiftUI

enum CinemaSeat: Int, CaseIterable, Identifiable {
    case left = 8, middle, right

    var id: Int { rawValue }
    var index: Int { rawValue - Self.left.rawValue }
    var number: String { String(format: "%02d", rawValue) }
    var label: String { "第 9 排，\(rawValue) 座" }
}

struct TicketIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 0))
        path.addLine(to: CGPoint(x: w - 2, y: 0))
        path.addQuadCurve(to: CGPoint(x: w, y: 2), control: CGPoint(x: w, y: 0))
        path.addArc(center: CGPoint(x: w, y: h / 2), radius: h / 5,
                    startAngle: .degrees(-90), endAngle: .degrees(-270), clockwise: true)
        path.addLine(to: CGPoint(x: w, y: h - 2))
        path.addQuadCurve(to: CGPoint(x: w - 2, y: h), control: CGPoint(x: w, y: h))
        path.addLine(to: CGPoint(x: 2, y: h))
        path.addQuadCurve(to: CGPoint(x: 0, y: h - 2), control: CGPoint(x: 0, y: h))
        path.addArc(center: CGPoint(x: 0, y: h / 2), radius: h / 5,
                    startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
        path.addLine(to: CGPoint(x: 0, y: 2))
        path.addQuadCurve(to: CGPoint(x: 2, y: 0), control: .zero)
        path.closeSubpath()
        for y in [0.0, 0.44, 0.85] {
            path.move(to: CGPoint(x: w * 0.66, y: h * y))
            path.addLine(to: CGPoint(x: w * 0.66, y: h * (y + 0.15)))
        }
        return path
    }
}

private enum TicketInk {
    static let black = Color(red: 0.15, green: 0.12, blue: 0.10)
    static let red = Color(red: 0.65, green: 0.26, blue: 0.14)
    static let paper = LinearGradient(colors: [Color(red: 0.97, green: 0.92, blue: 0.82),
                                                Color(red: 0.92, green: 0.87, blue: 0.77)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct PerforatedPaper: ViewModifier {
    let vertical: Bool
    let fold: CGFloat
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .foregroundStyle(TicketInk.black)
            .background(TicketInk.paper)
            .overlay {
                Canvas { context, size in
                    var line = Path()
                    line.move(to: vertical ? CGPoint(x: fold, y: 0) : CGPoint(x: 0, y: fold))
                    line.addLine(to: vertical ? CGPoint(x: fold, y: size.height) : CGPoint(x: size.width, y: fold))
                    context.stroke(line, with: .color(TicketInk.black.opacity(0.45)),
                                   style: StrokeStyle(lineWidth: 0.85, dash: [4, 3]))
                }
                .allowsHitTesting(false)
            }
            .mask {
                Canvas { context, size in
                    var outline = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius)
                    for edge in [CGFloat.zero, vertical ? size.height : size.width] {
                        let center = vertical ? CGPoint(x: fold, y: edge) : CGPoint(x: edge, y: fold)
                        outline.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                                      width: radius * 2, height: radius * 2))
                    }
                    context.fill(outline, with: .color(.black), style: FillStyle(eoFill: true))
                }
            }
            .shadow(color: .black.opacity(0.18), radius: 5, y: 3)
    }
}

struct PrintedBars: View {
    let seed: Int
    var body: some View {
        Canvas { context, size in
            var bars = Path()
            var x: CGFloat = 0
            var seed = UInt(truncatingIfNeeded: self.seed)
            while x < size.width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let line = CGFloat(1 + (seed >> 11) % 4) * 0.6
                bars.addRect(CGRect(x: x, y: 0, width: line, height: size.height))
                x += line + ((seed >> 5).isMultiple(of: 3) ? 1.7 : 0.9)
            }
            context.fill(bars, with: .color(TicketInk.black))
        }
    }
}

private struct TicketStub: View {
    let seat: CinemaSeat
    let vertical: Bool
    let width: CGFloat

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: width * 0.28))
                              : AnyLayout(HStackLayout(spacing: width * 0.11))
        VStack(spacing: width * (vertical ? 0.32 : 0.075)) {
            layout {
                number("ROW", "09", ink: TicketInk.black)
                number("SEAT", seat.number, ink: TicketInk.red)
            }
            // A decorative print. The same seat keeps its pattern through the turn.
            PrintedBars(seed: seat.rawValue)
                .frame(width: width * (vertical ? 0.7 : 0.79), height: width * (vertical ? 0.27 : 0.102))
        }
        .frame(width: width)
        .accessibilityHidden(true)
    }

    private func number(_ label: String, _ value: String, ink: Color) -> some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.system(size: max(9, width * (vertical ? 0.125 : 0.09)), weight: .semibold, design: .monospaced))
                .tracking(0.55)
            Text(value)
                .font(.custom("Baskerville-Bold", fixedSize: width * (vertical ? 0.37 : 0.214)))
                .monospacedDigit()
                .foregroundStyle(ink)
        }
    }
}

struct TicketBack: View {
    let seat: CinemaSeat
    let width: CGFloat
    let gap: CGFloat

    var body: some View {
        let height = width * 1.16
        let fold = height + width * 0.065
        VStack(spacing: 0) {
            Color.clear.frame(width: width, height: height)
                .overlay(alignment: .leading) {
                    // The spaces between tickets are part of a single continuous panorama.
                    Image("Row9Horizon").resizable().scaledToFill()
                        .frame(width: width * 3 + gap * 2, height: height, alignment: .top)
                        .offset(x: -CGFloat(seat.index) * (width + gap), y: -width * 0.035)
                }
                .clipped()
                .overlay(alignment: .top) {
                    CinemaLettering(height: width * 0.18)
                        .padding(.top, width * 0.09).shadow(radius: 3)
                }
                .environment(\.colorScheme, .dark)
            TicketStub(seat: seat, vertical: false, width: width)
                .frame(height: width * 0.63)
                .padding(.top, width * 0.065)
        }
        .modifier(PerforatedPaper(vertical: false, fold: fold, radius: width * 0.061))
    }
}

struct CinemaTicket: View {
    let item: ForYouItem
    let seat: CinemaSeat
    let scene: StillImage?
    let width: CGFloat

    static let imageRatio: CGFloat = 2.6
    static let faceFraction: CGFloat = 0.76

    static func minimumHeight(width: CGFloat) -> CGFloat {
        width * (faceFraction / imageRatio + 0.35)
    }

    var body: some View {
        let face = width * Self.faceFraction
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Color.clear.frame(width: face, height: face / Self.imageRatio)
                    .overlay {
                        if let scene {
                            FramedStill(scene, mode: .ticket)
                        } else {
                            Image("Row9Horizon").resizable().scaledToFill()
                        }
                    }
                    .clipped()
                    .overlay {
                        LinearGradient(colors: [.black.opacity(0.48), .clear, .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    .overlay(alignment: .topLeading) {
                        CinemaLettering(height: min(27, face * 0.083))
                            .shadow(radius: 2).padding(face * 0.045)
                    }
                    .environment(\.colorScheme, .dark)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.headline).font(Cinema.heading(26)).lineLimit(2).minimumScaleFactor(0.7)
                    if let original = item.secondTitle {
                        Text(original).font(.custom("Baskerville-Italic", size: 18, relativeTo: .body))
                            .foregroundStyle(TicketInk.black.opacity(0.8)).lineLimit(2).minimumScaleFactor(0.8)
                    }
                    if !item.ticketFacts.isEmpty {
                        Text(item.ticketFacts).font(.footnote.weight(.medium)).padding(.top, 12)
                    }
                    if item.progressPercent > 0 {
                        ProgressView(value: min(100, item.progressPercent), total: 100)
                            .tint(TicketInk.red).padding(.top, 4)
                    }
                }
                .multilineTextAlignment(.leading).padding(face * 0.058)
                .frame(width: face, alignment: .leading)
                .frame(minHeight: width * 0.35, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            TicketStub(seat: seat, vertical: true, width: width - face)
        }
        .modifier(PerforatedPaper(vertical: true, fold: face, radius: width * 0.024))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(seat.label)
        .accessibilityIdentifier("tonight.ticket")
    }
}

extension ForYouItem {
    var ticketFacts: String {
        filmLine(year, runtimeMinutes > 0 ? "\(runtimeMinutes) 分钟" : nil, genres.first)
    }
}
