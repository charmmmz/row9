import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { setImmediate as tick } from 'node:timers/promises'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
import { createSSRApp, h, nextTick, createRenderer } from 'vue'
import { renderToString } from 'vue/server-renderer'
import { createMemoryHistory, createRouter } from 'vue-router'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'

const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, ws: false, watch: null },
  optimizeDeps: { noDiscovery: true },
  plugins: [vue({ template: { compilerOptions: { isCustomElement: tag => tag === 'resource-titles' } } })],
})
after(() => server.close())
const permissions = ['探索', '资源搜索', '我的媒体库']
const session = JSON.stringify({ permissions, scope: 'demo', source: 'tmdb', charts: [
  { id: 'week', title: '本周', provider: 'TMDB', kinds: ['all', 'MOV', 'TV'] },
] })
globalThis.document = { getElementById: () => ({ dataset: { session } }), querySelector: () => null }
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null } })
const { provideQueue } = await server.ssrLoadModule('/src/queue.ts')
const { provideFilmFeed } = await server.ssrLoadModule('/src/filmDetail.ts')
globalThis.matchMedia = () => ({ matches: true, addEventListener() {}, removeEventListener() {} })
globalThis.window = { matchMedia, history: {}, setTimeout: () => 0 }

async function setup(name, path, snapshots) {
  const { default: component } = await server.ssrLoadModule('/src/' + name + '.vue')
  const queryClient = new QueryClient({
    defaultOptions: { queries: { enabled: false, retry: false, refetchOnMount: false, retryOnMount: false } },
  })
  for (const [queryKey, data, message, fetching, next] of snapshots) {
    const query = queryClient.getQueryCache().build(queryClient, { queryKey })
    query.setState({
      data,
      error: message ? new Error(message) : null,
      status: message ? 'error' : data ? 'success' : 'pending',
      fetchStatus: fetching ? 'fetching' : 'idle',
      fetchMeta: next ? { fetchMore: { direction: 'forward' } } : null,
    })
  }
  const router = createRouter({ history: createMemoryHistory(), routes: [
    { path: '/resources/:id', component: {} }, { path: '/:path(.*)', component: {} },
  ] })
  await router.push(path)
  return { component, router, queryClient }
}

async function page(name, path, snapshots, seed = () => {}) {
  const { component, router, queryClient } = await setup(name, path, snapshots)
  const view = {
    ...component,
    setup(props, context) {
      const state = component.setup(props, context)
      seed(state)
      return state
    },
  }
  const app = createSSRApp({ setup() { provideQueue(); provideFilmFeed(); return () => h(view) } })
  try {
    return await renderToString(app.use(router).use(VueQueryPlugin, { queryClient }))
  } finally {
    queryClient.clear()
  }
}

const movie = { type: 'MOV', key: 'MOV:1', tmdbid: '1', title: '春季旧影' }
test('returning to a library search restores the page, order and cached hits without another debounce', async () => {
  const items = Array.from({ length: 31 }, (_, i) => ({ ...movie, key: 'MOV:' + i, title: '春季' + (31 - i) }))
  const html = await page('Library', '/library', [
    [['library-view'], { query: '春季', show: false, searchSort: 2, sort: 1, page: 2, key: 'MOV:0' }],
    [['library', 'shelf'], { items }], [['library', 'matches', '春季'], { keys: items.map(item => item.key) }],
  ], state => {
    assert.equal(state.activeSort.value, 2)
    assert.equal(state.ui.sort, 1)
    assert.equal(state.ui.page, 2)
    assert.equal(state.selected.value.key, 'MOV:0')
  })
  assert.match(html, /春季31/)
  assert.doesNotMatch(html, /正在加载片库|lib-skeleton/)
  const reduced = await page('Library', '/library', [
    [['library-view'], { show: false, page: 2 }], [['library', 'shelf'], { items: items.slice(0, 1) }],
  ])
  assert.match(reduced, /春季31/)
  assert.doesNotMatch(reduced, /没有符合条件/)
})

