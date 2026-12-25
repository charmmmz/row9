import { test } from 'node:test'
import assert from 'node:assert/strict'
import { festivalWheel, posterPosition } from '../src/festivalSlide.ts'

test('three consecutive posters stay visible even at the first and last film', () => {
  for (const count of [3, 4, 5, 6, 20]) {
    for (let focus = 0; focus < count; focus++) {
      const slots = Array.from({ length: count }, (_, i) => posterPosition(i, focus, count))
      const center = Math.max(1, Math.min(focus, count - 2))
      assert.deepEqual(slots.flatMap((slot, i) => slot.opacity ? [i] : []), [center - 1, center, center + 1])
      assert.ok(slots[center - 1].x <= -.96)
      assert.ok(slots[center + 1].x >= .96)
      assert.equal(slots[focus].depth, 0)
      assert.equal(slots[focus].tilt, 0)
      if (focus === center) assert.equal(slots[focus].x, 0)
    }
  }
})

test('a drag blends the entering and leaving posters and follows the finger', () => {
  assert.equal(posterPosition(0, 1.5, 6).opacity, .5)
  assert.equal(posterPosition(3, 1.5, 6).opacity, .5)
  assert.equal(posterPosition(1, 1.5, 6).x, -.5)
  assert.equal(posterPosition(2, 1.5, 6).x, .5)
})

function samples() {
  const wheel = festivalWheel()
  return (delta, time, options) => wheel.step({ delta, time, mode: 0, horizontal: false, atEdge: false, ...options })
}

test('a 12px swipe advances once, with immediate reversal and a short pause between swipes', () => {
  const step = samples()
  assert.equal(step(8, 0), 0)
  assert.equal(step(4, 16), 1)
  assert.equal(step(4, 32), 0)
  assert.equal(step(-12, 48), -1)
  assert.equal(step(-12, 138), -1)
})

test('a trackpad flick and its momentum advance once, then a second flick can take over', () => {
  for (const horizontal of [true, false]) {
    const step = samples()
    const swipe = [2, 6, 12, 26, 50, 62, 80, 77, 54, 38, 28, 19, 7, 2]
    assert.deepEqual(swipe.map((d, i) => step(d, i * 10, { horizontal })).filter(Boolean), [1])
    assert.equal(step(15, 140, { horizontal }), 1)
  }
})

test('rapid mouse notches each advance once and scroll the page beyond the end', () => {
  for (const [mode, delta] of [[0, 100], [1, 32], [2, 200]]) {
    const step = samples()
    for (let i = 0; i < 4; i++) assert.equal(step(delta, i * 16, { mode }), 1)
    assert.equal(step(delta, 64, { mode, atEdge: true }), undefined)
  }
})

test('the last swipe absorbs only trailing momentum and releases the next scroll at either edge', () => {
  for (const dir of [-1, 1]) {
    const step = samples()
    assert.equal(step(12 * dir, 0), dir)
    assert.equal(step(6 * dir, 16, { atEdge: true }), 0)
    assert.equal(step(2 * dir, 32, { atEdge: true }), 0)
    assert.equal(step(12 * dir, 140, { atEdge: true }), undefined)
    assert.equal(step(-12 * dir, 150), -dir)
  }
})
