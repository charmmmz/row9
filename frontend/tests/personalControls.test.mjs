import assert from 'node:assert/strict'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
import { createRenderer, createSSRApp, h, nextTick } from 'vue'
import { renderToString } from 'vue/server-renderer'
import { createMemoryHistory, createRouter } from 'vue-router'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'

// Page and shortcut permissions are resolved once at module load, as in a new browser session.
async function workspace(t, permissions) {
  const server = await createServer({
    root: fileURLToPath(new URL('..', import.meta.url)),
    configFile: false,
    server: { middlewareMode: true, hmr: false, ws: false, watch: null },
    optimizeDeps: { noDiscovery: true },
    plugins: [vue()],
  })
  const queryClient = new QueryClient({ defaultOptions: { queries: { staleTime: Infinity } } })
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/:path(.*)', component: {} }],
  })
  t.after(async () => {
    queryClient.clear()
    await server.close()
    delete globalThis.window
    delete globalThis.sessionStorage
  })
  const session = JSON.stringify({ permissions, scope: 'demo', username: 'Viewer', charts: [] })
  globalThis.document = { getElementById: () => ({ dataset: { session } }) }
  await server.ssrLoadModule('/src/api.ts')
  delete globalThis.document
  globalThis.sessionStorage = { getItem: () => JSON.stringify(['/files', '/upgrade', '/settings']) }
  await router.push('/settings')
  return {
    load: path => server.ssrLoadModule('/src/' + path),
    render: (app, context) => renderToString(createSSRApp(app).use(router).use(VueQueryPlugin, { queryClient }), context),
    router,
    queryClient,
  }
}

test('one-time queue choices stay separate from preferences, episodes and existing entries', async t => {
  const { load, render, queryClient } = await workspace(t, ['探索', '我的媒体库'])
  const { default: Dialog } = await load('WatchLaterDialog.vue')
  const film = { title: '春日环线', type: 'TV', item_id: 'series', local: true, media_server: 'jellyfin' }
  const state = { mode: 'local', enabled: true, available: true, revision: 'owner', items: [] }
  async function show(start, changes = {}, entry) {
    queryClient.setQueryData(['watch-later', 'demo'], { ...state, ...changes })
    const context = {}
    await render({ render: () => h(Dialog, { start, film, entry, revision: state.revision }) }, context)
    return context.teleports.body
  }
  const choices = await show('once')
  assert.match(choices, /Jellyfin「继续观看」 · 单集/)
  assert.match(choices, /仅在 Row 9 · 整剧/)
  assert.doesNotMatch(choices, /更改默认|保存|radio|加入待播|待播单集/)
  const offline = await show('once', { available: false })
  assert.match(offline, /<button[^>]+disabled[^>]*>.*?Jellyfin「继续观看」 · 单集/s)
  const episode = { season: 0, episode: 1, item_id: 'special', title: '春' }
  const key = ['watch-episodes', 'demo', 'owner', film.item_id]
  queryClient.setQueryDefaults(key, { refetchOnMount: false })
  queryClient.setQueryData(key, { items: [
    episode, { ...episode, item_id: 'done', episode: 2, played: true },
    { ...episode, item_id: 'started', episode: 3, in_progress: true },
  ] })
  const oneSeason = await show('episode')
  assert.match(oneSeason, /特别篇/)
  assert.doesNotMatch(oneSeason, /<select|<footer/)
  assert.match(oneSeason, /第 1 集/)
  assert.equal(oneSeason.match(/<button[^>]+disabled/g)?.length, 2)
  assert.match(oneSeason, /已看完.*已在续播/s)
  const inQueue = await show('episode', { items: [
    { ...film, mode: 'plugin', series_id: film.item_id, item_id: 'special', entry_id: 'queued' },
  ] })
  assert.match(inQueue, /已加入/)
  assert.equal(inQueue.match(/<button[^>]+disabled/g)?.length, 3)
  queryClient.setQueryData(key, { items: [episode, { ...episode, season: 1, item_id: 'first' }] })
  assert.match(await show('episode'), /aria-label="待播季"/)
  const local = { ...film, mode: 'local', entry_id: 'a' }
  const existing = await show('manage', { items: [local] })
  assert.match(existing, /移出待播/)
  assert.match(existing, /转入跨端待播/)
  assert.doesNotMatch(existing, /更改默认/)
  const transfer = await show('move', { items: [local] }, local)
  assert.match(transfer, /<select[^>]*aria-label="待播单集"/)
  assert.match(transfer, /确认转入/)
  const stale = await show('move', { items: [{ ...local, entry_id: 'b' }] }, local)
  assert.doesNotMatch(stale, /确认转入|待播单集/)
})

