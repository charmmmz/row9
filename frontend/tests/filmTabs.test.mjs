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
const { default: Timeline } = await server.ssrLoadModule('/src/FilmReleaseTimeline.vue')

async function render({ releases, schedule, start = '概览', local = false, libraryItem, versions = [], episodes = {}, tv = false,
  subs = [], items = [], history = [], live, permissions = ['订阅管理', '我的媒体库', '媒体整理'] } = {}) {
  session.permissions = permissions
  session.movieReleases = !!releases
  const type = tv ? 'TV' : 'MOV'
  const key = type + ':42'
  const seed = { key, type, tmdbid: '42', title: 'Sicario', overview: 'Synopsis' }
  const queryClient = new QueryClient({ defaultOptions: { queries: { refetchOnMount: false } } })
  if (schedule) seed.releaseSchedule = schedule
  if (libraryItem) seed.item_id = libraryItem
  if (releases) queryClient.setQueryData(['movie-releases', '42'], releases)
  queryClient.setQueryData(['film-info', key], seed)
  if (permissions.includes('我的媒体库')) {
    queryClient.setQueryData(['film-library', type, '42', libraryItem, 1, 'metadata'],
      { local, complete: true, server: 'jellyfin', versions, episodes })
  }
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

test('files hide duplicate movie search and keep version actions behind a scoped menu', async () => {
  const version = { item_id: 'f1', file_key: 'a'.repeat(64), file: 'Sicario.mkv', audio: [], subtitles: [] }
  const files = { start: '版本与文件', local: true, versions: [version], permissions: ['我的媒体库', '资源搜索'] }
  const movie = await render(files)
  assert.match(movie, /当前版本的更多操作/)
  assert.match(movie, /查找资源/)
  assert.doesNotMatch(movie, /查找版本|升级此版本|删除此版本|查找本集/)
  assert.doesNotMatch(await render({ ...files, permissions: ['我的媒体库'] }), /当前版本的更多操作/)
  assert.match(await render({ ...files, tv: true, episodes: { 1: [version] } }), /查找本集/)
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

test('movie overview starts with one digital release row and retains the calendar region', async () => {
  const today = '2026-12-26'
  const releases = { today, dates: { GLOBAL: { 首映: '2026-10-10', 数字发行: '2026-12-29' },
    US: { 数字发行: '2027-01-03' }, FR: { 电视播出: '2027-12-01' } } }
  const html = await render({ releases, permissions: ['我的媒体库'] })
  assert.match(html, /发行日程.*aria-expanded="false".*数字发行.*2026-12-29.*3 天后/s)
  assert.doesNotMatch(html, /电影发行地区|影院上映|实体发行|首映|限定上映/)
  const calendar = await render({ releases, schedule: { region: 'US', dates: {}, today, status: '已入库' } })
  assert.match(calendar, /数字发行.*美国.*2027-01-03.*8 天后/s)
  const missing = await render({ releases, schedule: { region: 'FR', dates: {}, today } })
  assert.match(missing, /数字发行.*法国.*待定/s)
  assert.doesNotMatch(missing, /电视播出|2026-12-29/)
  assert.doesNotMatch(await render({ releases, tv: true }), /发行日程/)
})

test('overview hides library and completed schedules, full details render dates without another toggle', async () => {
  const today = '2026-12-26'
  const dates = { GLOBAL: { 影院上映: '2026-11-13', 数字发行: '2026-12-24', 实体发行: '2027-01-03' } }
  const releases = { dates, today }
  assert.match(await render({ releases }), /实体发行.*2027-01-03.*8 天后/s)
  assert.match(await render({ releases: { dates, today: '2026-11-12' } }), /影院上映.*2026-11-13.*明天/s)
  const finished = { dates, today: '2027-01-04' }
  assert.match(await render({ releases, libraryItem: 'previous', local: false }), /实体发行/)
  for (const options of [{ releases, local: true }, { releases, libraryItem: 'owned', permissions: ['探索'] },
    { releases: finished }, { releases: { today, dates: {} } }]) {
    const html = await render(options)
    assert.doesNotMatch(html, /发行日程|数字发行|实体发行/)
    assert.match(html, /完整资料/)
  }
  const archive = await renderToString(createSSRApp(Timeline, { schedule: { region: 'GLOBAL', ...finished } }))
  assert.match(archive, /发行日程.*电影发行地区.*影院上映.*2026-11-13.*数字发行.*2026-12-24.*实体发行.*2027-01-03/s)
  assert.doesNotMatch(archive, /aria-expanded|aria-current|自动搜索|待定/)
  for (const [date, name] of [['2026-11-12', '影院上映'], ['2026-12-24', '数字发行'], [today, '实体发行']]) {
    const html = await renderToString(createSSRApp(Timeline, { schedule: { region: 'GLOBAL', dates, today: date } }))
    assert.equal(html.match(/aria-current="step"/g)?.length, 1)
    assert.ok(html.split('aria-current="step"')[1].split('</li>')[0].includes(name))
  }
})
