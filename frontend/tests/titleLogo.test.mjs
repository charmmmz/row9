import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate as flush } from 'node:timers/promises'
import { effectScope, ref } from 'vue'
import { createLogoCache, logoKey, preloadLogos, useTaskLogo, useTitleLogo } from '../src/titleLogo.ts'

const local = '/mediaserver/image?item_id=copy&image_type=Logo&tag=one'
const online = '/tmdb/logo?kind=MOV&id=550&original=en&lang=zh'
const film = 'scope:MOV:550:copy'
const ready = { local, online, pending: false }
const preload = async src => ({ src })

test('activity and transfer covers share the selected logo while keeping restricted accounts separate', async t => {
  const item = { type: 'MOV', tmdbid: 550 }
  const requests = []
  const store = createLogoCache(preload)
  const scope = effectScope()
  t.after(() => scope.stop())
  async function lookup(path) {
    requests.push(path)
    return path.includes('/library') ? { metadata: { logo: local } } : { logo: online }
  }
  const open = (library, film = item) => scope.run(() => useTaskLogo(film, 'viewer', library, lookup, store))
  for (const tmdbid of [undefined, 'DB:550', '0', '1/2']) assert.equal(open(true, { ...item, tmdbid }).value, null)
  const first = open(true)
  await flush()
  assert.equal(first.value.src, local)
  assert.equal(open(true).value, first.value)
  assert.deepEqual(requests, ['films/MOV/550/library?metadata=1&fields=logo'])
  const restricted = open(false)
  await flush()
  assert.equal(restricted.value.src, online)
  assert.deepEqual(requests.slice(1), ['films/MOV/550/info?fields=logo'])
})

test('task headings fall back on broken library art and reject the wrong online work', async t => {
  const scope = effectScope()
  t.after(() => scope.stop())
  const calls = []
  const store = createLogoCache(async url => { calls.push(url); return url === local ? null : preload(url) })
  const lookup = async () => ({ metadata: { logo: local }, logo: online })
  const open = type => scope.run(() => useTaskLogo({ type, tmdbid: 550 }, 'viewer', true, lookup, store))
  const movie = open('MOV')
  await flush()
  assert.equal(movie.value.src, online)
  const series = open('TV')
  await flush()
  assert.equal(series.value, null)
  assert.deepEqual(calls, [local, online, local])
})

test('leaving a task while waiting for its library metadata cancels fallback and artwork', async () => {
  const scope = effectScope()
  const store = createLogoCache(assert.fail)
  let signal
  const lookup = async (path, current) => {
    assert.equal(path, 'films/MOV/550/library?metadata=1&fields=logo')
    signal = current
    return { metadata: { logo: local } }
  }
  scope.run(() => useTaskLogo({ type: 'MOV', tmdbid: 550 }, 'viewer', true, lookup, store))
  scope.stop()
  await flush()
  assert.equal(signal.aborted, true)
})

test('recommended titles open with a decoded logo before any detail metadata', async t => {
  const item = { type: 'MOV', tmdbid: 550, item_id: 'copy' }
  const key = logoKey(item, 'viewer', true)
  const calls = []
  const store = createLogoCache(async (url, background) => {
    calls.push([url, background])
    return { src: url }
  })
  const lookup = async items => {
    assert.deepEqual(items, [['MOV', '550', 'copy']])
    return [local]
  }
  const signal = new AbortController().signal
  await preloadLogos([item, item], 'viewer', true, lookup, signal, store)
  const view = open(t, store, { pending: true }, key)
  assert.equal(view.logo.value.src, local)
  view.sources.value = ready
  await flush()
  await preloadLogos([item], 'viewer', true, assert.fail, signal, store)
  assert.deepEqual(calls, [[local, true]])
  assert.equal(store.read(logoKey(item, 'viewer', false)), undefined)
  assert.equal(store.read(logoKey(item, 'other', true)), undefined)
  assert.equal(store.read(logoKey({ ...item, item_id: 'another' }, 'viewer', true)), undefined)
})

test('unsafe, unmatched or missing offers never issue image requests', async () => {
  const item = { tmdbid: 550, item_id: 'copy' }
  const signal = new AbortController().signal
  let calls = 0
  const store = createLogoCache(async () => { calls++; return null })
  for (const path of [null, 'https://other.invalid', local.replace('copy', 'other'), online.replace('MOV', 'TV')])
    await preloadLogos([item], 'viewer', true, async () => [path], signal, store)
  await preloadLogos([item], 'viewer', false, async () => [local], signal, store)
  await preloadLogos([item], 'viewer', false, async () => [online], AbortSignal.abort(), store)
  assert.equal(calls, 0)
})

