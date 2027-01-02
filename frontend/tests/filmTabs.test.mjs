import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
import { createRenderer, createSSRApp, h, nextTick } from 'vue'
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
const { tmdb } = await server.ssrLoadModule('/src/tmdbPreferences.ts')

async function render({ releases, schedule, start = '概览', local = false, libraryItem, versions = [], episodes = {}, tv = false,
  restore, backToSearch = false, hasBack = false, extra = {},
  subs = [], items = [], history = [], live, permissions = ['订阅管理', '我的媒体库', '媒体整理'] } = {}) {
  session.permissions = permissions
  session.movieReleases = !!releases
  const type = tv ? 'TV' : 'MOV'
  const key = type + ':42'
  const seed = { key, type, tmdbid: '42', title: 'Sicario', overview: 'Synopsis', ...extra }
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
      return () => h(Panel, { seed, start, restore, expanded: false, mobile: false, half: false, hasBack, backToSearch })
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

test('detail has one back action and restores expanded metadata and the selected related film', async () => {
  const extra = { related: [{ key: 'MOV:1', type: 'MOV', title: '山河' }] }
  const root = await render({ backToSearch: true })
  assert.match(root, /aria-label="返回搜索"/)
  assert.doesNotMatch(root, /返回上一部/)
  const child = await render({ extra, hasBack: true, backToSearch: true, restore: { details: true, related: 'MOV:1' } })
  assert.match(child, /aria-label="返回上一部"/)
  assert.doesNotMatch(child, /返回搜索/)
  assert.match(child, /收起资料.*selected.*data-collection-key="MOV:1"/s)
})

test('back restores the correct scroll positions and trigger before returning to quick search', async t => {
  globalThis.matchMedia = () => ({ matches: false, addEventListener() {}, removeEventListener() {} })
  globalThis.CSS = { escape: value => value }
  t.after(() => { delete globalThis.matchMedia; delete globalThis.CSS })
  const { default: Detail } = await server.ssrLoadModule('/src/FilmDetail.vue')
  const root = { key: 'MOV:1', title: 'Root' }
  const related = { key: 'MOV:2', title: 'Related' }
  const events = []
  let state
  const { createApp } = createRenderer({ createComment: () => ({}), insert() {}, remove() {} })
  const app = createApp({ setup() {
    state = Detail.setup({ film: root, returnToSearch: true }, { expose() {}, emit: event => events.push(event) })
    return () => null
  } })
  app.provide(Symbol.for('v-scx'), {}).mount({})
  t.after(() => app.unmount())
  const drawer = { scrollTop: 230 }, inset = { scrollTop: 102 }, hero = { scrollTop: 17 }
  const focused = []
  state.container.value = {
    closest: () => drawer,
    querySelector: selector => {
      if (selector === '.fd-inset') return inset
      if (selector === '.fd-hero') return hero
      if (selector === 'dialog[open]') return null
      return { focus() { focused.push(selector) } }
    },
  }
  state.panel.value = { back: () => false, overviewPosition: () => ({ details: true, related: related.key }) }
  state.related(related)
  await nextTick()
  assert.equal(state.current.value.key, related.key)
  assert.equal(drawer.scrollTop, 0)
  inset.scrollTop = hero.scrollTop = 0
  state.back()
  await nextTick()
  assert.equal(state.current.value.key, root.key)
  assert.equal(state.restore.value.details, true)
  assert.deepEqual([drawer.scrollTop, inset.scrollTop, hero.scrollTop], [230, 102, 17])
  assert.match(focused.at(-1), /MOV:2/)
  state.back()
  assert.deepEqual(events, ['backToSearch'])
})

test('season, episode and general search controls have distinct labels and episode playback follows the chosen file', async () => {
  const episodes = { 6: [
    { file_key: 'first', file: 'one.mkv', url: 'https://local.example/first', audio: [], subtitles: [] },
    { file_key: 'second', file: 'two.mkv', url: 'https://local.example/second', audio: [], subtitles: [] },
  ] }
  const series = { tv: true, local: true, episodes, permissions: ['资源搜索', '我的媒体库'] }
  assert.match(await render(series), /查找资源/)
  const episode = await render({ ...series, start: '季集', restore: {
    season: 1, episode: 6, selection: { fileKey: 'second', index: 0 },
  } })
  assert.match(episode, /查找本季/)
  assert.match(episode, /href="https:\/\/local.example\/second"/)
  assert.doesNotMatch(episode, /local.example\/first/)
  const files = await render({ ...series, start: '版本与文件' })
  assert.match(files, /查找本季.*查找本集/s)
})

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

test('movie overview uses the current account region even with a stale calendar seed', async () => {
  const today = '2026-12-26'
  const releases = { today, dates: { GLOBAL: { 首映: '2026-10-10', 数字发行: '2026-12-29' },
    US: { 数字发行: '2027-01-03' }, JP: { 电视播出: '2027-12-01' } } }
  const html = await render({ releases, permissions: ['我的媒体库'] })
  assert.match(html, /发行日程.*aria-expanded="false".*数字发行.*2027-01-03.*8 天后/s)
  assert.doesNotMatch(html, /美国|电影发行地区|影院上映|实体发行|首映|限定上映|2026-12-29/)
  const calendar = await render({ releases, schedule: { region: 'GLOBAL', dates: {}, today, status: '已入库' } })
  assert.match(calendar, /数字发行.*2027-01-03.*8 天后/s)
  tmdb.value = { region: 'JP', language: 'inherit', serverLanguage: 'zh-CN' }
  const missing = await render({ releases, schedule: { region: 'US', dates: releases.dates, today } })
  assert.doesNotMatch(missing, /发行日程|电视播出|2026-12-29|2027-01-03/)
  tmdb.value = undefined
  assert.doesNotMatch(await render({ releases, tv: true }), /发行日程/)
})

test('owned and completed movies keep one collapsed row above the synopsis', async () => {
  const dates = { US: { 影院上映: '2026-11-13', 数字发行: '2026-12-24', 实体发行: '2027-01-03' } }
  const releases = { dates, today: '2026-12-26' }
  assert.match(await render({ releases }), /实体发行.*2027-01-03.*8 天后/s)
  assert.match(await render({ releases: { dates, today: '2026-11-12' } }), /影院上映.*2026-11-13.*明天/s)
  const finished = { dates, today: '2027-01-04' }
  for (const options of [{ releases, local: true }, { releases, libraryItem: 'owned', permissions: ['探索'] },
    { releases: finished }, { releases: finished, local: true }]) {
    const html = await render(options)
    assert.equal(html.match(/aria-label="发行日程"/g)?.length, 1)
    assert.match(html, /发行日程.*aria-expanded="false".*实体发行.*2027-01-03.*完整资料/s)
    assert.doesNotMatch(html, /电影发行地区|影院上映|数字发行|首映/)
  }
  assert.doesNotMatch(await render({ releases: { today: releases.today, dates: {} } }), /发行日程/)
})
