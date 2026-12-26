import SwiftUI

enum FilmFormat: String, Identifiable, CaseIterable {
    case uhd, fhd, hd, sd, vision, hdr, plus, imax
    case atmos, thd, dd, ddp, dtsx, ma, thdatmos, ddpatmos

    var id: String { rawValue }
    var label: String {
        switch self {
        case .uhd: "4K UHD"
        case .fhd: "FHD"
        case .hd: "HD"
        case .sd: "SD"
        case .vision: "Dolby Vision"
        case .hdr: "HDR10"
        case .plus: "HDR10+"
        case .imax: "IMAX Enhanced"
        case .atmos: "Dolby Atmos"
        case .thd: "Dolby TrueHD"
        case .dd: "Dolby Digital"
        case .ddp: "Dolby Digital Plus"
        case .dtsx: "DTS:X"
        case .ma: "DTS-HD MA"
        case .thdatmos: "Dolby TrueHD + Atmos"
        case .ddpatmos: "Dolby Digital Plus + Atmos"
        }
    }
}

// Xcode bundles the same file as Vue. Dimensions are in em unless explicitly named Points.
struct FilmMarkMetrics: Decodable {
    struct Frame: Decodable {
        let width: CGFloat
        let height, zoom, canvasHeight, offsetY: CGFloat?
    }

    struct Compact: Decodable {
        struct Override: Decodable {
            let width, zoom, canvasHeight, top, margin: CGFloat?
        }
        let capHeight: CGFloat
        let swiftUIBaselineOffsetPoints: CGFloat
        let overrides: [String: Override]
    }

    let formats, tracks: [String: Frame]
    let lossless: Frame
    let list: Compact

    static let shared: FilmMarkMetrics? = {
        guard let url = Bundle.main.url(forResource: "format-metrics", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FilmMarkMetrics.self, from: data)
    }()
}

struct FilmMarkArtwork: View {
    let asset: String
    let label: String
    let metrics: FilmMarkMetrics.Frame
    let scale: CGFloat

    var body: some View {
        let height = metrics.height ?? 1
        let width = scale * metrics.width
        Image(asset)
            .renderingMode(.template).resizable().scaledToFit()
            .frame(width: width * (metrics.zoom ?? 1), height: scale * (metrics.canvasHeight ?? height))
            .frame(width: width, height: scale * height)
            .clipped()
            .offset(y: scale * (metrics.offsetY ?? 0))
            .foregroundStyle(Cinema.mark)
            .accessibilityLabel(label)
    }
}

/// The formats of one file. Audio and carrier must describe the same track.
struct FilmFormats: Equatable {
    enum Picture: Equatable {
        case logo(FilmFormat)
        case text(String)

        var label: String {
            switch self {
            case .logo(let mark): mark.label
            case .text(let value): value
            }
        }
    }

    let resolution: Picture?
    // Lists use wordmarks. Edition details retain the original resolution.
    let resolutionMark: FilmFormat?
    private(set) var range: Picture?
    private(set) var secondaryRange: Picture?
    let enhanced: Bool
    private(set) var audio: FilmFormat?
    var codec: String?
    var channels: String?
    let episode: String?
    var hasPicture: Bool { resolution != nil || range != nil || enhanced }
    var hasSound: Bool { audio != nil || codec != nil }
    var isEmpty: Bool { !hasPicture && !hasSound }

    mutating func setAudio(_ mark: FilmFormat?, fallback: String?, channels: String? = nil) {
        audio = mark
        codec = mark == nil ? fallback?.filmText : nil
        self.channels = channels
    }

    // The detail card keeps the precise resolution in its technical notes.
    var marks: [FilmFormat] {
        var result: [FilmFormat] = []
        if case .logo(let mark) = resolution { result.append(mark) }
        if case .logo(let mark) = range { result.append(mark) }
        if enhanced { result.append(.imax) }
        if let audio { result.append(audio) }
        return result
    }

