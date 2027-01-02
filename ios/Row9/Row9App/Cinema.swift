import SwiftUI

enum Cinema {
    static let paper = color(0xf7f6f1, 0x171817)
    static let surface = color(0xfdfcf8, 0x222321)
    static let wash = color(0xebeae3, 0x292a28)
    static let mark = color(0x373730, 0xdfded5)
    static let ink = color(0x22221f, 0xf3f1e9)
    static let quiet = color(0x65645d, 0xb3b2aa, increased: (0x44433d, 0xdad9d1))
    static let line = color(0xdeddd4, 0x3c3c37)
    static let accent = color(0xb83b19, 0xff906a, increased: (0x8b2b11, 0xffb79e))
    static let favorite = color(0x955f51, 0xd09b88)
    static let vermilion = color(0xe84b20, 0xff764b)
    #if os(iOS)
    static let failure = color(0xa3232c, 0xff99a4, increased: (0x821421, 0xffc4c9))
    #endif

    private static func color(_ light: Int, _ dark: Int, increased: (light: Int, dark: Int)? = nil) -> Color {
        Color(
            uiColor: UIColor { traits in
                let isDark = traits.userInterfaceStyle == .dark
                var hex = isDark ? dark : light
                #if os(iOS)
                if traits.accessibilityContrast == .high, let increased {
                    hex = isDark ? increased.dark : increased.light
                }
                #endif
                return UIColor(
                    red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
            })
    }

    static func heading(_ size: CGFloat = 29) -> Font {
        #if os(tvOS)
        return .custom("SourceHanSerifCN-SemiBold", size: size, relativeTo: .title)
        #else
        if UIFont(name: "STSongti-SC-Bold", size: size) != nil {
            return .custom("STSongti-SC-Bold", size: size, relativeTo: .title)
        }
        return .custom("Baskerville-SemiBold", size: size, relativeTo: .title).weight(.semibold)
        #endif
    }
}

/// Only initial loads and appending a page need a list indicator.
enum CinemaListLoad {
    case initial, refresh, more

    init(next: Bool, refreshing: Bool) {
        self = next ? .more : (refreshing ? .refresh : .initial)
    }
}

/// Decorative when a button or surrounding status already describes the operation.
struct CinemaIndicator: View {
    var tint: Color = Cinema.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: "hourglass").font(.footnote).foregroundStyle(tint)
            } else {
                ProgressView().controlSize(.small).tint(tint)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// One status per operation. Only use iconOnly where the context is already visible.
struct CinemaLoading: View {
    let label: String
    let iconOnly: Bool
    let tint: Color

    init(_ label: String, iconOnly: Bool = false, tint: Color = Cinema.accent) {
        self.label = label
        self.iconOnly = iconOnly
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 10) {
            CinemaIndicator(tint: tint)
            if !iconOnly {
                Text(label + "…").font(.subheadline).foregroundStyle(Cinema.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

struct CinemaWordmark: View {
    var height: CGFloat = 34

    var body: some View {
        Image("Row9Wordmark")
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Row 9")
    }
}

/// The lettering portion of the combined portrait and wordmark asset.
struct CinemaLettering: View {
    let height: CGFloat

    var body: some View {
        Image("Row9Wordmark").renderingMode(.original).resizable()
            .frame(width: height * 3.36, height: height)
            .frame(width: height * 2.31, alignment: .trailing).clipped()
            .accessibilityLabel("Row 9")
    }
}

struct AppearanceButton: View {
    @AppStorage("row9.appearance") private var appearance = "system"
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            appearance = scheme == .light ? "dark" : "light"
        } label: {
            Label("切换明暗主题", systemImage: scheme == .light ? "moon" : "sun.max")
                .labelStyle(.iconOnly)
        }
        .contextMenu {
            Button("跟随系统") { appearance = "system" }
        }
    }
}

struct SectionHeading: View {
    let title: String
    let eyebrow: String
    var detail: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(eyebrow)
                if !detail.isEmpty {
                    Rectangle().frame(width: 25, height: 1)
                    Text(detail).monospacedDigit()
                }
            }
            .font(.caption.weight(.semibold)).tracking(1.5)
            .foregroundStyle(Cinema.accent)
            Text(title).font(Cinema.heading()).foregroundStyle(Cinema.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CinemaFilter<Value: Hashable>: View {
    let items: [(Value, String)]
    @Binding var selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(items, id: \.0) { value, title in
                    Button {
                        selection = value
                    } label: {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .foregroundStyle(selection == value ? Cinema.paper : Cinema.quiet)
                            .background(selection == value ? Cinema.ink : .clear, in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: selection == value)
                    .accessibilityAddTraits(selection == value ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

/// Inline disclosures move the layout once. The label never fades independently.
enum CinemaDisclosure {
    static func motion(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }

    struct PressStyle: ButtonStyle {
        var color = Cinema.accent
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.foregroundStyle(configuration.isPressed ? Cinema.vermilion : color)
        }
    }
}

struct CinemaDisclosureButton: View {
    @Binding var expanded: Bool
    let title: String
    var alignment: Alignment = .center
    var iconOnly = false
    var color = Cinema.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(CinemaDisclosure.motion(reduceMotion: reduceMotion)) {
                expanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                if !iconOnly { Text(title).contentTransition(.identity) }
                Image(systemName: "chevron.down").font(.caption2.bold())
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(CinemaDisclosure.PressStyle(color: color))
        .accessibilityLabel(title)
        .accessibilityValue(expanded ? "已展开" : "已收起")
    }
}

/// For newest-first lists. A single extra row takes the same space as a disclosure.
struct CinemaHistoryRows<Item, ID: Hashable, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    let preview: Int?
    @ViewBuilder let row: (Item) -> Row
    @State private var expanded = false

    var body: some View {
        let count = preview ?? items.count
        let more = items.count > count + 1
        ForEach(items.prefix(more ? count : items.count), id: id, content: row)
        if more {
            CinemaDisclosureButton(
                expanded: $expanded, title: expanded ? "收起" : "更早的 \(items.count - count) 条记录"
            )
            .accessibilityIdentifier("history.earlier")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items.dropFirst(count), id: id, content: row)
            }
            .cinemaReveal(expanded)
            .disabled(!expanded)
        }
    }
}

extension View {
    func cinemaReveal(_ expanded: Bool) -> some View {
        fixedSize(horizontal: false, vertical: true)
            .frame(height: expanded ? nil : 0, alignment: .top)
            .clipped()
            .allowsHitTesting(expanded)
            .accessibilityHidden(!expanded)
    }
}