test('personal lists link directly to details while browsable collections keep the preview', async t => {
  const { load, render } = await workspace(t, ['探索', '我的媒体库'])
  const { default: Collection } = await load('FilmCollection.vue')
  const items = [{ title: '春日环线', key: 'test', type: 'MOV' }]
  const list = direct => render({ render: () => h(Collection, { list: true, items, direct }) })
  const personal = await list(true)
  assert.match(personal, /查看详情/)
  assert.doesNotMatch(personal, /aria-expanded|展开影片/)
  const browsing = await list(false)
  assert.match(browsing, /展开影片/)
  assert.match(browsing, /aria-expanded="false"/)
})

test('queue actions distinguish a local series from its Jellyfin episodes and respect availability', async t => {
  const { load, render, router, queryClient } = await workspace(t, ['探索', '我的媒体库'])
  const { default: Discover } = await load('Discover.vue')
  await router.push('/discover?list=watch-later')
  const local = { title: '山海之间', type: 'TV', item_id: 'series', entry_id: 'local', mode: 'local' }
  const plugin = { ...local, mode: 'plugin', series_id: 'series', season: 1 }
  const items = [
    local,
    { ...plugin, item_id: 'one', entry_id: 'first', episode: 1 },
    { ...plugin, item_id: 'two', entry_id: 'second', episode: 2 },
  ]
  queryClient.setQueryData(['discover-settings'], { revision: 'owner', saved: [], removed: {} })
  async function list(available, revision = 'owner') {
    queryClient.setQueryData(['watch-later', 'demo'], { enabled: true, revision, available, items, mode: 'plugin' })
    return render(Discover)
  }
  const online = await list(true)
  assert.equal(online.match(/转入跨端待播 · 山海之间/g)?.length, 1)
  assert.match(online, /移出待播 · 山海之间 · Row 9/)
  assert.match(online, /移出待播 · 山海之间 · S01E01 · Jellyfin/)
  assert.match(online, /移出待播 · 山海之间 · S01E02 · Jellyfin/)
  assert.doesNotMatch(online, /管理待播|<dialog/)
  const offline = await list(false)
  assert.doesNotMatch(offline, /转入跨端待播/)
  assert.equal(offline.match(/<button[^>]+disabled[^>]+移出待播/g)?.length, 2)
  assert.doesNotMatch(await list(true, 'different'), /移出待播|转入跨端待播/)
})

test('download filters and sort controls only appear for meaningful choices', async t => {
  const { load, render, router, queryClient } = await workspace(t, ['下载管理'])
  await router.push('/downloads')
  const { provideQueue } = await load('queue.ts')
  const { default: Downloads } = await load('ActivityTools.vue')
  const job = { client: 'qb', id: 'one', identity: 'first', name: '春日环线', progress: 20, size: 10, state: 'Downloading' }
  const other = { ...job, id: 'two', identity: 'second', name: '远山', progress: 60 }
  function list(items) {
    queryClient.setQueryData(['manager', ''], { items, client: 'qb', clients: [{ id: 'qb' }] })
    return render({ setup() { provideQueue(); return () => h(Downloads, { extraIssues: 0 }) } })
  }
  const single = await list([job])
  assert.doesNotMatch(single, /筛选状态|任务排序|dq-ring|我的动态/)
  assert.match(single, /暂停下载 · 春日环线/)
  const same = await list([job, other])
  assert.match(same, /任务排序/)
  assert.doesNotMatch(same, /筛选状态/)
  assert.match(same, /40%/)
  const mixed = await list([job, { ...other, state: 'Error', issue: true }])
  assert.match(mixed, /筛选状态/)
  assert.equal(mixed.match(/lucide-circle-alert/g)?.length, 1)
})