    var text: String {
        guard !isEmpty else { return "" }
        var parts = [episode]
        if case .text(let value) = resolution { parts.append(value) }
        if case .text(let value) = range { parts.append(value) }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    init(resolution: String?, effect: String?, enhanced: Bool?, sound: String?, carrier: String?,
         bestAudio: String? = nil, defaultAudio: String? = nil, episode: Int? = nil) {
        let raw = resolution?.trimmingCharacters(in: .whitespacesAndNewlines).filmText
        switch raw?.lowercased() {
        case "4k", "2160p": resolutionMark = .uhd
        case "1080p", "fhd": resolutionMark = .fhd
        case "720p", "hd": resolutionMark = .hd
        case "480p", "576p", "sd": resolutionMark = .sd
        default: resolutionMark = nil
        }
        self.resolution = resolutionMark == .uhd ? .logo(.uhd) : raw.map(Picture.text)
        switch effect?.lowercased() {
        case "vision", "dv", "dolby vision": range = .logo(.vision)
        case "hdr", "hdr10": range = .logo(.hdr)
        case "plus", "hdr10+": range = .logo(.plus)
        case "sdr": range = .text("SDR")
        default: range = effect?.filmText.map(Picture.text)
        }
        self.enhanced = enhanced == true
        audio = Self.audio(sound, carrier, best: bestAudio?.filmText, playback: defaultAudio?.filmText)
        self.episode = episode.map { String(format: "E%02d", $0) }
    }

    // Use supplied release fields only. Generic HDR and multi-track labels must stay literal.
    static func release(resolution: String?, range: String?, audio: String?) -> FilmFormats {
        func known(_ value: String?) -> String? {
            guard let text = value?.filmText, text != "未知", text != "未标注" else { return nil }
            return text
        }
        func badge(_ token: String) -> Picture {
            if token.uppercased() == "HDR" { return .text(token) }
            return FilmFormats(resolution: nil, effect: token, enhanced: nil, sound: nil, carrier: nil).range
                ?? .text(token)
        }
        var result = FilmFormats(resolution: known(resolution), effect: nil, enhanced: nil, sound: nil, carrier: nil)
        if let text = known(range) {
            let ranges = text.components(separatedBy: " / ")
            result.range = ranges.count == 2 ? badge(ranges[0]) : badge(text)
            if ranges.count == 2 { result.secondaryRange = badge(ranges[1]) }
        }
        if let text = known(audio) {
            let parts = text.wholeMatch(of: /([^\/]+?) (\d+\.\d(?:\.\d)?)/)
            let name = parts.map { String($0.1) } ?? text
            let mark: FilmFormat? = switch name {
            case "DD+ Atmos": .ddpatmos
            case "TrueHD Atmos": .thdatmos
            default: audioMark(fields: [name])
            }
            result.setAudio(mark, fallback: name, channels: parts.map { String($0.2) })
        }
        return result
    }

    static func audioMark(fields: [String]) -> FilmFormat? {
        if fields.contains("DTS:X") { return .dtsx }
        let atmos = fields.contains("Dolby Atmos")
        if fields.contains("TrueHD") { return atmos ? .thdatmos : .thd }
        if fields.contains("DD+") { return atmos ? .ddpatmos : .ddp }
        if fields.contains("Dolby Digital") { return .dd }
        if fields.contains("DTS-HD MA") { return .ma }
        return atmos ? .atmos : nil
    }

    private static func audio(_ sound: String?, _ carrier: String?, best: String?, playback: String?) -> FilmFormat? {
        let code = sound?.filmText ?? carrier?.filmText
        // Older servers sent the playback track's codes. If the tracks differ,
        // take both fields from the best label, even when it has no logo.
        if let label = best ?? playback, code == nil || (playback != nil && best != playback) {
            guard !label.contains("评论音轨"), !label.contains("独立配乐") else { return nil }
            return audioMark(fields: label.components(separatedBy: " · "))
        }
        guard let code else { return nil }
        switch (code, carrier) {
        case ("atmos", "thd"): return .thdatmos
        case ("atmos", "ddp"): return .ddpatmos
        default:
            guard let kind = FilmFormat(rawValue: code),
                [.atmos, .thd, .dd, .ddp, .ma, .dtsx].contains(kind) else { return nil }
            return kind
        }
    }
}

/// Keep each file's picture and sound together. A wrapped row needs no divider.
private struct FormatDivider: View {
    let scale: CGFloat

    var body: some View {
        Rectangle().fill(Cinema.quiet.opacity(0.45))
            .frame(width: 0.6, height: scale * 0.93)
            .accessibilityHidden(true)
    }
}

struct FilmCodecMark: View {
    let codec: String
    let scale: CGFloat

