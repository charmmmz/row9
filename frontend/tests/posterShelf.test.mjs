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
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null } })
const { default: Shelf } = await server.ssrLoadModule('/src/PosterShelf.vue')
const { default: Discover } = await server.ssrLoadModule('/src/Discover.vue')

async function home(layout, { withPicks = true, all = false, list = '', custom = false, views = {} } = {}) {
  const opposite = layout === 'rows' ? 'cards' : 'rows'
  Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: {
    getItem(key) {
      if (key === 'row9:test:layout:top-picks') return layout
      if (key.startsWith('row9:test:layout:home.')) return views[key.split('.').at(-1)] ?? null
      if (key === 'row9:test:layout:recommendations') return null
      return opposite
    },
  } })
  const items = [1, 2, 3].map(id => ({ key: String(id), title: 'Film ' + id, local: true, genres: ['Drama'] }))
  const ids = ['continue', 'recent', 'trending']
  if (withPicks) ids.unshift('top_picks')
  if (all) ids.push('because_watched', 'high_rated')
  const queryClient = new QueryClient({ defaultOptions: { queries: { staleTime: Infinity } } })
  if (all) queryClient.setQueryData(['discover-settings'], { saved: items, removed: {}, revision: 'test' })
  queryClient.setQueryData(['discover'], { sections: ids.map(id => ({
    id, title: id, subtitle: 'Note ' + id,
    items: all ? items.map(item => ({ ...item, title: id + ' ' + item.title })) : items,
  })) })
  const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/discover', component: Discover }] })
  await router.push(custom ? '/discover?customize=1' : list ? '/discover?list=' + list : '/discover')
  return renderToString(createSSRApp(Discover).use(router).use(VueQueryPlugin, { queryClient }))
}