test('search-only users can change playback devices under viewing at both widths', async t => {
  const { load, render, router, queryClient } = await workspace(t, ['资源搜索'])
  const { default: Profile } = await load('Profile.vue')
  queryClient.setQueryData(['resource-preferences'], { weight: 15, profile: { device: 'Apple TV', player: 'Infuse' } })
  for (const matches of [false, true]) {
    globalThis.window = {
      location: { origin: 'https://example.org' },
      matchMedia: () => ({ matches, addEventListener() {}, removeEventListener() {} }),
    }
    await router.push('/settings?section=viewing')
    const viewing = await render(Profile)
    assert.match(viewing, /观看与推荐.*播放设备.*Apple TV · Infuse/s)
    assert.doesNotMatch(viewing, /默认待播方式/)
    await router.push('/settings?section=downloads')
    const downloads = await render(Profile)
    assert.doesNotMatch(downloads, /播放设备/)
    assert.match(downloads, /做种权重/)
  }
})

for (const permissions of [['资源搜索'], ['资源搜索', '我的媒体库', '下载管理', '媒体整理']]) {
  test('command destinations respect recent pages and ' + permissions.join(' / '), async t => {
    const { load, render } = await workspace(t, permissions)
    const { default: Palette } = await load('Palette.vue')
    const { provideQueue } = await load('queue.ts')
    const context = { title: 'Spring', type: 'MOV', tmdbid: '3', key: 'MOV:3', local: true }
    const html = await render({
      setup() {
        provideQueue()
        return () => h(Palette, { context })
      },
    })
    const labels = [...html.matchAll(/<strong[^>]*>([^<]+)<\/strong>/g)].map(match => match[1])
    const count = label => labels.filter(item => item === label).length
    const full = permissions.includes('媒体整理')
    assert.equal(count('文件与整理'), full ? 1 : 0)
    assert.equal(count('下载管理'), full ? 1 : 0)
    assert.equal(count('整理历史'), full ? 1 : 0)
    assert.equal(count('版本升级'), full ? 2 : 0)
    if (full) assert.match(html, /版本升级<\/strong><small[^>]*>Spring/)
    assert.doesNotMatch(html, /正在下载|文件管理/)
  })
}

test('watch preferences wait for acknowledgement and keep the saved mode on a failed write', async t => {
  const { load, queryClient } = await workspace(t, ['探索', '我的媒体库'])
  const { useWatchLater } = await load('watchLater.ts')
  const initial = { mode: 'local', enabled: true, available: true, revision: 'owner', items: [] }
  const saved = { ...initial, mode: 'plugin' }
  const key = ['watch-later', 'demo']
  queryClient.setQueryData(key, initial)
  Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { onLine: true } })
  const writes = []
  let respond
  t.mock.method(globalThis, 'fetch', (path, options) => {
    assert.equal(path, '/api/web/watch-later')
    if (options.method !== 'POST') return Promise.resolve(Response.json(saved))
    writes.push(JSON.parse(options.body))
    return new Promise(resolve => { respond = resolve })
  })
  let watch
  const { createApp } = createRenderer({ createComment: () => ({}), insert() {}, remove() {} })
  const app = createApp({ setup() { watch = useWatchLater(); return () => null } })
    .use(VueQueryPlugin, { queryClient })
  app.mount({})
  t.after(() => app.unmount())
  const change = mode => watch.submit({ action: 'preference', mode }, initial.revision)
  const first = change('plugin')
  await change('plugin')
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(watch.state.value.mode, 'local')
  assert.deepEqual(writes, [{ action: 'preference', mode: 'plugin', revision: 'owner' }])
  respond(Response.json(saved))
  await first
  await nextTick()
  assert.equal(watch.state.value.mode, 'plugin')
  const second = change('local')
  await new Promise(resolve => setImmediate(resolve))
  respond(Response.json({ msg: '设置未保存' }, { status: 422 }))
  await second
  assert.equal(watch.error.value, '设置未保存')
  assert.equal(watch.state.value.mode, 'plugin')
  assert.equal(watch.busy.value, false)
  await watch.submit({ action: 'preference', mode: 'local' }, 'other-owner')
  assert.equal(writes.length, 2)
})

