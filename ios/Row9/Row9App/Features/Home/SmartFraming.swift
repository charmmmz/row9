import SwiftUI

struct StillResponse: Sendable {
    let data: Data
    let region: CGRect?
    let faces: CGRect?

    init(_ data: Data, header: String? = nil, facesHeader: String? = nil) {
        self.data = data
        region = Self.bounds(header)
        faces = Self.bounds(facesHeader)
    }

    private static func bounds(_ header: String?) -> CGRect? {
        if let header, let values = try? JSONDecoder().decode([CGFloat].self, from: Data(header.utf8)),
           values.count == 4, values.allSatisfy({ (0...1).contains($0) }),
           values[0] < values[2], values[1] < values[3] {
            return CGRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
        }
        return nil
    }

    // Keep every detected head. A broad semantic or contrast box instead
    // guides the focal point so the still remains large enough to read.
    var detailFocus: CGRect? {
        if let faces { return faces }
        guard let region else { return nil }
        let dx = max(0, region.width - 0.28)
        let dy = max(0, region.height - 0.44)
        return CGRect(x: region.minX + dx * (1 - region.midX), y: region.minY + dy / 4,
                      width: region.width - dx, height: region.height - dy)
    }
}

// The selected rectangle belongs to these exact pixels. Evict them together on account changes.
final class StillImage: Sendable {
    let pixels: CGImage
    let region: CGRect?
    let created = Date()

    init(_ pixels: CGImage, region: CGRect?) {
        self.pixels = pixels
        self.region = region
    }
}

enum StillMode { case lineup, ticket, cover, detail, portrait }

// Same top-left normalized coordinates and crop constraints as frontend/src/framing.ts.
struct StillLayout {
    let frame: CGRect
    let fade: EdgeInsets

    // Reserve the same column for text and artwork so a late logo never moves the shot.
    static func detailTitleEdge(_ width: CGFloat) -> CGFloat { min(width * 0.55, 328) }
    static let detailBarHeight: CGFloat = 96

    init(size: CGSize, ratio: CGFloat, mode: StillMode, region: CGRect?) {
        let w = size.width, h = size.height
        guard w > 0, h > 0, ratio > 0 else {
            frame = .zero
            fade = EdgeInsets()
            return
        }
        if mode == .portrait {
            // The detector supplies a square crop in source pixels. Reject tiny or non-square crops.
            let box = region ?? .zero
            let side = box.width * ratio
            let crop = side >= 0.49 * min(1, ratio) && abs(side - box.height) < 0.01
            let height = crop ? max(h / box.height, w / side) : max(h, w / ratio)
            let width = height * ratio
            let x = crop ? max(w - width, -box.minX * width) : (w - width) / 2
            let y = crop ? max(h - height, -box.minY * height) : (h - height) * 0.4
            frame = CGRect(x: x, y: y, width: width, height: height)
            fade = EdgeInsets()
            return
        }
        let lineup = mode == .lineup
        let detail = mode == .detail
        let box = region ?? (detail
            ? CGRect(x: 0.37, y: 0.23, width: 0.26, height: 0.4)
            : CGRect(x: 0.15, y: 0.06, width: 0.7, height: 0.86))
        let cover = max(h, w / ratio)
        let start = detail ? Self.detailTitleEdge(w) + min(8, w * 0.025) : 0
        let end = detail ? w * 0.97 : w
        let top = detail ? min(52, h * 0.18) : 0
        let bottom = detail ? max(h * 0.5, h - Self.detailBarHeight) : h
        let height = min(detail ? cover * 1.22 : cover, (bottom - top) / box.height,
                         (end - start) / (ratio * box.width), lineup ? h * 3 / ratio : .infinity)
        let width = height * ratio

        func origin(_ space: CGFloat, _ length: CGFloat, _ start: CGFloat, _ end: CGFloat,
                    _ aim: CGFloat, _ safeStart: CGFloat, _ safeEnd: CGFloat) -> CGFloat {
            let ideal = space * aim - length * (start + end) / 2
            let covered = max(min(0, space - length), min(max(0, space - length), ideal))
            return max(safeStart - start * length, min(safeEnd - end * length, covered))
        }
        let x = lineup && width <= w ? w - width
            : origin(w, width, box.minX, box.maxX, detail ? 0.69 : lineup ? 0.68 : 0.5, start, end)
        let y = origin(h, height, box.minY, box.maxY, detail || mode == .cover ? 0.38 : 0.5, top, bottom)
        let left = lineup ? max(0.07, min(0.36, box.minX + x / width, box.minX + 0.04))
                          : (x > 0.5 ? min(0.16, box.minX + 0.025) : 0)
        fade = EdgeInsets(top: y > 0.5 ? min(0.12, box.minY + 0.025) : 0,
                          leading: left,
                          bottom: y + height < h - 0.5 ? min(0.12, 1 - box.maxY + 0.025) : 0,
                          trailing: x + width < w - 0.5 ? min(0.16, 1 - box.maxX + 0.025) : 0)
        frame = CGRect(x: x, y: y, width: width, height: height)
    }
}

struct FramedStill: View {
    let image: Image
    let ratio: CGFloat
    let region: CGRect?
    let mode: StillMode

    init(_ scene: StillImage, mode: StillMode) {
        self.init(image: Image(decorative: scene.pixels, scale: 1),
                  ratio: CGFloat(scene.pixels.width) / CGFloat(scene.pixels.height),
                  region: scene.region, mode: mode)
    }

    init(image: Image, ratio: CGFloat, region: CGRect?, mode: StillMode) {
        self.image = image
        self.ratio = ratio
        self.region = region
        self.mode = mode
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let layout = StillLayout(size: size, ratio: ratio, mode: mode, region: region)
            let box = layout.frame
            let subject = image.resizable().frame(width: box.width, height: box.height)
            ZStack(alignment: .topLeading) {
                if box.minX > 0.5 || box.minY > 0.5 || box.maxX < size.width - 0.5
                    || box.maxY < size.height - 0.5 || mode == .lineup {
                    image.resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped().scaleEffect(1.15).blur(radius: 14, opaque: true)
                        .brightness(-0.12).opacity(mode == .lineup ? 0.48 : 1)
                }
                if mode == .portrait {
                    subject.offset(x: box.minX, y: box.minY)
                } else {
                    subject
                        .mask { seam(layout.fade.leading, layout.fade.trailing, horizontal: true) }
                        .mask { seam(layout.fade.top, layout.fade.bottom, horizontal: false) }
                        .offset(x: box.minX, y: box.minY)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func seam(_ start: CGFloat, _ end: CGFloat, horizontal: Bool) -> some View {
        if start == 0 && end == 0 {
            Color.black
        } else {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: start),
                                   .init(color: .black, location: 1 - end), .init(color: .clear, location: 1)],
                           startPoint: horizontal ? .leading : .top, endPoint: horizontal ? .trailing : .bottom)
        }
    }
}
