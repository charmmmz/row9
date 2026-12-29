import Foundation
import Testing
@testable import Row9TV

@MainActor
struct TVRemoteTests {
    @Test(arguments: [5, 7, 10, 12])
    func turnDoesNotLeakBetweenPages(_ divisions: Int) {
        let current = TVDialTarget()
        let covered = TVDialTarget()
        let dial = TVRemoteDial()
        let card = TVCardMotion()
        var steps = 0
        current.steps = divisions
        current.advance = { steps += $0 }
        covered.advance = { _ in Issue.record("inactive dial") }
        dial.focus(covered)
        dial.focus(current)
        dial.highlight(card, active: true)
        dial.resign(covered)
        for i in 0...72 {
            let angle = Double(i) * .pi / 36
            dial.sample(x: sin(angle), y: cos(angle))
        }
        #expect(steps == divisions)
        #expect(dial.blocksMovement)
        #expect(card.position == nil)
        dial.sample(x: 0, y: 0)
        #expect(dial.blocksMovement)
        dial.press()
        #expect(!dial.blocksMovement)
        dial.sample(x: 0.35, y: 0.1)
        #expect(card.position != nil)
        dial.sample(x: 0, y: 0)
        #expect(card.position == nil)
        dial.focus(nil)
        dial.highlight(card, active: false)
        #expect(!dial.isEnabled)
    }

    @Test func tiltReturnsToRestAndDoesNotRespondToHiddenCards() {
        #expect(TVCardMotion.normalized(x: 0, y: 0.01) == nil)
        #expect(TVCardMotion.normalized(x: .nan, y: 1) == nil)
        #expect(TVCardMotion.normalized(x: 3, y: 4) == CGPoint(x: 0.6, y: 0.8))
        let dial = TVRemoteDial()
        let left = TVCardMotion(), right = TVCardMotion()
        dial.highlight(left, active: true)
        dial.sample(x: 0.8, y: 0.2)
        #expect(left.position != nil)
        dial.highlight(right, active: true)
        dial.highlight(left, active: false)
        dial.sample(x: 0.5, y: 0.4)
        #expect(left.position == nil && right.position != nil)
        dial.acceptsInput = { false }
        dial.sample(x: 0.4, y: 0.2)
        #expect(right.position == nil)
        dial.highlight(right, active: false)
    }
}
