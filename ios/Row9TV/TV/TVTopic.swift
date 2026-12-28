import SwiftUI

struct TVTopic: View {
    let title: String
    let items: [TVListFilm]
    @Environment(TVNavigation.self) private var nav
    @FocusState private var focus: String?
    @State private var selection: String?

    var body: some View {
        let current = items.first { $0.id == selection } ?? items.first
        VStack(alignment: .leading, spacing: 0) {
            heading
            if let current {
                Spacer(minLength: 14)
                TVDiscoveryInfo(item: current, chart: false)
                Spacer(minLength: 32)
                posters.defaultFocus($focus, current.id)
            } else {
                TVMessage(text: "专题暂无作品")
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { TVDiscoveryBackdrop(item: current, chart: false).ignoresSafeArea() }
        .foregroundStyle(Cinema.ink)
        .onChange(of: focus) { _, next in
            // Preserve the same backdrop while the detail screen takes focus.
            if let next { selection = next }
        }
    }

    private var heading: some View {
        let gold = Color(red: 0.94, green: 0.78, blue: 0.50)
        return HStack(spacing: 10) {
            Image(systemName: "laurel.leading").foregroundStyle(gold).accessibilityHidden(true)
            Text(title).font(.system(size: 42, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.68)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("topic.title")
            Image(systemName: "laurel.trailing").foregroundStyle(gold).accessibilityHidden(true)
            Text("\(items.count) 部").font(.system(size: 28, weight: .medium))
                .foregroundStyle(Cinema.quiet).fixedSize().padding(.leading, 15)
                .accessibilityIdentifier("topic.count")
        }
        .font(.system(size: 44, weight: .medium))
        .frame(height: 82)
    }

    private var posters: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 30) {
                ForEach(items) { item in
                    TVPoster(item: item, caption: .year) { nav.push(.detail($0)) }
                        .containerRelativeFrame(.horizontal, count: 6, spacing: 30)
                        .focused($focus, equals: item.id)
                        .accessibilityIdentifier("topic.film." + item.id)
                }
            }
            .padding(.vertical, 16)
        }
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .frame(height: 520)
    }
}
