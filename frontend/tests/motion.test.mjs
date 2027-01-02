import assert from 'node:assert/strict'
import test from 'node:test'

test('live system and account motion preferences combine without overriding one another', async t => {
  const listeners = new Set()
  const media = {
    matches: true,
    addEventListener(type, fn) {
      assert.equal(type, 'change')
      listeners.add(fn)
    },
    set(matches) {
      this.matches = matches
      for (const fn of listeners) fn(this)
    },
  }
  globalThis.matchMedia = query => {
    assert.equal(query, '(prefers-reduced-motion: reduce)')
    return media
  }
  t.after(() => { delete globalThis.matchMedia })
  const { motionPreference, prefersReducedMotion, useReducedMotion } = await import('../src/motion.ts')
  const calendar = useReducedMotion()
  const carousel = useReducedMotion()
  assert.equal(listeners.size, 1)
  function expectReduced(value) {
    assert.equal(calendar.value, value)
    assert.equal(carousel.value, value)
    assert.equal(prefersReducedMotion(), value)
  }
  expectReduced(true)
  media.set(false)
  expectReduced(false)
  motionPreference.value = true
  media.set(true)
  media.set(false)
  expectReduced(true)
  media.set(true)
  motionPreference.value = false
  expectReduced(true)
  media.set(false)
  expectReduced(false)
})
