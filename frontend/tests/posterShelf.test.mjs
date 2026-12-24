import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import vue from '@vitejs/plugin-vue'
import { createServer } from 'vite'
import { createSSRApp } from 'vue'
import { renderToString } from 'vue/server-renderer'
import { createMemoryHistory, createRouter } from 'vue-router'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'

const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, ws: false, watch: null },
  optimizeDeps: { noDiscovery: true },
  plugins: [vue()],
})
after(() => server.close())
globalThis.document = { getElementById: () => ({ dataset: { session: '{"scope":"test","permissions":[]}' } }) }
await server.ssrLoadModule('/src/api.ts')
delete globalThis.document
globalThis.ResizeObserver = class {}
const { default: Shelf } = await server.ssrLoadModule('/src/PosterShelf.vue')
const { default: Discover } = await server.ssrLoadModule('/src/Discover.vue')

async function home(layout, withPicks = true) {
  const opposite = layout === 'rows' ? 'cards' : 'rows'
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: {
    getItem: key => key === 'row9:test:layout:top-picks' ? layout : opposite,
  } })
  const items = [1, 2, 3].map(id => ({ key: String(id), title: 'Film ' + id, local: true, genres: ['Drama'] }))
  const ids = ['continue', 'recent', 'trending']
  if (withPicks) ids.unshift('top_picks')
  const queryClient = new QueryClient({ defaultOptions: { queries: { staleTime: Infinity } } })
  queryClient.setQueryData(['discover'], { sections: ids.map(id => ({ id, title: id, items })) })
  const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/discover', component: Discover }] })
  await router.push('/discover')
  return renderToString(createSSRApp(Discover).use(router).use(VueQueryPlugin, { queryClient }))
}

test('Today uses one top picks preference for every shelf, ignoring old per-shelf choices', async () => {
  const rows = await home('rows')
  assert.equal(rows.match(/aria-label="浏览方式"/g)?.length, 1)
  assert.match(rows, /class="picks".*?aria-label="列表"[^>]*aria-pressed="true"/s)
  assert.equal(rows.match(/class="film-collection"/g)?.length, 4)
  assert.doesNotMatch(rows, /class="db-resume"|class="showcase"/)
  for (const preference of ['cards', null]) {
    const cards = await home(preference)
    assert.equal(cards.match(/aria-label="浏览方式"/g)?.length, 1)
    assert.match(cards, /class="db-resume"/)
    assert.match(cards, /class="showcase"/)
    const festival = cards.match(/<section[^>]*class="recents festival".*?<\/section>/s)?.[0]
    assert.match(festival, /aria-label="切换影片，第 2 部，共 3 部"/)
    assert.doesNotMatch(festival, /type="range"/)
    assert.doesNotMatch(cards, /收起片单|展开片单|list=festival/)
    assert.doesNotMatch(cards, /class="film-collection"/)
  }
})

test('Today still offers the shared switch when there are no top picks', async () => {
  const rows = await home('rows', false)
  assert.equal(rows.match(/aria-label="浏览方式"/g)?.length, 1)
  assert.doesNotMatch(rows, /class="picks"/)
  assert.equal(rows.match(/class="film-collection"/g)?.length, 4)
})

async function shelf(id, film) {
  const items = [{ key: 'movie', title: 'Test', year: 2026, rating: { label: 'TMDB', display: '8.4' }, ...film }]
  const html = await renderToString(createSSRApp(Shelf, { section: { id, title: id, items }, list: true }))
  const [list, posters] = html.split(/<div[^>]*class="rail"/)
  const compact = list.match(/class="pick-layout compact".*?<small\b[^>]*>([^<]*)<\/small>/s)?.[1]
  return { list, posters, compact }
}

test('weekly rows show progress once visually and keep the exact value for screen readers', async () => {
  for (const percent of [45, 9, 0.3]) {
    const { list, compact } = await shelf('trending', { local: true, progress_percent: percent })
    assert.equal(compact, '2026 · 8.4')
    assert.ok(list.includes('--watched:' + percent + '%'))
    assert.ok(list.match(/class="pick-trigger"[^>]*aria-label="([^"]+)"/)?.[1].includes('已看 ' + percent + '%'))
    assert.doesNotMatch(list, /class="film-progress"/)
  }
})

test('weekly rows retain unwatched library status and handle missing years and ratings', async () => {
  const owned = await shelf('trending', { local: true, progress_percent: 0 })
  assert.equal(owned.compact, '2026 · 已入库 · 8.4')
  assert.doesNotMatch(owned.list, /with-progress|已看/)
  assert.equal((await shelf('trending', {})).compact, '2026 · 8.4')
  assert.equal((await shelf('trending', { year: '' })).compact, '8.4')
  assert.equal((await shelf('trending', { rating: undefined })).compact, '2026')
})

test('poster cards and other shelves retain their own watch indicators', async () => {
  const film = { local: true, progress_percent: 45 }
  const { posters } = await shelf('trending', film)
  assert.match(posters, /2026 · 已看 45%/)
  const { list, compact } = await shelf('recent', film)
  assert.equal(compact, '2026 · 已看 45% · 8.4')
  assert.match(list, /class="film-progress"/)
})
