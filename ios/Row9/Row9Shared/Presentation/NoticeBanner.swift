import SwiftUI

struct NoticeBanner: View {
    let notice: ActivityNotice
    let artwork: UIImage?

    var body: some View {
        let spec = notice.formats
        let marks = FilmFormats(resolution: spec.resolution, effect: spec.effect, enhanced: spec.enhanced,
                                sound: spec.sound, carrier: spec.carrier)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(notice.status).foregroundStyle(Cinema.accent)
                if !notice.subtitle.isEmpty {
                    Rectangle().fill(Cinema.accent).frame(width: 19, height: 1)
                    Text(notice.subtitle).monospacedDigit()
                }
            }
            .font(.caption.weight(.semibold))
            Text(notice.title).font(Cinema.heading(23)).lineLimit(2).minimumScaleFactor(0.84)
            if marks.isEmpty || !["可观看", "下载完成"].contains(notice.status) {
                Text(notice.body).font(.footnote).lineLimit(2)
            } else {
                FilmListFormats(formats: marks, singleLine: true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            GeometryReader { bounds in
                ZStack {
                    if let artwork {
                        // Keep more of the upper third when cropping a still to the wide banner.
                        let excess = bounds.size.width * artwork.size.height / max(artwork.size.width, 1) - bounds.size.height
                        Image(uiImage: artwork).resizable().scaledToFill()
                            .offset(y: max(0, excess) * 0.15)
                    } else {
                        Image("Row9Horizon").resizable().scaledToFill()
                    }
                }
                .frame(width: bounds.size.width, height: bounds.size.height)
                .clipped()
                .overlay(LinearGradient(colors: [.black.opacity(0.86), .black.opacity(0.61), .black.opacity(0.12)],
                                        startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.48)], startPoint: .center, endPoint: .bottom))
            }
        }
        .foregroundStyle(Cinema.ink)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([notice.title, notice.subtitle, notice.body].filter { !$0.isEmpty }.joined(separator: "，"))
    }
}
