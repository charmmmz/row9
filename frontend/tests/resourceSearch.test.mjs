import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'
import { createSSRApp } from 'vue'
import { createServer } from 'vite'

const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, ws: false, watch: null },
  optimizeDeps: { noDiscovery: true },
})
after(() => server.close())
globalThis.document = { getElementById: () => ({ dataset: { session: '{"permissions":["资源搜索"]}' } }) }
const { searchTarget, useResourceSearch, updateSearchResult } = await server.ssrLoadModule('/src/resourceSearch.ts')
delete globalThis.document
Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { onLine: true } })

const series = { type: 'TV', tmdbid: 42, title: 'Series' }
function setup() {
  const queryClient = new QueryClient()
  const app = createSSRApp({}).use(VueQueryPlugin, { queryClient })
  queryClient.setQueryData(['search-tasks'], [])
  return { queryClient, other: () => app.runWithContext(useResourceSearch), ...app.runWithContext(useResourceSearch) }
}

test('library, command search and detail share only the same session and episode', async t => {
  const library = setup()
  const detail = library.other()
  const otherAccount = setup()
  const target = searchTarget(series, 3, 7)
  const pending = []
  t.mock.method(globalThis, 'fetch', () => new Promise(resolve => pending.push(resolve)))
  const start = library.find(target)
  assert.deepEqual(detail.state(target), { busy: true })
  assert.deepEqual(otherAccount.state(target), {})
  assert.deepEqual(detail.state(searchTarget(series, 3)), {})
  await detail.find(target)
  assert.equal(pending.length, 1)
  pending[0](Response.json({ search_id: 'same' }))
  await start
  const palette = library.other()
  assert.equal(palette.state(target).id, 'same')
  await palette.find(target)
  assert.equal(pending.length, 1)
  updateSearchResult(otherAccount.queryClient, 'same')
  assert.equal(detail.state(target).id, 'same')
  updateSearchResult(library.queryClient, 'same', 'again')
  updateSearchResult(library.queryClient, 'same')
  assert.equal(library.state(target).id, 'again')
  updateSearchResult(library.queryClient, 'again')
  assert.deepEqual(palette.state(target), {})
  const retry = palette.find(target)
  pending[1](Response.json({ msg: '提交失败' }, { status: 422 }))
  await retry
  assert.deepEqual(palette.state(target), { error: '提交失败' })
  assert.deepEqual(detail.state(target), {})
  const again = detail.find(target)
  pending[2](Response.json({ search_id: 'new' }))
  await again
  assert.equal(palette.state(target).id, 'new')
})

test('season and episode results remain on their own buttons when requests finish out of order', async (t) => {
  const { queryClient, state, find } = setup()
  const pending = []
  t.mock.method(globalThis, 'fetch', (path, options) => new Promise((resolve) => {
    assert.equal(path, '/api/web/searches')
    pending.push({ body: JSON.parse(options.body), respond: id => resolve(Response.json({ search_id: id })) })
  }))
  const season = searchTarget(series, 1)
  const first = searchTarget(series, 1, 1)
  const a = find(first)
  const b = find(season)
  await find(first)
  assert.equal(pending.length, 2)
  assert.equal(pending[0].body.episode, 1)
  assert.equal(pending[1].body.episode, undefined)
  pending[1].respond('season')
  await b
  assert.equal(state(first).busy, true)
  assert.equal(state(season).id, 'season')
  assert.equal(queryClient.getQueryState(['search-tasks']).isInvalidated, true)
  pending[0].respond('ep-1')
  await a
  assert.equal(state(first).id, 'ep-1')
  assert.equal(state(season).id, 'season')
  assert.deepEqual(state(searchTarget(series, 1, 2)), {})
  assert.deepEqual(state(searchTarget(series, 2, 1)), {})
  assert.deepEqual(state(searchTarget({ ...series, tmdbid: 43 }, 1, 1)), {})
})

test('failed or invalid submissions keep the original action available for retry', async (t) => {
  const { queryClient, state, find } = setup()
  const movie = searchTarget({ ...series, type: 'MOV' }, 1, 2)
  assert.deepEqual(movie, { type: 'MOV', id: '42', title: 'Series' })
  const responses = [
    Response.json({ msg: '提交失败' }, { status: 422 }),
    Response.json({ search_id: '../invalid' }),
    Response.json({ search_id: 'ok_1' }),
  ]
  t.mock.method(globalThis, 'fetch', async () => responses.shift())
  await find(movie)
  assert.deepEqual(state(movie), { error: '提交失败' })
  await find(movie)
  assert.match(state(movie).error, /重试/)
  assert.equal(queryClient.getQueryState(['search-tasks']).isInvalidated, false)
  await find(movie)
  assert.deepEqual(state(movie), { id: 'ok_1' })
})
