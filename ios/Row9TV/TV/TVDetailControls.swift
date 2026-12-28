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