test('the first page has a bounded queue and a detail opened mid-preload can use that image', async t => {
  const films = Array.from({ length: 25 }, (_, i) => ({ tmdbid: 550 + i }))
  let active = 0, peak = 0, count = 0
  const store = createLogoCache(async url => {
    count++
    peak = Math.max(peak, ++active)
    await flush()
    active--
    return { src: url }
  })
  const job = preloadLogos(films, 'scope', false, async items =>
    items.map(([, id]) => online.replace('550', id)), new AbortController().signal, store)
  await Promise.resolve()
  const view = open(t, store, { pending: true }, logoKey(films[0], 'scope', false))
  await job
  assert.equal(view.logo.value.src, online)
  assert.equal(count, 16)
  assert.equal(peak, 2)
})

function open(t, store, initial = ready, key = film) {
  const scope = effectScope()
  t.after(() => scope.stop())
  const sources = ref(initial)
  const logo = scope.run(() => useTitleLogo(key, () => sources.value, store))
  return { sources, logo, close: () => scope.stop() }
}

test('a cold logo reserves the title, then uses one tagged image without touching TMDB', async t => {
  const requests = []
  const store = createLogoCache(async src => { requests.push(src); return preload(src) })
  const { logo, sources } = open(t, store, { pending: true })
  assert.equal(logo.value, undefined)
  sources.value = { local, pending: true }
  await flush()
  assert.equal(logo.value.src, local)
  sources.value = ready
  await flush()
  const revisit = open(t, store, { pending: true })
  assert.equal(revisit.logo.value, logo.value)
  assert.deepEqual(requests, [local])
  assert.equal(open(t, store, { pending: true }, 'another:TV:550:other').logo.value, undefined)
})

test('a missing logo or an exhausted fallback displays text immediately', async t => {
  const requests = []
  const store = createLogoCache(async url => { requests.push(url); return null })
  assert.equal(open(t, store, { pending: false }).logo.value, null)
  const { logo } = open(t, store)
  await flush()
  assert.equal(logo.value, null)
  assert.deepEqual(requests, [local, online])
})

test('fallback can arrive after a failed library logo while the catalog is still loading', async t => {
  const store = createLogoCache(async url => url === local ? Promise.reject(new Error()) : preload(url))
  const { logo, sources } = open(t, store, { local, pending: true })
  await flush()
  assert.equal(logo.value, undefined)
  sources.value = ready
  await flush()
  assert.equal(logo.value.src, online)
})

test('a logo arriving after 450 ms still displays on the first open', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  let elapsed = 0
  t.mock.method(performance, 'now', () => elapsed)
  const view = open(t, createLogoCache(preload), { pending: true })
  elapsed = 450
  t.mock.timers.tick(elapsed)
  view.sources.value = ready
  await flush()
  assert.equal(view.logo.value.src, local)
  t.mock.timers.tick(350)
  assert.equal(view.logo.value.src, local)
})

test('one 800 ms deadline includes metadata, and a late logo only appears on next open', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const store = createLogoCache(preload)
  const view = open(t, store, { pending: true })
  t.mock.timers.tick(799)
  assert.equal(view.logo.value, undefined)
  t.mock.timers.tick(1)
  assert.equal(view.logo.value, null)
  view.sources.value = ready
  await flush()
  assert.equal(view.logo.value, null)
  assert.equal(open(t, store).logo.value.src, local)
})

test('parallel openings share one slow load, and a newer revision wins the next visit', async t => {
  let complete
  let calls = 0
  const store = createLogoCache(async url => {
    calls++
    if (url === local) await new Promise(resolve => { complete = resolve })
    return preload(url)
  })
  const first = open(t, store)
  const second = open(t, store)
  await flush()
  assert.equal(calls, 1)
  first.close()
  const updated = { local: local + '2', pending: false }
  second.sources.value = updated
  await flush()
  complete()
  await flush()
  assert.equal(second.logo.value.src, updated.local)
  assert.equal(open(t, store, updated).logo.value.src, updated.local)
})
