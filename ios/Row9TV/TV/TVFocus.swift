import SwiftUI
import UIKit

// A touch can produce several focus proposals, including momentum after lift-off.
// A new contact or physical press resets the limit without a time-based lockout.
enum TVVerticalSwipe {
    case unrestricted, ready, stepped

    func allows(_ heading: UIFocusHeading) -> Bool {
        self != .stepped || heading.isDisjoint(with: [.up, .down])
    }

    mutating func didMove(_ heading: UIFocusHeading) {
        if self == .ready, !heading.isDisjoint(with: [.up, .down]) { self = .stepped }
    }
}

// Visited tabs and a covered navigation destination can remain mounted.
enum TVFocusPage: Equatable {
    case login, tab(TVTab), destination(UUID)
}

extension EnvironmentValues {
    @Entry var tvFocusPage: TVFocusPage = .login
}

typealias TVMoveAction = @MainActor () -> Void
typealias TVMoveRoute = @MainActor (MoveCommandDirection) -> TVMoveAction?

@MainActor
final class TVFocusRoutes {
    fileprivate let anchors = NSHashTable<TVRouteAnchor>.weakObjects()
    private var pending = false
    private var input = 0
    private var pendingCommand: Int?
    private var homeArrow = false
    private(set) var swipe = TVVerticalSwipe.unrestricted
    private(set) var awaitingVerticalMove = false

    func beginInput(touch: Bool, enabled: Bool, homeArrow: Bool = false) {
        input &+= 1
        swipe = touch && enabled ? .ready : .unrestricted
        self.homeArrow = homeArrow && enabled
        awaitingVerticalMove = enabled
    }

    // One press may generate several candidates and a late move command.
    // After the first step, only an arrow still held down can repeat.
    func allows(_ heading: UIFocusHeading, repeating: Bool) -> Bool {
        guard swipe.allows(heading) else { return false }
        return !homeArrow || awaitingVerticalMove || repeating || heading.isDisjoint(with: [.up, .down])
    }

    func didMove(_ heading: UIFocusHeading) {
        swipe.didMove(heading)
        if !heading.isDisjoint(with: [.up, .down]) { awaitingVerticalMove = false }
    }

    // tvOS can deliver a move command without proposing a focus candidate.
    // A late command for an already routed swipe or held button must do nothing.
    func completeVerticalMove(_ direction: MoveCommandDirection, fallback: @escaping @MainActor () -> TVMoveAction?) {
        guard awaitingVerticalMove, pendingCommand != input, !pending,
              direction == .up || direction == .down else { return }
        // The command may arrive before UIKit commits its candidate. Give the
        // native move priority and never apply a command from an older contact.
        let ticket = input
        pendingCommand = ticket
        Task { @MainActor [weak self] in
            guard let self, pendingCommand == ticket else { return }
            pendingCommand = nil
            guard input == ticket, awaitingVerticalMove, !pending,
                  let action = fallback() else { return }
            didMove(direction == .up ? .up : .down)
            action()
        }
    }

    // Resolve from the current focus before the system commits a nearby candidate.
    // Return nil from a route to leave movement inside ordinary controls to tvOS.
    func handle(_ heading: UIFocusHeading, on page: TVFocusPage) -> Bool {
        let direction: MoveCommandDirection
        let axis: Axis
        switch heading {
        case .up: (direction, axis) = (.up, .vertical)
        case .down: (direction, axis) = (.down, .vertical)
        case .left: (direction, axis) = (.left, .horizontal)
        case .right: (direction, axis) = (.right, .horizontal)
        default: return false
        }
        for anchor in anchors.allObjects where anchor.page == page && anchor.axis == axis && anchor.window != nil {
            guard let action = anchor.route?(direction) else { continue }
            if !pending {
                didMove(heading)
                pending = true
                // Changing focus from inside shouldUpdateFocus would re-enter UIKit.
                Task { @MainActor [weak self, weak anchor] in
                    defer { self?.pending = false }
                    guard let anchor, anchor.window != nil, anchor.page == page, anchor.route != nil,
                          anchor.navigation?.focusPage == page else { return }
                    action()
                }
            }
            return true
        }
        return false
    }
}

private final class TVRouteAnchor: UIView {
    weak var navigation: TVNavigation?
    var page = TVFocusPage.login
    var axis = Axis.vertical
    var route: TVMoveRoute?
}

private struct TVRouteMarker: UIViewRepresentable {
    let axis: Axis
    let route: TVMoveRoute
    @Environment(\.tvFocusPage) private var page
    @Environment(TVNavigation.self) private var nav

    func makeUIView(context: Context) -> TVRouteAnchor {
        let view = TVRouteAnchor()
        view.isUserInteractionEnabled = false
        view.navigation = nav
        nav.focusRoutes.anchors.add(view)
        return view
    }

    func updateUIView(_ view: TVRouteAnchor, context: Context) {
        view.page = page
        view.axis = axis
        view.route = route
    }

    static func dismantleUIView(_ view: TVRouteAnchor, coordinator: ()) { view.route = nil }
}

extension View {
    func tvVerticalMove(_ route: @escaping TVMoveRoute) -> some View {
        background { TVRouteMarker(axis: .vertical, route: route) }
    }

    func tvHorizontalMove(_ route: @escaping TVMoveRoute) -> some View {
        background { TVRouteMarker(axis: .horizontal, route: route) }
    }

    func tvAlignRow(when focused: Bool) -> some View {
        background { TVRowMarker(focused: focused) }
    }
}

struct TVRowAlignment {
    static func offset(frame: CGRect, content: CGFloat, viewport: CGFloat, inset: UIEdgeInsets) -> CGFloat {
        let height = viewport - inset.top - inset.bottom
        let target = frame.height > height ? frame.minY : frame.midY - height / 2
        return max(0, min(target, content - height)) - inset.top
    }
}

private struct TVRowMarker: UIViewRepresentable {
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        view.reduced = reduced
        if view.rowFocused != focused {
            view.rowFocused = focused
            if focused { view.align() }
        }
    }

    final class Marker: UIView {
        var rowFocused = false
        var reduced = false
        private var scheduled = false

        override func layoutSubviews() {
            super.layoutSubviews()
            if rowFocused { align() }
        }

        func align() {
            guard !scheduled else { return }
            scheduled = true
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self else { return }
                scheduled = false
                guard rowFocused, window != nil, bounds.height > 0 else { return }
                var parent = superview
                while let view = parent {
                    if let scroll = view as? UIScrollView {
                        guard !scroll.isDragging, scroll.bounds.height > 0 else { return }
                        let y = TVRowAlignment.offset(frame: convert(bounds, to: scroll), content: scroll.contentSize.height,
                                                       viewport: scroll.bounds.height, inset: scroll.adjustedContentInset)
                        guard abs(scroll.contentOffset.y - y) > 1 else { return }
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: !reduced)
                        return
                    }
                    parent = view.superview
                }
            }
        }
    }
}
