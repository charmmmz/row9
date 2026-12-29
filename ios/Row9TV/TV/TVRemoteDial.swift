import GameController
import UIKit
import SwiftUI

/// Positions are relative to the physical centre, with positive Y pointing up.
/// Keep the fractional step across samples, including changes of direction.
struct TVRemoteRotation {
    private let divisions: Double
    private var start: Double?

    init(stepsPerTurn: Int = 7) {
        divisions = Double(max(1, stepsPerTurn))
    }
    private var initialRadius = 0.0
    private var position = 0.0
    private(set) var steps = 0
    private(set) var turning = false
    private(set) var rejected = false

    var offset: Double? {
        guard start != nil, !rejected else { return nil }
        return max(-0.5, min(0.5, position - Double(steps)))
    }

    mutating func sample(x: Double, y: Double) {
        guard !rejected else { return }
        let radius = hypot(x, y)
        guard radius.isFinite, radius >= (start == nil ? 0.62 : 0.50) else {
            rejected = true
            return
        }
        let angle = atan2(x, y)
        guard let start else {
            start = angle
            initialRadius = radius
            return
        }
        let angleFromStart = angle - start
        // A straight swipe entering from the edge moves primarily toward the centre.
        let tangential = abs(sin(angleFromStart)) * initialRadius
        if !turning, abs(radius - initialRadius) > max(0.095, tangential * 0.62) {
            rejected = true
            return
        }
        update(angleFromStart)
    }

    fileprivate mutating func sample(from origin: CGPoint, to point: CGPoint, around center: CGPoint) {
        let initial = atan2(origin.x - center.x, center.y - origin.y)
        start = initial
        update(atan2(point.x - center.x, center.y - point.y) - initial)
    }

    private mutating func update(_ angle: Double) {
        // Unwrap to the closest turn. Recomputing from the first sample avoids
        // drift when refining the estimated centre or reversing across ±π.
        let partial = angle * divisions / (2 * .pi)
        let next = partial + divisions * ((position - partial) / divisions).rounded()
        guard abs(next - position) <= divisions * 0.252 else { rejected = true; return }
        position = next
        if abs(position) >= divisions * 0.023 { turning = true }
        // A little hysteresis on either side of half a step prevents boundary chatter.
        if abs(position - Double(steps)) >= 0.54 { steps = Int(position.rounded()) }
    }
}

/// UIKit sometimes owns the entire gesture. Its indirect locations are relative
/// to the first touch, so infer the centre from a curved path, never the screen.
struct TVRemoteArc {
    private let start: CGPoint
    private var last: CGPoint
    private var count = 0
    private var twiceArea = 0.0
    private var xx = 0.0, xy = 0.0, yy = 0.0
    private var xr = 0.0, yr = 0.0

    init(start: CGPoint) { self.start = start; last = start }

    mutating func append(_ point: CGPoint, to rotation: inout TVRemoteRotation) {
        guard !rotation.rejected, hypot(point.x - last.x, point.y - last.y) >= 6 else { return }
        // Fit a circle through the initial contact using all samples so far.
        // 2(x·cx + y·cy) = x² + y², with the initial contact as the origin.
        let x = point.x - start.x, y = point.y - start.y
        let halfSquare = (x * x + y * y) / 2
        twiceArea += (last.x - start.x) * y - (last.y - start.y) * x
        last = point
        count += 1
        xx += x * x
        xy += x * y
        yy += y * y
        xr += x * halfSquare
        yr += y * halfSquare
        let determinant = xx * yy - xy * xy
        guard count >= 3, determinant > 0 else { return }
        let dx = (yy * xr - xy * yr) / determinant
        let dy = (xx * yr - xy * xr) / determinant
        let radius = hypot(dx, dy)
        guard radius >= 26, radius.isFinite else { return }
        if !rotation.turning {
            // The signed area between the path and its chord cancels small
            // back-and-forth deviations along an otherwise straight swipe.
            let chord = hypot(x, y)
            guard chord >= max(24, radius * 0.40),
                  abs(twiceArea) >= max(chord * 6.5, halfSquare * 0.13) else { return }
        }
        rotation.sample(from: start, to: point, around: CGPoint(x: start.x + dx, y: start.y + dy))
    }
}

/// Only the underline observes sub-day motion. The agenda and cover change at day boundaries.
@MainActor @Observable
final class TVCalendarDialFeedback {
    var offset: Double?
}

