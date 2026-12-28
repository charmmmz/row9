import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate as flush } from 'node:timers/promises'
import { coverIdentity, prepareCover } from '../src/coverImages.ts'

test('a new episode, task or progress update can keep the same artwork', () => {
  const show = { id: 1, type: 'TV', tmdbid: '12', backdrop: 'still', episode: 'S01E01' }
  const key = coverIdentity(show)
  assert.equal(key, coverIdentity({ ...show, id: 2, revision: 5, episode: 'S01E02' }))
  for (const change of [{ type: 'MOV' }, { tmdbid: '22' }, { backdrop: 'alternate' }])
    assert.notEqual(key, coverIdentity({ ...show, ...change }))
  assert.notEqual(coverIdentity({ id: 1 }), coverIdentity({ id: 2 }))
})

function setup(t, saveData = false) {
  const requests = []
  const displayed = []
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const previous = globalThis.Image
  globalThis.Image = class {
    constructor() { requests.push(this) }
    decode() { return new Promise((ok, fail) => { this.ok = ok; this.fail = fail }) }
    removeAttribute() { this.cancelled = true }
  }
  t.after(() => {
    if (previous) globalThis.Image = previous
    else delete globalThis.Image
  })
  const stop = prepareCover('hd', 'preview', url => displayed.push(url), () => displayed.push('poster'), saveData)
  return { requests, displayed, stop }
}

test('a quick full-resolution hit never requests the preview', async t => {
  const { requests, displayed } = setup(t)
  assert.equal(requests[0].fetchPriority, 'high')
  requests[0].ok()
  await flush()
  t.mock.timers.tick(1000)
  assert.deepEqual(requests.map(r => r.src), ['hd'])
  assert.deepEqual(displayed, ['hd'])
})

test('a delayed still can upgrade in place but cannot downgrade', async t => {
  const { requests, displayed } = setup(t)
  t.mock.timers.tick(149)
  assert.equal(requests.length, 1)
  t.mock.timers.tick(1)
  assert.equal(requests[1].src, 'preview')
  requests[1].ok()
  await flush()
  requests[0].ok()
  await flush()
  assert.deepEqual(displayed, ['preview', 'hd'])
})

test('a late preview cannot overwrite the full image', async t => {
  const { requests, displayed } = setup(t)
  t.mock.timers.tick(200)
  requests[0].ok()
  await flush()
  requests[1].ok()
  await flush()
  assert.deepEqual(displayed, ['hd'])
})

test('leaving a selection drops both outstanding results', async t => {
  const { requests, displayed, stop } = setup(t)
  t.mock.timers.tick(200)
  stop()
  requests[1].ok()
  requests[0].ok()
  await flush()
  assert.deepEqual(displayed, [])
  assert.ok(requests.every(r => r.cancelled))
})

test('data saver waits for failure and falls back to the poster only if both renditions fail', async t => {
  const { requests, displayed } = setup(t, true)
  t.mock.timers.tick(2000)
  assert.equal(requests.length, 1)
  requests[0].fail()
  await flush()
  assert.deepEqual(displayed, [])
  requests[1].fail()
  await flush()
  assert.deepEqual(displayed, ['poster'])
})
