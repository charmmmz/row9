import { test } from 'node:test'
import assert from 'node:assert/strict'
import { festivalWheel, posterPosition } from '../src/festivalSlide.ts'

test('three consecutive posters stay visible even at the first and last film', () => {
  for (const count of [3, 4, 5, 6, 20]) {
    for (let focus = 0; focus < count; focus++) {
      const slots = Array.from({ length: count }, (_, i) => posterPosition(i, focus, count))
      const center = Math.max(1, Math.min(focus, count - 2))
      assert.deepEqual(slots.flatMap((slot, i) => slot.opacity ? [i] : []), [center - 1, center, center + 1])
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

test('wheel filters inertia but accepts reversal, a fresh swipe and discrete notches', () => {
  const wheel = festivalWheel()
  assert.deepEqual([5, 10, 15, 12, 6, 3].map((d, i) => wheel.step(d, i * 16, false)), [0, 0, 1, 0, 0, 0])
  assert.equal(wheel.step(-31, 100, false), -1)
  assert.equal(wheel.step(-30, 300, false), -1)
  wheel.reset()
  assert.equal(wheel.step(-80, 310, true), -1)
  assert.equal(wheel.step(-80, 410, true), -1)
})
