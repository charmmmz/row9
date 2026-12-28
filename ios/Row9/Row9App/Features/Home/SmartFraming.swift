import SwiftUI
import ImageIO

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

    nonisolated static func decode(_ data: Data, maxPixels: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary)
    }
}

#if os(iOS) || os(tvOS)
enum StillMode { case lineup, ticket, cover, detail, portrait }

struct StillRequest: Equatable {
    let source: URL?
    let pixels: Int
}

// Use the size of the actual photo rather than the screen. Bucket the decode
// width so that resizing a window doesn't start a request for every point.
enum BackdropSize {
    static func pixels(_ size: CGSize, scale: CGFloat, mode: StillMode = .cover) -> Int {
        guard size.width > 0, size.height > 0, scale > 0, mode != .portrait else { return 0 }
        let width: CGFloat
        switch mode {
        case .detail: width = min(size.width, size.height * 16 / 9)
        case .lineup: width = min(size.width, size.height * 3)
        default: width = max(size.width, size.height * 16 / 9)
        }
        let required = width * scale
        return [500, 780, 1280, 1600, 1920, 2560].first { CGFloat($0) >= required } ?? 3840
    }

    // A stored task may still point to a small TMDB image. Keep the server,
    // file, revision tag and original fallback URL intact.
    static func sources(_ url: URL, pixels: Int) -> [URL] {
        guard pixels > 0, url.fragment == nil, url.user == nil, url.password == nil,
              var proxy = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = proxy.queryItems else { return [url] }
        if url.path == "/mediaserver/image", pixels > 1600,
           items.contains(where: { $0.name == "image_type" && $0.value == "Backdrop" }),
           items.contains(where: { $0.name == "item_id" && $0.value?.isEmpty == false }),
           items.count == (items.contains(where: { $0.name == "tag" }) ? 3 : 2) {
            let width = pixels <= 1920 ? 1920 : pixels <= 2560 ? 2560 : 3840
            return [url.appending(queryItems: [URLQueryItem(name: "size", value: "w\(width)")]), url]
        }
        let preview = items.contains { $0.name == "size" && $0.value == "w780" }
        guard url.path == "/tmdb/image", items.count == (preview ? 2 : 1),
              let source = items.first(where: { $0.name == "url" })?.value,
              let match = source.wholeMatch(of: #/(https?://(?:image\.tmdb\.org|media\.themoviedb\.org)/t/p/)(w[0-9]+|original)(/[A-Za-z0-9_-]+\.(?:jpe?g|png|webp|avif))/#)
        else { return [url] }
        let width = Int(match.2.dropFirst()) ?? Int.max
        guard pixels > min(width, preview ? 780 : Int.max) else { return [url] }
        let size = pixels <= 780 ? "w780" : pixels <= 1280 ? "w1280" : "original"
        proxy.queryItems = [URLQueryItem(name: "url", value: "\(match.1)\(size)\(match.3)")]
        guard let preferred = proxy.url else { return [url] }
        return [preferred, url]
    }
}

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
        if mode == .detail {
            // Keep the full still at the top. On wider cards leave the extra space under the title.
            let width = min(w, h * ratio)
            frame = CGRect(x: w - width, y: 0, width: width, height: width / ratio)
            fade = EdgeInsets(top: 0, leading: width < w - 0.5 ? 0.16 : 0, bottom: 0.21, trailing: 0)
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
        let box = region ?? CGRect(x: 0.15, y: 0.06, width: 0.7, height: 0.86)
        let cover = max(h, w / ratio)
        let height = min(cover, h / box.height, w / (ratio * box.width), lineup ? h * 3 / ratio : .infinity)
        let width = height * ratio

        func origin(_ space: CGFloat, _ length: CGFloat, _ start: CGFloat, _ end: CGFloat, _ aim: CGFloat) -> CGFloat {
            let ideal = space * aim - length * (start + end) / 2
            let covered = max(min(0, space - length), min(max(0, space - length), ideal))
            return max(-start * length, min(space - end * length, covered))
        }
        let x = lineup && width <= w ? w - width
            : origin(w, width, box.minX, box.maxX, lineup ? 0.68 : 0.5)
        let y = origin(h, height, box.minY, box.maxY, mode == .cover ? 0.38 : 0.5)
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
            if mode == .lineup {
                LineupStill(image: image, shot: LineupLayout(size: size, ratio: ratio, region: region))
            } else {
                framed(size)
            }
        }
        .accessibilityHidden(true)
    }

    private func framed(_ size: CGSize) -> some View {
        let layout = StillLayout(size: size, ratio: ratio, mode: mode, region: region)
        let box = layout.frame
        let subject = image.resizable().frame(width: box.width, height: box.height)
        return ZStack(alignment: .topLeading) {
            if mode != .detail,
               box.minX > 0.5 || box.minY > 0.5 || box.maxX < size.width - 0.5 || box.maxY < size.height - 0.5 {
                image.resizable().scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped().scaleEffect(1.15).blur(radius: 14, opaque: true)
                    .brightness(-0.12)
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

// Match lineupLayout in framing.ts. Only the sharp photo uses the reserved
// column. Its reflection and the title fade are measured across the whole row.
struct LineupLayout {
    let size: CGSize
    let frame: CGRect
    let fade: EdgeInsets
    let tight: Bool
    let full: Bool

    init(size: CGSize, ratio: CGFloat, region: CGRect?) {
        self.size = size
        tight = (region?.minX ?? 1) < 0.12
        full = tight && (region?.width ?? 0) >= 0.98
        let fraction: CGFloat = size.width <= 560 ? (tight ? 0.49 : 0.53) : (tight ? 0.41 : 0.465)
        let space = CGSize(width: size.width * fraction, height: size.height)
        let shot = StillLayout(size: space, ratio: ratio, mode: .lineup, region: region)
        frame = shot.frame.offsetBy(dx: size.width - space.width, dy: 0)
        fade = shot.fade
    }

    static func gradient(width: CGFloat) -> LinearGradient {
        let stops: [(CGFloat, Double)] = width <= 470
            ? [(0.28, 0), (0.38, 17), (0.46, 68), (0.55, 170), (0.65, 238), (0.72, 255)]
            : [(0.20, 0), (0.26, 4), (0.32, 23), (0.38, 59), (0.44, 116),
               (0.50, 172), (0.56, 217), (0.62, 245), (0.68, 255)]
        return LinearGradient(stops: stops.map { .init(color: .black.opacity($1 / 255), location: $0) },
                              startPoint: .leading, endPoint: .trailing)
    }
}

private struct LineupStill: View {
    let image: Image
    let shot: LineupLayout

    var body: some View {
        let tight = shot.tight
        let full = shot.full
        ZStack {
            layer(stretch: tight ? 3.6 : 3.5, blur: full ? 0.06 : (tight ? 0.052 : 0.046),
                  brightness: full ? 0.46 : (tight ? 0.67 : 0.78), fillHeight: true)
            ZStack {
                layer(stretch: tight ? 4 : 3, blur: tight ? 0.023 : 0.0165, brightness: tight ? 0.84 : 0.94)
                    .mask {
                        feather(tight ? [(-14, 0), (-7, 4), (4, 15)] : [(-26, 0), (-13, 9), (-3, 15)],
                                tilt: tight ? 6 : 0)
                    }
                layer(stretch: tight ? 4 : 2, blur: tight ? 0.0077 : 0.0046)
                    .mask {
                        feather(tight ? [(-5.4, 0), (-2, 5), (2.7, 15)] : [(-11, 0), (-5.8, 8), (-1, 15)],
                                tilt: tight ? 6 : 0)
                    }
                layer(stretch: 1.5)
                    .mask {
                        feather(tight ? [(-0.8, 0), (0, 2), (1.6, 11), (3.2, 15)]
                                      : [(-2.7, 0), (-1.1, 3), (0, 9), (1.4, 14), (2.8, 15)],
                                tilt: tight ? 2 : 0)
                    }
            }
            .mask { verticalFade }
            if full {
                EllipticalGradient(colors: [Cinema.paper.opacity(0.62), .clear], endRadiusFraction: 0.435)
                    .frame(width: shot.size.width * 0.32, height: shot.size.height * 1.5)
                    .position(x: shot.frame.minX - shot.size.width * 0.07, y: shot.size.height * 0.96)
            } else {
                LinearGradient(stops: [.init(color: Cinema.paper.opacity(0.15), location: 0),
                                       .init(color: .clear, location: 0.10), .init(color: .clear, location: 0.85),
                                       .init(color: Cinema.paper.opacity(0.20), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .background(Cinema.paper)
        .clipped()
    }

    // The canvas clips the stretched reflection to the row before blurring.
    // Both halves sample the same decoded image and share one edge pixel.
    private func layer(stretch: CGFloat, blur: CGFloat = 0, brightness: Double = 1, fillHeight: Bool = false) -> some View {
        Canvas { context, size in
            var box = shot.frame
            guard box.width > 0, box.height > 0 else { return }
            if fillHeight && box.height < size.height {
                box.origin.y = 0
                box.size.height = size.height
            }
            let photo = context.resolve(image)
            var reflection = context
            reflection.translateBy(x: box.minX + 0.5, y: box.minY)
            reflection.scaleBy(x: -max(stretch, box.minX / box.width), y: 1)
            reflection.draw(photo, in: CGRect(origin: .zero, size: box.size))
            context.draw(photo, in: box)
        }
        .blur(radius: shot.size.width * blur)
        .colorMultiply(Color(white: brightness))
    }

    // Stops are offsets from the photo edge in percent of the row, with
    // alpha on the same 0...15 scale as the CSS shorthand colors.
    private func feather(_ stops: [(CGFloat, Double)], tilt: CGFloat) -> LinearGradient {
        let edge = shot.frame.minX / max(1, shot.size.width)
        let dy = tan(tilt * .pi / 180) * shot.size.width / max(1, shot.size.height) / 2
        return LinearGradient(stops: stops.map { .init(color: .black.opacity($1 / 15), location: edge + $0 / 100) },
                              startPoint: UnitPoint(x: 0, y: 0.5 - dy), endPoint: UnitPoint(x: 1, y: 0.5 + dy))
    }

    @ViewBuilder private var verticalFade: some View {
        if shot.fade.top > 0 || shot.fade.bottom > 0 {
            let box = shot.frame
            let height = max(1, shot.size.height)
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: shot.fade.top),
                                   .init(color: .black, location: 1 - shot.fade.bottom), .init(color: .clear, location: 1)],
                           startPoint: UnitPoint(x: 0.5, y: box.minY / height),
                           endPoint: UnitPoint(x: 0.5, y: box.maxY / height))
        } else {
            Color.black
        }
    }
}
#endif