test('Today inherits the last shared layout until individual shelves are customized', async () => {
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
    assert.match(festival, /aria-label="海报选片，第 2 部，共 3 部"/)
    assert.equal(festival.match(/aria-label="第 \d+ 部，Film/g)?.length, 3)
    assert.doesNotMatch(festival, /type="range"|class="controls"|上一部|下一部|02\s*\/\s*03/)
    assert.doesNotMatch(cards, /收起片单|展开片单/)
    assert.doesNotMatch(cards, /class="film-collection"/)
  }
})

test('customizing a shelf changes only its home layout and hides the whole-page switch', async () => {
  const views = { top_picks: 'cards', continue: 'rows', festival: 'cards', trending: 'cards', saved: 'rows' }
  const html = await home('rows', { all: true, views })
  assert.doesNotMatch(html, /aria-label="浏览方式"|class="db-resume"/)
  assert.match(html, /class="showcase"/)
  assert.match(html, /aria-label="海报选片，第 2 部，共 3 部"/)
  assert.equal(html.match(/class="film-collection"/g)?.length, 5)
  assert.match(html, /href="\/discover\?customize=1"[^>]*aria-label="定制首页"[^>]*><svg.*?<\/svg><\/a>/)
  const noPicks = await home('rows', { all: true, views, withPicks: false })
  assert.doesNotMatch(noPicks, /aria-label="浏览方式"/)
  const full = await home('rows', { all: true, views, list: 'top_picks' })
  assert.match(full, /aria-label="浏览方式".*?aria-label="列表"[^>]*aria-pressed="true"/s)
})

test('home editor has a named pair of icons for each shelf and previews mixed layouts', async () => {
  const html = await home('cards', { all: true, custom: true, views: { recent: 'rows', festival: 'rows' } })
  assert.equal(html.match(/class="film-layout paired"/g)?.length, 8)
  assert.equal(html.match(/aria-label="上移/g)?.length, 7)
  assert.match(html, /aria-label="最近入库浏览方式".*?aria-label="列表"[^>]*aria-pressed="true"/s)
  assert.equal(html.match(/class="dc-list"/g)?.length, 2)
  assert.equal(html.match(/class="dc-grid"/g)?.length, 6)
})

test('Today still offers the shared switch when there are no top picks', async () => {
  const rows = await home('rows', { withPicks: false })
  assert.equal(rows.match(/aria-label="浏览方式"/g)?.length, 1)
  assert.doesNotMatch(rows, /class="picks"/)
  assert.equal(rows.match(/class="film-collection"/g)?.length, 4)
})

test('every home heading links to its own collection with a chevron in both layouts', async () => {
  for (const layout of ['rows', 'cards']) {
    const html = await home(layout, { all: true })
    const titles = [...html.matchAll(/<h2\b[^>]*>(.*?)<\/h2>/gs)].map(match => match[1])
    const ids = ['top_picks', 'continue', 'festival', 'recent', 'trending', 'because_watched', 'high_rated', 'saved']
    assert.equal(titles.length, ids.length)
    for (const [i, id] of ids.entries()) {
      assert.ok(titles[i].includes('href="/discover?list=' + id + '"'), id)
      assert.match(titles[i], /<a [^>]*aria-label="[^"]+，查看[^"]+".*lucide-chevron-right.*<\/a>/s)
    }
    assert.match(html, /href="\/discover\?tab=ranking&amp;source=week&amp;kind=MOV"[^>]*>完整榜单/)
    assert.doesNotMatch(html, /href="\/library"/)
  }
})

test('direct links to recommendation lists preserve the heading, context, order and selected layout', async () => {
  for (const list of ['recent', 'trending', 'because_watched', 'high_rated']) {
    for (const layout of ['rows', 'cards']) {
      const html = await home(layout, { all: true, list })
      assert.match(html, /返回发现/)
      assert.ok(html.includes('<h1>' + list + ' '))
      assert.ok(html.includes('Note ' + list))
      assert.deepEqual([...html.matchAll(/aria-label="0\d，(\w+ Film \d)，/g)].map(match => match[1]),
        [1, 2, 3].map(n => list + ' Film ' + n))
      assert.equal(html.includes('class="film-collection film-cards"'), layout === 'cards')
      assert.doesNotMatch(html, /aria-label="发现栏目"|class="picks"|暂无内容/)
    }
  }
})

async function shelf(id, film) {
  const items = [{ key: 'movie', title: 'Test', year: 2026, rating: { label: 'TMDB', display: '8.4' }, ...film }]
  const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/discover', component: Discover }] })
  await router.push('/discover')
  const html = await renderToString(createSSRApp(Shelf, { section: { id, title: id, items }, list: true }).use(router))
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

const films = Array.from({ length: 8 }, (_, i) => ({
  key: 'local:' + i, item_id: String(i), title: 'Film ' + i, type: 'MOV', local: true,
}))
const section = { id: 'recent', title: '最近入库', items: films }

async function renderSelection(component, props, select) {
  const scene = {
    ...component,
    setup(props, context) {
      const state = component.setup(props, context)
      select(state)
      return state
    },
  }
  const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/discover', component: Discover }] })
  await router.push('/discover')
  const queryClient = new QueryClient({ defaultOptions: { queries: { staleTime: Infinity } } })
  queryClient.setQueryData(['discover'], { sections: [section] })
  try {
    return await renderToString(createSSRApp(scene, props).use(router).use(VueQueryPlugin, { queryClient }))
  } finally {
    queryClient.clear()
  }
}

test('rapid shelf paging targets consecutive pages, reduced motion lands directly', async t => {
  const { appearance } = await server.ssrLoadModule('/src/appearance.ts')
  const { default: Spotlight } = await server.ssrLoadModule('/src/DiscoverSpotlight.vue')
  const initial = appearance.reduce
  t.after(() => { appearance.reduce = initial })
  for (const reduced of [false, true]) {
    appearance.reduce = reduced
    const calls = []
    const rail = {
      clientWidth: 200, scrollWidth: 800, scrollLeft: 0,
      children: films.map((_, i) => ({ getBoundingClientRect: () => ({ left: 100 * i, right: 100 * (i + 1) }) })),
      scrollTo(opts) { calls.push(opts); if (opts.behavior === 'instant') this.scrollLeft = opts.left },
    }
    await renderSelection(Shelf, { section, list: false }, state => {
      state.rail.value = rail
      state.turnPage(1)
      state.turnPage(1)
    })
    assert.deepEqual(calls, [
      { left: 200, behavior: reduced ? 'instant' : 'smooth' },
      { left: 400, behavior: 'instant' },
    ])
    await renderSelection(Spotlight, { items: films.slice(0, 4), index: 1, single: true, saved: () => false, busy: false }, state => {
      state.strip.value = rail
      state.align()
    })
    assert.deepEqual(calls.at(-1), { left: 200, behavior: reduced ? 'instant' : 'smooth' })
  }
})

test('the festival still changes selection and consumes the drag click without animated tracking', async t => {
  const { appearance } = await server.ssrLoadModule('/src/appearance.ts')
  const { default: Festival } = await server.ssrLoadModule('/src/FestivalShelf.vue')
  const initial = appearance.reduce
  t.after(() => { appearance.reduce = initial })
  for (const reduced of [false, true]) {
    appearance.reduce = reduced
    await renderSelection(Festival, { section, list: false, saved: () => false, busy: false }, state => {
      state.card.value = { querySelector: () => ({ offsetWidth: 100 }) }
      const target = { closest: () => null, setPointerCapture() {} }
      const start = state.index.value
      state.start({ pointerId: 2, button: 0, isPrimary: true, clientX: 80, clientY: 12, timeStamp: 0, target })
      state.move({ pointerId: 2, clientX: 44, clientY: 12 })
      assert.equal(state.dragPosition.value, reduced ? undefined : start + .5)
      state.finish({ pointerId: 2, type: 'pointerup', clientX: 44, timeStamp: 150 })
      assert.equal(state.index.value, start + 1)
      let blocked = false
      state.suppressDragClick({ detail: 1, preventDefault() { blocked = true }, stopPropagation() {} })
      assert.equal(blocked, true)
    })
  }
})

test('the first draw stays still; only explicit shuffles and reveals can animate', async t => {
  const { appearance } = await server.ssrLoadModule('/src/appearance.ts')
  const { default: Draw } = await server.ssrLoadModule('/src/TonightDraw.vue')
  const initial = appearance.reduce
  t.after(() => { appearance.reduce = initial })
  for (const reduced of [false, true]) {
    appearance.reduce = reduced
    const html = await renderSelection(Draw, {}, state => {
      assert.equal(state.effect.value, undefined)
      assert.equal(state.hand.value.length, 3)
      state.deal(state.hand.value)
      assert.equal(state.effect.value, reduced ? undefined : 'deal')
      state.reveal(1)
      assert.equal(state.effect.value, reduced ? undefined : 'turn')
      assert.equal(state.pick.value.key, state.hand.value[1].key)
    })
    assert.match(html, /class="[^"]*revealed[^"]*" inert aria-hidden="true"/)
    assert.equal(html.match(/<button class="[^"]*shown[^"]*"/g)?.length, 1)
    assert.match(html, /再抽一次/)
  }
})