    var body: some View {
        if let metrics = FilmMarkMetrics.shared?.tracks[codec.lowercased()] {
            FilmMarkArtwork(asset: "track-" + codec.lowercased(), label: codec, metrics: metrics, scale: scale)
        } else {
            Text(codec).font(.footnote).foregroundStyle(Cinema.mark)
        }
    }
}

struct FilmListFormats: View {
    let formats: FilmFormats
    @ScaledMetric(relativeTo: .caption) private var markSize: CGFloat = 10.8
    var detail = false
    var singleLine = false
    var constrained = false
    private var scale: CGFloat {
        #if os(tvOS)
        return detail ? 23 : 19
        #else
        if constrained { return min(markSize, 9.3) }
        return min(detail ? markSize * 1.25 : markSize, detail ? 17 : 14)
        #endif
    }
    private var cap: CGFloat { scale * (FilmMarkMetrics.shared?.list.capHeight ?? 1) }
    private var height: CGFloat {
        let margin = formats.marks.compactMap { FilmMarkMetrics.shared?.list.overrides[$0.rawValue]?.margin }.max() ?? 0
        return cap + scale * max(1, margin * 2)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: constrained ? 5 : 9) {
                picture
                if formats.hasSound {
                    if formats.hasPicture {
                        FormatDivider(scale: scale)
                            .alignmentGuide(.firstTextBaseline) { [cap] d in (d.height + cap) / 2 }
                    }
                    sound
                }
            }.fixedSize()
            if singleLine {
                if formats.hasPicture {
                    HStack(alignment: .firstTextBaseline, spacing: 6) { picture }.fixedSize()
                    if let first = formats.resolution ?? formats.range { badge(first) }
                } else { sound }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if formats.hasPicture { HomeRatingFlowLayout(spacing: 9) { picture } }
                    if formats.hasSound { sound }
                }
            }
        }
        .foregroundStyle(Cinema.mark)
    }

    private var sound: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let audio = formats.audio {
                mark(audio)
            } else if let codec = formats.codec {
                FilmCodecMark(codec: codec, scale: scale)
                    .frame(height: height)
                    .alignmentGuide(.firstTextBaseline) { [cap] d in (d.height + cap) / 2 }
            }
            if let channels = formats.channels { Text(channels).font(.caption).monospacedDigit() }
        }
    }

    @ViewBuilder private var picture: some View {
        if let resolution = formats.resolution {
            if let logo = formats.resolutionMark {
                mark(logo).accessibilityLabel(resolution.label)
            } else {
                badge(resolution)
            }
        }
        if let range = formats.range { badge(range) }
        if let secondary = formats.secondaryRange { badge(secondary) }
        if formats.enhanced { mark(.imax) }
    }

    @ViewBuilder private func badge(_ value: FilmFormats.Picture) -> some View {
        switch value {
        case .logo(let logo): mark(logo)
        case .text(let original):
            Text(original)
                .font(.system(size: scale * 11.8 / 10.8, weight: .semibold)).tracking(-0.15)
                .fixedSize().frame(height: height)
                .offset(x: original == "SDR" ? -0.85 : -1)
                .accessibilityLabel(original)
        }
    }

    @ViewBuilder private func mark(_ name: FilmFormat) -> some View {
        if let metrics = FilmMarkMetrics.shared, let base = metrics.formats[name.rawValue] {
            // The list canvas starts at the cap line; detail offsets do not apply here.
            let rule = metrics.list.overrides[name.rawValue]
            let width = scale * (rule?.width ?? base.width)
            let canvas = scale * (rule?.canvasHeight ?? 1)
            // Single-line marks sit on the native text baseline. Stacked marks stay centered.
            let baseline = rule?.margin == nil ? metrics.list.swiftUIBaselineOffsetPoints : 0
            Image("format-" + name.rawValue)
                .renderingMode(.template).resizable().scaledToFit()
                .frame(width: width * (rule?.zoom ?? 1), height: canvas)
                .offset(y: (canvas - cap) / 2 + scale * (rule?.top ?? 0) + baseline)
                .frame(width: width, height: height)
                .alignmentGuide(.firstTextBaseline) { [cap] d in (d.height + cap) / 2 }
                .accessibilityLabel(name.label)
        } else {
            Text(name.label).font(.caption)
        }
    }
}

struct HomeRatingFlowLayout: Layout {
    let spacing: CGFloat

    init(spacing: CGFloat = 8) {
        self.spacing = spacing
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) -> CGSize {
        arrangement(for: subviews, maxWidth: proposal.width).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) {
        let arrangement = arrangement(for: subviews, maxWidth: bounds.width)
        for item in arrangement.items {
            subviews[item.index].place(
                at: CGPoint(x: bounds.minX + item.origin.x, y: bounds.minY + item.origin.y),
                proposal: ProposedViewSize(item.size)
            )
        }
    }

    private func arrangement(for subviews: Subviews, maxWidth: CGFloat?) -> (items: [LayoutItem], size: CGSize) {
        let availableWidth = maxWidth ?? .infinity
        var items: [LayoutItem] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var contentWidth: CGFloat = 0

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if x > 0, x + size.width > availableWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }

            items.append(LayoutItem(index: index, origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            contentWidth = max(contentWidth, x - spacing)
        }

        return (
            items,
            CGSize(
                width: maxWidth ?? contentWidth,
                height: y + rowHeight
            )
        )
    }

    private struct LayoutItem {
        let index: Subviews.Index
        let origin: CGPoint
        let size: CGSize
    }
}

extension String {
    var filmText: String? { isEmpty ? nil : self }
}