test('returning to a ranking restores only the selected item on the corresponding page', async () => {
  const items = [movie, { ...movie, key: 'MOV:2', title: '消失的雨季' }]
  const render = n => page('DiscoverBrowse', '/discover?tab=ranking&source=week&page=' + n, [
    [['discover-browse-selection', 'source=week&kind=all&page=1', undefined], 'MOV:2'],
    [['discover-browse', 'source=week&kind=all&page=' + n], { items }],
  ])
  assert.match(await render(1), /aria-expanded="true"[^>]+data-collection-key="MOV:2"/)
  assert.doesNotMatch(await render(2), /aria-expanded="true"/)
})
test('library keeps cached tiles and offers one retry in the existing toolbar', async () => {
  const shelf = { items: [{ ...movie, choices: [{ resolution: '1080p' }] }] }
  const render = (data, error, fetching) => page('Library', '/library', [
    [['library-view'], { show: false }], [['library', 'shelf'], data, error, fetching],
  ])
  const refresh = await render(shelf, null, true)
  assert.match(refresh, /春季旧影/)
  assert.doesNotMatch(refresh, /lib-skeleton|暂无同步条目|正在加载片库/)
  const stale = await render(shelf, '更新失败')
  assert.match(stale, /lib-update.*更新失败，重试.*春季旧影/s)
  assert.equal(stale.match(/重试/g)?.length, 1)
  assert.doesNotMatch(stale, /片库已同步|class="notice"/)
  assert.doesNotMatch(stale, /lib-skeleton|lib-empty/)
  assert.doesNotMatch(await render(undefined, '读取失败'), /lib-empty|暂无同步条目/)
})

test('film pagination errors only replace the footer, and editing never shows a stale result', async () => {
  const data = { pages: [{ items: [movie], more: true, unavailable: [] }], pageParams: [1] }
  const render = (message, fetching, next, seed) => page('FilmSearch', '/search?q=春季&source=tmdb',
    [[['films', 'tmdb', '春季'], data, message, fetching, next]], seed)
  const failed = await render('第二页失败', false, true)
  assert.match(failed, /春季旧影.*第二页失败.*重试/s)
  assert.doesNotMatch(failed, /显示更多|没有找到|刷新|正在加载更多/)
  const retry = await render('第二页失败', true, true)
  assert.match(retry, /春季旧影.*正在加载更多…/s)
  assert.doesNotMatch(retry, /第二页失败|正在搜索影片|没有找到/)
  const editing = await render('第二页失败', false, true, state => { state.text.value = '秋天' })
  assert.match(editing, /正在搜索影片…/)
  assert.doesNotMatch(editing, /春季旧影|第二页失败|显示更多|没有找到/)
  assert.match(await render('更新失败', false, false), /春季旧影.*更新失败.*刷新/s)
})

test('failed ownership checks do not report an empty library filter', async () => {
  const data = { pages: [{ items: [movie], more: false, unavailable: ['我的媒体库'] }], pageParams: [1] }
  const html = await page('FilmSearch', '/search?q=春季&source=tmdb&status=owned',
    [[['films', 'tmdb', '春季'], data]])
  assert.match(html, /我的媒体库暂时不可用.*重试/s)
  assert.doesNotMatch(html, /没有符合筛选条件|没有找到匹配/)
})

test('an unavailable home page gives a single retry, not two errors and an empty prompt', async () => {
  const html = await page('Discover', '/discover', [
    [['discover'], undefined, '首页暂不可用'], [['discover-settings'], undefined, '首页暂不可用'],
  ])
  assert.equal(html.match(/首页暂不可用/g)?.length, 1)
  assert.match(html, /首页暂不可用.*刷新/s)
  assert.doesNotMatch(html, /未能读取首页设置|暂无推荐/)
})

const preferences = [['discover-settings'], { revision: 'same', saved: [], removed: {} }]
test('continued viewing never reports an empty playback list while episodes are pending or failed', async () => {
  const entry = { ...movie, item_id: 'a', entry_id: 'a', mode: 'local' }
  const render = (msg, pending) => page('Discover', '/discover?list=continue', [
    preferences,
    [['discover'], { personalized: true, sections: [] }],
    [['watch-later', 'demo'], { enabled: true, available: true, revision: 'same', mode: 'local', items: [entry] }],
    [['discover-episodes', 'same'], undefined, msg, pending],
  ])
  const failed = await render('续播读取失败', false)
  assert.match(failed, /春季旧影.*续播读取失败.*刷新/s)
  assert.doesNotMatch(failed, /暂无播放记录|正在加载继续观看/)
  const pending = await render(undefined, true)
  assert.match(pending, /春季旧影.*正在加载继续观看…/s)
  assert.doesNotMatch(pending, /暂无播放记录|续播读取失败/)
})