@MainActor
final class TVRemoteDial: UIGestureRecognizer {
    let feedback = TVCalendarDialFeedback()
    private weak var target: TVDialTarget?
    private weak var card: TVCardMotion?
    var acceptsInput: () -> Bool = { true }
    private var divisions = 7
    private var pad: GCMicroGamepad?
    private var wasAbsolute = false
    private var rotation = TVRemoteRotation()
    private var padContact = false
    private var arc: TVRemoteArc?
    private var origin: CGPoint?
    private(set) var blocksMovement = false

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        allowedPressTypes = []
        cancelsTouchesInView = false
        delaysTouchesEnded = false
        isEnabled = false
    }

    func focus(_ new: TVDialTarget?) {
        let count = new?.steps ?? 7
        guard target !== new || count != divisions else { return }
        target = new
        divisions = count
        press()
        updateInput()
    }

    func resign(_ old: TVDialTarget) {
        if target === old { focus(nil) }
    }

    func highlight(_ motion: TVCardMotion, active: Bool) {
        if active {
            if card !== motion { card?.position = nil }
            card = motion
        } else if card === motion {
            motion.position = nil
            card = nil
        }
        updateInput()
    }

    private func updateInput() {
        let needed = target != nil || card != nil
        guard isEnabled != needed else { return }
        isEnabled = needed
        if !needed {
            NotificationCenter.default.removeObserver(self)
            detach()
            return
        }
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(self, selector: #selector(remoteChanged(_:)), name: name, object: nil)
        }
        findRemote()
    }

    @objc nonisolated private func remoteChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, isEnabled else { return }
            findRemote()
        }
    }

    private func findRemote() {
        var remote = GCController.controllers().first {
            $0.microGamepad is GCDirectionalGamepad && $0.microGamepad?.dpad.isAnalog == true
                && $0.productCategory != GCProductCategoryControlCenterRemote
        }
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = TVFixture.dialRemote { remote = fixture }
        #endif
        guard remote?.microGamepad !== pad else { return }
        detach()
        guard let input = remote?.microGamepad, input.dpad.valueChangedHandler == nil else { return }
        pad = input
        wasAbsolute = input.reportsAbsoluteDpadValues
        input.reportsAbsoluteDpadValues = true
        input.dpad.valueChangedHandler = { [weak self] dpad, _, _ in
            // GCDevice uses the main queue by default. Ignore callbacks queued before detaching.
            MainActor.assumeIsolated {
                guard let self, self.pad?.dpad === dpad else { return }
                // The two axes can notify separately. Read the current pair so a
                // lift doesn't rotate back through (0, oldY) before reaching zero.
                self.sample(x: Double(dpad.xAxis.value), y: Double(dpad.yAxis.value))
            }
        }
    }

    private func detach() {
        pad?.dpad.valueChangedHandler = nil
        pad?.reportsAbsoluteDpadValues = wasAbsolute
        pad = nil
        finish()
        blocksMovement = false
    }

    func sample(x: Double, y: Double) {
        guard acceptsInput(), target != nil || card != nil else { press(); return }
        if x == 0 && y == 0 {
            if padContact { finish() }
            return
        }
        if !padContact {
            // The first source to identify a turn owns the rest of this contact.
            guard !rotation.turning else { return }
            arc = nil
            padContact = true
            blocksMovement = false
        }
        if !rotation.turning {
            card?.position = TVCardMotion.normalized(x: x, y: -y)
        }
        guard target != nil else { return }
        let previous = rotation.steps
        rotation.sample(x: x, y: y)
        apply(from: previous)
    }

    private func apply(from previous: Int) {
        if rotation.turning { blocksMovement = true; card?.position = nil }
        if rotation.steps != previous { target?.advance?(rotation.steps - previous) }
        feedback.offset = rotation.offset
    }

    private func finish() {
        arc = nil
        origin = nil
        padContact = false
        rotation = TVRemoteRotation(stepsPerTurn: divisions)
        card?.position = nil
        feedback.offset = nil
        // A swipe can still propose focus movement after lift-off. Release the
        // guard with the next physical input, never after an arbitrary timeout.
    }

    func press(interrupt: Bool = false) {
        finish()
        blocksMovement = false
        if interrupt { target?.interrupt?() }
    }

    // Observe indirect touches without cancelling the system's clicks or pans.
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !padContact, let touch = touches.first else { return }
        blocksMovement = false
        guard acceptsInput() else { return }
        origin = touch.location(in: nil)
        guard pad != nil, target != nil else { return }
        feedback.offset = 0
        arc = TVRemoteArc(start: touch.location(in: nil))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard acceptsInput(), !padContact, let touch = touches.first else { return }
        if let origin, !rotation.turning {
            let p = touch.location(in: nil)
            card?.position = TVCardMotion.normalized(x: (p.x - origin.x) / 140, y: (p.y - origin.y) / 140)
        }
        guard arc != nil, target != nil else { return }
        let previous = rotation.steps
        arc?.append(touch.location(in: nil), to: &rotation)
        if rotation.turning { apply(from: previous) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish()
        state = .failed
    }
}

