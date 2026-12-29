import SwiftUI

struct TVActivityRow: View {
    let group: TVActivityGroup
    let selected: Bool
    let focused: Bool
    let compactTransfer: Bool
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var entry: TVActivityEntry { group.first }
    // A single episode's progress does not describe the whole season.
    private var progress: Double? { group.isSeason ? nil : entry.progress }
    private var compact: Bool { compactTransfer && progress != nil }
    private var context: String { group.caption ?? entry.context }

    private var title: String {
        entry.title.trimmingCharacters(in: .whitespacesAndNewlines).filmText ?? "未命名"
    }

    private var symbol: String {
        if case .transfer(let job) = entry, job.task.state == "Queued" { return "clock" }
        return entry.symbol
    }

    var body: some View {
        if !entry.opensOnSelect {
            content
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
                .focusable()
        } else {
            Button(action: open) { content }
                .buttonStyle(TVMediaButton())
                .accessibilityValue(group.unread ? "未读" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var content: some View {
        HStack(spacing: 22) {
            artwork
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 14) {
                    Text(title).font(.system(size: 32, weight: .semibold)).minimumScaleFactor(0.82)
                    Spacer(minLength: 0)
                    trailingValue
                }
                HStack(spacing: 14) {
                    if !context.isEmpty {
                        Text(context).opacity(0.77)
                        Text("·").opacity(0.55).accessibilityHidden(true)
                    }
                    Text(entry.status).foregroundStyle(focused ? Cinema.paper : Cinema.quiet)
                        .layoutPriority(1)
                    if group.isSeason {
                        Image(systemName: "chevron.right").font(.system(size: 19, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                }.font(.system(size: 25, weight: .medium))
                if let progress {
                    TVTransferBar(progress: progress)
                        .environment(\.colorScheme, focused ? .light : .dark)
                }
            }.lineLimit(1)
            if case .file = entry {
                Text("手机或网页处理").font(.system(size: 23, weight: .medium)).fixedSize()
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background((focused ? Cinema.paper : Cinema.ink).opacity(0.1), in: .capsule)
            }
        }
        .padding(.horizontal, 23)
        .frame(height: compact ? 119 : 132)
        .foregroundStyle(focused ? Cinema.paper : Cinema.ink)
        .background(focused ? Cinema.ink : selected ? Cinema.ink.opacity(0.15) : .black.opacity(0.62),
                    in: .rect(cornerRadius: 21))
    }

    @ViewBuilder private var artwork: some View {
        Group {
            if compact {
                Image(systemName: symbol)
                    .font(.system(size: 34)).frame(width: 48)
                    .foregroundStyle(focused ? Cinema.paper : Cinema.quiet)
            } else {
                TVArtwork(path: entry.poster, size: .thumbnail, initials: String(title.prefix(1)),
                          alternatePath: entry.backdrop)
                    .frame(width: 71, height: 106).clipShape(.rect(cornerRadius: 10))
            }
        }
        .overlay(alignment: .topLeading) {
            if group.unread {
                Circle().fill(Cinema.vermilion).frame(width: 18, height: 18)
                    .overlay(Circle().stroke(focused ? Cinema.ink : Cinema.paper, lineWidth: 3))
                    .offset(x: -4, y: -4)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var trailingValue: some View {
        if let percent = progress {
            Text(percent / 100, format: .percent.precision(.fractionLength(1)))
                .font(.system(size: 27, weight: .medium)).monospacedDigit().fixedSize()
                .contentTransition(reduced ? .identity : .numericText(value: percent))
                .animation(TVMotion.change(reduced), value: percent)
        } else if case .record(let record) = entry, record.date.timeIntervalSince1970 > 0 {
            Text(record.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                .font(.system(size: 25, weight: .medium)).monospacedDigit().fixedSize().opacity(0.7)
        }
    }
}

struct TVActivityTab: ButtonStyle {
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(active: active, configuration: configuration)
    }

    private struct Face: View {
        let active: Bool
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduced

        var body: some View {
            configuration.label
                .font(.system(size: 29, weight: .medium))
                .foregroundStyle(active ? Cinema.paper : Cinema.ink)
                .padding(.horizontal, 25).frame(height: 60)
                .background(active ? Cinema.ink : .clear, in: .capsule)
                .contentShape(Capsule())
                .overlay(Capsule().stroke(Cinema.accent, lineWidth: 5).padding(-4).opacity(focused ? 1 : 0))
                .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .animation(TVMotion.focus(reduced), value: focused)
                .animation(TVMotion.press(reduced), value: configuration.isPressed)
                .accessibilityAddTraits(active ? .isSelected : [])
        }
    }
}

struct TVActivityBackdrop: View {
    let frame: TVBackdropFrame

    var body: some View {
        GeometryReader { bounds in
            ZStack(alignment: .topTrailing) {
                Color(red: 0.04, green: 0.043, blue: 0.05)
                TVPreparedStill(frame: frame)
                    .frame(width: bounds.size.width * 0.705, height: bounds.size.height * 0.705)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.85), location: 0.38),
                            .init(color: .black, location: 0.61)
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.9), location: 0.11),
                            .init(color: .black, location: 0.24),
                            .init(color: .black.opacity(0.69), location: 0.39),
                            .init(color: .black.opacity(0.18), location: 0.66),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .offset(y: bounds.size.height * 0.217)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
