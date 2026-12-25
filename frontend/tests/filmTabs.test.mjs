import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
import { createSSRApp, h } from 'vue'
import { renderToString } from 'vue/server-renderer'
import { RouterLink } from 'vue-router'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'

const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, ws: false, watch: null },
  optimizeDeps: { noDiscovery: true },
  plugins: [vue()],
})
after(() => server.close())

// Supply only the session normally embedded in the Web shell. All responses come from the query cache.
globalThis.document = { getElementById: () => ({ dataset: { session: '{"permissions":[],"scope":"test"}' } }) }
Object.defineProperty(globalThis, 'localStorage', { value: { getItem: () => null }, configurable: true })
const { session } = await server.ssrLoadModule('/src/api.ts')
delete globalThis.document
const { provideFilmFeed, useFilmFeed } = await server.ssrLoadModule('/src/filmDetail.ts')
const { default: Panel } = await server.ssrLoadModule('/src/FilmPanel.vue')

async function render({ start = '概览', local = false, versions = [], episodes = {}, tv = false,
  subs = [], items = [], history = [], live, permissions = ['订阅管理', '我的媒体库', '媒体整理'] } = {}) {
  session.permissions = permissions
  const type = tv ? 'TV' : 'MOV'
  const key = type + ':42'
  const seed = { key, type, tmdbid: '42', title: 'Sicario', overview: 'Synopsis' }
  const queryClient = new QueryClient({ defaultOptions: { queries: { refetchOnMount: false } } })
  queryClient.setQueryData(['film-info', key], seed)
  queryClient.setQueryData(['film-library', type, '42', undefined, 1, 'metadata'],
    { local, complete: true, versions, episodes })
  queryClient.setQueryData(['film-subscriptions', key], { items: subs })
  queryClient.setQueryData(['activity', 'film', key], { pages: [{ items, history }], pageParams: [0] })
  const Detail = {
    setup() {
      if (live) useFilmFeed(() => false).tasks.set(live.id, live)
      return () => h(Panel, { seed, start, expanded: false, mobile: false, half: false, hasBack: false })
    },
  }
  const app = createSSRApp({
    setup() {
      provideFilmFeed()
      return () => h(Detail)
    },
  })
  app.component('RouterLink', RouterLink)
  return renderToString(app.use(VueQueryPlugin, { queryClient }))
}

test('a lone overview needs no tab bar or subscription toolbar, including empty direct targets', async () => {
  for (const start of ['概览', '版本与文件', '任务记录']) {
    const html = await render({ start })
    assert.match(html, /Synopsis/)
    assert.doesNotMatch(html, /详情栏目|fd-management-head|版本与文件|任务记录/)
  }
  assert.doesNotMatch(await render({ permissions: [] }), /详情栏目|fd-management-head/)
  assert.match(await render({ tv: true }), /详情栏目.*概览.*季集/s)
})

test('files require actual versions for the movie or current season', async () => {
  const version = { file: 'Sicario.mkv', resolution: '4K', audio: [], subtitles: [] }
  assert.match(await render({ local: true, versions: [version] }), /版本与文件/)
  assert.doesNotMatch(await render({ local: true, tv: true, episodes: { 1: [] } }), /版本与文件/)
  assert.match(await render({ local: true, tv: true, episodes: { 2: [version] } }), /版本与文件/)
  assert.doesNotMatch(await render({ local: true, versions: [version], permissions: [] }), /版本与文件/)
})

test('sidecar-shifted stream indices keep DTS:X details on the main mix', async () => {
  const { default: Streams } = await server.ssrLoadModule('/src/LibraryStreams.vue')
  const probe = { kind: 'MOV', item: '42', season: 0, key: 'file' }
  const version = { stream_probe: probe, audio_tracks: [
    { id: 0, index: 2, title: 'DTS-HD MA 7.1', codec: 'DTS-HD MA', spatial: 'DTS:X' },
    { id: 1, index: 3, codec: 'Dolby Digital', commentary: true },
  ] }
  const queryClient = new QueryClient()
  queryClient.setQueryData(['stream-details', probe], { video: [], audio: {
    0: [{ label: '高度声道', value: '4', unit: '个' }, { label: '基础编码', value: 'DTS-HD MA' }],
    1: [{ label: '码率', value: '192', unit: 'kbps' }],
  } })
  const html = await renderToString(createSSRApp(Streams, { version, canManage: false })
    .use(VueQueryPlugin, { queryClient }))
  assert.match(html, /高度声道.*4.*基础编码.*DTS-HD MA.*评论音轨.*192 kbps/s)
})

test('subscriptions are visible before a download and show the subscribed season', async () => {
  const subs = [{ id: 17, season: 'S02', state: 'P', resolution: '4k' }]
  const html = await render({ start: '任务记录', tv: true, subs })
  assert.match(html, /第 2 季订阅/)
  assert.match(html, /订阅已暂停 · 4K/)
  assert.doesNotMatch(html, /版本与文件|暂无可确认/)
  assert.doesNotMatch(await render({ tv: true, subs, permissions: ['媒体整理'] }), /任务记录/)
  assert.match(await render({ start: '任务记录', subs: [{ id: 18, state: 'D' }] }), /电影订阅.*等待搜索/s)
})

test('personal tasks and shared history each keep the task tab available', async () => {
  assert.match(await render({ items: [{ id: 7 }] }), /任务记录/)
  assert.match(await render({ history: [{ kind: 'sorted' }] }), /任务记录/)
  assert.doesNotMatch(await render({ history: [{ kind: 'sorted' }], permissions: [] }), /任务记录/)
})

test('a live download alone opens tasks only for the exact title with queue access', async () => {
  const permissions = ['资源搜索', '下载管理']
  const live = { id: 'a', name: 'Sicario.mkv', film_key: 'MOV:42', state: 'Downloading', progress: 37 }
  assert.match(await render({ live, permissions, start: '任务记录' }), /下载中 · 37%/)
  assert.doesNotMatch(await render({ live, permissions, tv: true }), /任务记录/)
  assert.doesNotMatch(await render({ live, permissions: ['下载管理'] }), /任务记录/)
})