// Keep the owner stable across focused-item changes. A hidden tab or a previous
// destination must never detach the page that took over during navigation.
@MainActor
final class TVDialTarget: UIView {
    weak var controller: TVRemoteDial?
    var steps = 7
    var advance: (@MainActor (Int) -> Void)?
    var interrupt: (@MainActor () -> Void)?
}

private struct TVDialMarker: UIViewRepresentable {
    let controller: TVRemoteDial
    let active: Bool
    let steps: Int
    let interrupt: (@MainActor () -> Void)?
    let advance: @MainActor (Int) -> Void

    func makeUIView(context: Context) -> TVDialTarget {
        let target = TVDialTarget()
        target.controller = controller
        target.isUserInteractionEnabled = false
        return target
    }

    func updateUIView(_ view: TVDialTarget, context: Context) {
        view.steps = steps
        view.interrupt = active ? interrupt : nil
        view.advance = active ? advance : nil
        if active { controller.focus(view) }
        else { controller.resign(view) }
    }

    static func dismantleUIView(_ view: TVDialTarget, coordinator: ()) {
        view.controller?.resign(view)
        view.advance = nil
        view.interrupt = nil
    }
}

private struct TVDialControl: ViewModifier {
    @Environment(TVNavigation.self) private var nav
    @Environment(\.tvFocusPage) private var page
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let active: Bool
    let steps: Int
    let interrupt: (@MainActor () -> Void)?
    let advance: @MainActor (Int) -> Void

    func body(content: Content) -> some View {
        let enabled = active && page == nav.focusPage && phase == .active && !voiceOver
        content.background {
            TVDialMarker(controller: nav.remoteDial, active: enabled, steps: steps, interrupt: interrupt, advance: advance)
        }
    }
}

@MainActor @Observable
final class TVCardMotion {
    var position: CGPoint?

    nonisolated static func normalized(x: Double, y: Double) -> CGPoint? {
        let distance = hypot(x, y)
        guard distance.isFinite, distance > 0.05 else { return nil }
        return CGPoint(x: x / max(1, distance), y: y / max(1, distance))
    }
}

private struct TVCardTilt: ViewModifier {
    @Environment(TVNavigation.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase
    @Environment(\.tvFocusPage) private var page
    @State private var motion = TVCardMotion()
    let focused: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        let active = focused && phase == .active && !reduced && !voiceOver && page == nav.focusPage
        let point = active ? motion.position : nil
        let p = point ?? .zero
        content
            .overlay {
                if active {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(RadialGradient(colors: [.white.opacity(0.26), .clear],
                                                 center: UnitPoint(x: 0.5 + p.x * 0.48, y: 0.5 + p.y * 0.48),
                                                 startRadius: 0, endRadius: max(proxy.size.width, proxy.size.height) * 0.63))
                            .opacity(point == nil ? 0 : 1)
                    }.allowsHitTesting(false)
                }
            }
            .rotation3DEffect(.degrees(-p.y * 6), axis: (1, 0, 0), perspective: 0.32)
            .rotation3DEffect(.degrees(p.x * 6), axis: (0, 1, 0), perspective: 0.32)
            .animation(reduced ? nil : .easeOut(duration: point == nil ? 0.19 : 0.07), value: point)
            .onChange(of: active, initial: true) { _, enabled in
                nav.remoteDial.highlight(motion, active: enabled)
            }
            .onDisappear { nav.remoteDial.highlight(motion, active: false) }
    }
}

extension View {
    func tvDial(active: Bool, steps: Int, interrupt: (@MainActor () -> Void)? = nil,
                advance: @escaping @MainActor (Int) -> Void) -> some View {
        modifier(TVDialControl(active: active, steps: steps, interrupt: interrupt, advance: advance))
    }

    func tvCardTilt(focused: Bool, radius: CGFloat = 18) -> some View {
        modifier(TVCardTilt(focused: focused, radius: radius))
    }
}