test('an unavailable linked queue has a single retry and no empty-state verdict', async () => {
  const html = await page('Discover', '/discover?list=watch-later', [
    preferences, [['watch-later', 'demo'], { enabled: true, available: false, revision: 'same', mode: 'plugin', items: [] }],
  ])
  assert.match(html, /跨端待播暂不可用.*刷新/s)
  assert.doesNotMatch(html, /暂无待播/)
})

test('resource results and history survive refresh errors, waiting and empty states never overlap', async () => {
  const item = {
    id: 1, tmdbid: '1', kind: 'MOV', media: '春季', torrent_name: 'Spring.2160p',
    specs: { res: '2160p' }, audio_tags: [], site: 'One', episode: '', seeders: 12, size: '10 GB',
  }
  const list = await page('ResourceList', '/resources/demo', [
    [['resources', 'demo'], { items: [item] }, '读取搜索结果失败'],
  ])
  assert.match(list, /按发布名查找.*Spring.*读取搜索结果失败.*刷新/s)
  assert.doesNotMatch(list, /暂无搜索结果|正在检索站点/)
  const record = { search_id: 'demo', title: '春季历史', site_count: 1, torrent_count: 1 }
  const history = await page('ResourceHistory', '/resources', [
    [['searches', 1], { page: 1, pages: 1, items: [record] }, '历史读取失败'],
    [['search-tasks'], [], '同一服务不可用'],
  ])
  assert.match(history, /春季历史.*历史读取失败.*刷新/s)
  assert.doesNotMatch(history, /暂无搜索记录|无法更新搜索进度/)
  const pending = await page('ResourceHistory', '/resources', [
    [['searches', 1], { page: 1, pages: 1, items: [] }], [['search-tasks'], undefined, null, true],
  ])
  assert.match(pending, /正在加载搜索记录…/)
  assert.doesNotMatch(pending, /暂无搜索记录/)
})

test('quick search shows one error and retries only failed sources while ignoring late responses', async t => {
  const { component, router, queryClient } = await setup('Palette', '/library', [])
  const timers = [], requests = []
  t.mock.method(window, 'setTimeout', fn => timers.push(fn))
  t.mock.method(globalThis, 'fetch', (url, { signal }) => new Promise(resolve => {
    const params = new URL(url, 'https://local.test').searchParams
    requests.push({
      scope: params.get('scope'), signal,
      resolve: (data, status = 200) => resolve(Response.json(data, { status })),
    })
  }))
  const { createApp } = createRenderer({ createComment: () => ({}), insert() {}, remove() {} })
  let state
  const view = { setup(props, context) { state = component.setup(props, context); return () => null } }
  const app = createApp({ setup() { provideQueue(); return () => h(view) } })
  app.provide(Symbol.for('v-scx'), {})
  app.use(router).use(VueQueryPlugin, { queryClient }).mount({})
  t.after(() => { app.unmount(); queryClient.clear() })
  const start = async () => {
    await nextTick()
    timers.splice(0).forEach(fn => fn())
    return requests.splice(0)
  }
  state.value.value = '春季'
  const [local, first] = await start()
  assert.equal(local.scope, 'library')
  local.resolve({ total: 1, items: [movie] })
  await tick()
  assert.equal(state.pending.value, true)
  assert.equal(state.library.value.items[0].title, movie.title)
  state.source.value = 'douban'
  const switched = await start()
  assert.deepEqual(switched.map(r => r.scope), ['online'])
  assert.equal(first.signal.aborted, true)
  first.resolve({ items: [{ ...movie, title: '过期结果' }] })
  switched[0].resolve({ msg: '连接失败' }, 500)
  await tick()
  assert.equal(state.searchError.value, '豆瓣 · 连接失败')
  assert.equal(state.results.value.length, 0)
  state.retrySearch()
  const retry = await start()
  assert.deepEqual(retry.map(r => r.scope), ['online'])
  assert.equal(state.library.value.items[0].title, movie.title)
  retry[0].resolve({ items: [] })
  await tick()
  assert.equal(state.searchError.value, '')
  state.value.value = '秋天'
  const both = await start()
  assert.equal(both.length, 2)
  both.forEach(r => r.resolve({ msg: '连接失败' }, 500))
  await tick()
  assert.equal(state.searchError.value, '连接失败')
  assert.equal(state.pending.value, false)
})