test('refreshing a failed favorite or queue read does not resubmit a write', async t => {
  const { load, queryClient } = await workspace(t, ['探索', '我的媒体库'])
  const { default: Favorite } = await load('FilmFavorite.vue')
  const { default: Watch } = await load('WatchLaterButton.vue')
  const film = { key: 'MOV:1', type: 'MOV', title: '春日环线', item_id: 'a', local: true, media_server: 'jellyfin' }
  const failed = { revision: 'owner', saved: [], favorites_error: '不可用' }
  queryClient.setQueryData(['discover-settings'], failed)
  const query = queryClient.getQueryCache().build(queryClient, { queryKey: ['watch-later', 'demo'] })
  query.setState({ status: 'error', fetchStatus: 'idle', error: new Error('待播不可用') })
  queryClient.setDefaultOptions({ queries: { refetchOnMount: false, retryOnMount: false } })
  const calls = []
  t.mock.method(globalThis, 'fetch', async (path, options) => {
    calls.push([path, options.method || 'GET'])
    return Response.json(path.endsWith('watch-later')
      ? { enabled: true, mode: 'local', items: [], revision: 'owner', available: true }
      : failed)
  })
  const { createApp } = createRenderer({ createComment: () => ({}), insert() {}, remove() {} })
  let favorite, watch
  const app = createApp({ setup() {
    const context = { expose() {}, emit() {} }
    favorite = Favorite.setup({ film }, context)
    watch = Watch.setup({ film }, context)
    return () => null
  } }).provide(Symbol.for('v-scx'), {}).use(VueQueryPlugin, { queryClient })
  app.mount({})
  t.after(() => app.unmount())
  await new Promise(resolve => setImmediate(resolve))
  calls.length = 0
  assert.equal(favorite.label.value, '刷新收藏')
  assert.equal(watch.label.value, '刷新待播')
  await favorite.activate()
  await watch.activate()
  assert.deepEqual(calls, [
    ['/api/web/discover/preferences', 'GET'], ['/api/web/watch-later', 'GET'],
  ])
})

test('rapid favorite activation starts one write even before query cancellation resolves', async t => {
  const { load, queryClient } = await workspace(t, ['探索'])
  const { useDiscoverySettings } = await load('discoverySettings.ts')
  const movie = { key: 'MOV:1', type: 'MOV', tmdbid: '1', title: '春日环线' }
  queryClient.setQueryData(['discover-settings'], { revision: 'owner', saved: [] })
  Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { onLine: true } })
  const writes = []
  t.mock.method(globalThis, 'fetch', async (path, options) => {
    if (options.method === 'POST') writes.push(JSON.parse(options.body))
    return Response.json({ revision: 'owner', saved: [movie] })
  })
  let settings
  const { createApp } = createRenderer({ createComment: () => ({}), insert() {}, remove() {} })
  const app = createApp({ setup() { settings = useDiscoverySettings(); return () => null } })
    .use(VueQueryPlugin, { queryClient })
  app.mount({})
  t.after(() => app.unmount())
  await Promise.all([settings.toggle(movie), settings.toggle(movie)])
  assert.equal(writes.length, 1)
  assert.equal(writes[0].action, 'save')
  assert.equal(writes[0].revision, 'owner')
  assert.equal(settings.saved(movie), true)
  assert.equal(settings.busy.value, false)
})
