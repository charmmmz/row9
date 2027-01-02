import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
import { createSSRApp, h } from 'vue'
import { renderToString } from 'vue/server-renderer'
import { createMemoryHistory, createRouter } from 'vue-router'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'
import { evaluate, librarySpecs } from '../src/resourceScore.ts'

const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, ws: false, watch: null },
  optimizeDeps: { noDiscovery: true },
  plugins: [vue({ template: { compilerOptions: { isCustomElement: tag => tag === 'resource-titles' } } })],
})
after(() => server.close())
const permissions = ['我的媒体库', '资源搜索']
globalThis.document = {
  getElementById: () => ({ dataset: { session: JSON.stringify({ permissions, scope: 'test' }) } }),
  querySelector: () => null,
}
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null } })
const { provideQueue } = await server.ssrLoadModule('/src/queue.ts')

// Seed in-progress selections before the first render, without a browser or real account.
async function page(name, path, mobile, seed, cache = [], props = {}) {
  globalThis.matchMedia = () => ({ matches: mobile })
  globalThis.window = { matchMedia, history: {}, setTimeout: () => 0 }
  const { default: component } = await server.ssrLoadModule('/src/' + name + '.vue')
  const view = {
    ...component,
    setup(props, context) {
      const state = component.setup(props, context)
      seed(state)
      return state
    },
  }
  const queryClient = new QueryClient()
  for (const [key, data] of cache) queryClient.setQueryData(key, data)
  const router = createRouter({ history: createMemoryHistory(), routes: [
    { path: '/resources/:id', component: {} }, { path: '/:path(.*)', component: {} },
  ] })
  await router.push(path)
  const app = createSSRApp({ setup() { provideQueue(); return () => h(view, props) } })
  try {
    return await renderToString(app.use(router).use(VueQueryPlugin, { queryClient }))
  } finally {
    queryClient.clear()
  }
}

test('quick search list results expose details directly for owned and online films', async () => {
  const html = await page('Palette', '/library', false, state => {
    state.value.value = '远山'
    state.library.value = { total: 1, items: [{ type: 'MOV', key: 'MOV:1', title: '远山' }] }
    state.results.value = [{ type: 'TV', key: 'TV:2', title: '远山小镇' }]
  })
  const rows = html.match(/<button class="pick-trigger"[^>]*>/g)
  assert.equal(rows.length, 2)
  for (const row of rows) {
    assert.match(row, /aria-label="[^"]*远山[^"]*查看详情"/)
    assert.doesNotMatch(row, /aria-expanded|展开影片/)
  }
})

test('clearing applied library filters preserves search, category and independent sort orders', async () => {
  for (const mobile of [false, true]) {
    const show = clear => page('Library', '/library', mobile, state => {
      state.ui.kind = 'TV'
      state.ui.sort = 2
      state.ui.query = '远山'
      state.activeSort.value = 1
      state.ui.filters.resolution = '4K'
      state.filters()
      state.draft.value.resolution = '1080p'
      assert.equal(state.ui.filters.resolution, '4K')
      state.popup.value = undefined
      if (clear) state.clearFilters()
      state.filters()
      assert.equal(state.draft.value.resolution, clear ? '' : '4K')
      state.popup.value = undefined
      assert.equal(state.ui.query, '远山')
      assert.equal(state.ui.kind, 'TV')
      assert.equal(state.activeSort.value, 1)
      assert.equal(state.ui.sort, 2)
    })
    const applied = await show(false)
    assert.match(applied, /aria-label="清空筛选"/)
    assert.match(applied, /<select aria-label="排序".*<option[^>]*selected[^>]*>上映年份.*相关性/s)
    const cleared = await show(true)
    assert.doesNotMatch(cleared, /aria-label="清空筛选"/)
    assert.match(cleared, /aria-label="清空搜索"/)
    assert.match(cleared, /aria-label="筛选"/)
    const browsing = await page('Library', '/library', mobile, () => {})
    assert.doesNotMatch(browsing, /相关性|清空筛选/)
  }
})

test('empty library results only need a reset across separate controls', async () => {
  const items = [{ key: 'MOV:1', type: 'MOV', title: '远山', choices: [{ resolution: '1080p' }] }]
  for (const mobile of [false, true]) {
    const show = kind => page('Library', '/library', mobile, state => {
      state.ui.filters.resolution = '4K'
      state.ui.filters.copies = true
      state.ui.kind = kind
    }, [[['library', 'shelf'], { items }]])
    const filters = await show('all')
    assert.match(filters, /没有符合条件的作品/)
    assert.equal(filters.match(/aria-label="清空筛选"/g)?.length, 1)
    assert.doesNotMatch(filters, /显示全部作品|清除筛选/)
    assert.match(await show('TV'), /显示全部作品/)
  }
})

const release = (id, tmdbid = '1') => ({
  id, tmdbid, kind: 'MOV', media: '远山', torrent_name: 'Mountains.' + id + '.2160p',
  specs: { res: '2160p' }, audio_tags: [], site: 'One', episode: '', seeders: 12, size: '10 GB',
})

test('a library return pins the actual file after a version reorder, including missing shelf metadata', async () => {
  const item = { key: 'MOV:1', tmdbid: '1', type: 'MOV', title: '远山' }
  const versions = ['first', 'second'].map(name => ({
    item_id: name, file_key: name, file: name + '.mkv', audio: [], subtitles: [],
  }))
  const props = {
    item, mobile: false, managing: false, files: false,
    filters: {}, searches: { state: () => ({}) }, version: 0,
    part: { season: 0, episode: 0, item_id: 'second', file_key: 'second' },
  }
  const html = await page('LibraryDetail', '/library', false, state => {
    assert.equal(state.index.value, 1)
    assert.equal(state.active.value.file, 'second.mkv')
  }, [
    [['film-info', 'MOV:1'], item],
    [['film-library', 'MOV', '1', undefined, 1, 'metadata'], { local: true, complete: true, versions }],
  ], props)
  assert.match(html, /second\.mkv/)
  assert.doesNotMatch(html, /first\.mkv|lib-mini/)
})

test('long search and release names retain history actions, counts and resource metrics', async () => {
  const name = '远山.' + 'MountainsAndRivers'.repeat(7) + '.2026.S01E03.2160p.WEB-DL.TrueHD'
  const record = { title: name, search_id: 'demo', search_time: '2026-08-17 13:29:35', site_count: 12, torrent_count: 142 }
  for (const mobile of [false, true]) {
    const history = await page('ResourceHistory', '/resources', mobile, () => {}, [
      [['searches', 1], { page: 1, pages: 1, items: [record] }],
      [['search-tasks'], []],
    ])
    const title = history.match(/<strong[^>]*>(.*?)<\/strong>/s)[1]
    assert.match(title, /<wbr/)
    assert.equal(title.replace(/<[^>]*>/g, ''), name)
    assert.ok(history.includes('aria-label="重新搜索 ' + name + '"'))
    assert.ok(history.includes('aria-label="删除记录 ' + name + '"'))
    assert.match(history, /2026-08-17 13:29:35.*12 个站点 · 142 条资源/s)
    const row = { ...release(1), torrent_name: name, size: '124.8 GB', seeders: 1250 }
    const list = await page('ResourceList', '/resources/demo', mobile, () => {}, [
      [['resources', 'demo'], { items: [row] }],
    ])
    assert.ok(list.replace(/<wbr[^>]*>|<!--.*?-->/gs, '').includes(name))
    assert.match(list, /aria-label="排序方式".*筛选.*<resource-titles/s)
    assert.match(list, /class="sub"[^>]*>.*One.*124\.8 GB.*1250 做种/s)
  }
})

test('comparison only offers replacement for unselected matching releases at either width', async () => {
  for (const mobile of [false, true]) {
    const show = items => page('ResourceList', '/resources/demo?view=compare', mobile, state => {
      state.toggle(state.rows.value[0])
      state.toggle(state.rows.value[1])
    }, [[['resources', 'demo'], { items }]])
    const rows = [release(1), release(2), release(3, '2')]
    const compared = await show(rows)
    assert.match(compared, /返回(资源)?结果/)
    assert.match(compared, /仅查看 · 无下载权限/)
    assert.doesNotMatch(compared, /更换候选|换选/)
    assert.match(await show([...rows, release(4)]), /更换候选|换选/)
  }
})

test('resource filters only offer useful choices, keeping an active filter after rerunning a search', async () => {
  const first = { ...release(1), audio_tags: ['AAC', 'DTS'] }
  const second = { ...release(2), audio_tags: ['DTS', 'AAC'], site: 'Two', specs: { res: '1080p' } }
  const show = (items, selected = {}, open = true) => page('ResourceList', '/resources/demo', true, state => {
    state.filtering.value = open
    Object.assign(state.criteria, selected)
  }, [[['resources', 'demo'], { items }]])
  const results = await show([first, second])
  assert.match(results, /aria-label="在结果中搜索"/)
  assert.match(results, /<select aria-label="站点".*<select aria-label="分辨率"/s)
  assert.doesNotMatch(results, /不适用|清除筛选|<select aria-label="(季|集|促销|编码|音轨|片源)"/)
  const mixed = await show([first, { ...second, episode: 'S01E01' }])
  assert.match(mixed, /<select aria-label="季".*S01.*<select aria-label="集".*E01/s)
  const active = await show([first], { site: 'Two' })
  assert.match(active, /<select aria-label="站点".*selected[^>]*>Two/s)
  assert.match(active, /查看 0 个结果/)
  const chip = await show([first, second], { site: 'One' }, false)
  assert.match(chip, /aria-label="清除站点 · One"/)
  assert.doesNotMatch(chip, /清除筛选/)
  assert.match(await show([first, second], { site: 'One', res: '2160p' }, false), /清除筛选/)
})

const item = evaluate(release(1))
const shelf = { versions: [], status: '未入库' }
test('recommended and selected versions are independent of color and playback warnings take precedence', async () => {
  const other = evaluate({ ...release(2), specs: { res: '1080p' } })
  const compare = recommendation => page('ResourceComparison', '/resources/demo', false, () => {}, [], {
    items: [item, recommendation], active: item, best: recommendation.id, canChange: false, shelf, version: 0,
  })
  const selected = await compare(other)
  assert.match(selected, /aria-pressed="true" aria-label="选用 4K，发布标注"/)
  assert.match(selected, /aria-pressed="false" aria-label="选用 1080p，发布标注"/)
  assert.match(selected, /aria-label="1080p 推荐分 [^"]*，推荐，查看依据"/)
  assert.equal(selected.match(/lucide-star/g)?.length, 1)
  const warning = await compare({ ...other, issues: ['Dolby TrueHD'] })
  assert.match(warning, /aria-label="1080p 推荐分 [^"]*，播放方式待确认，查看依据"/)
  assert.doesNotMatch(warning, /lucide-star|，推荐，查看依据/)
})

test('two candidates start with differences when there is no library column, and unknowns stay visible', async () => {
  const other = evaluate({ ...release(2), specs: { res: '1080p' } })
  const compare = (second, mobile = false, library = shelf, choice) =>
    page('ResourceComparison', '/resources/demo', mobile, state => {
      state.diffChoice.value = choice
    }, [], { items: [item, second], active: item, canChange: false, shelf: library, version: 0 })
  const preview = await compare(other)
  assert.match(preview, /role="switch" aria-checked="true"/)
  assert.match(preview, /1080p/)
  assert.match(preview, /未知/)
  assert.doesNotMatch(preview, /已隐藏|>做种</)
  const full = await compare(other, false, shelf, false)
  assert.match(full, /role="switch" aria-checked="false"/)
  assert.match(full, />做种</)
  assert.match(full, /<button aria-pressed="true" aria-label="选用 [^"]*，发布标注"/)
  assert.match(full, /<button aria-pressed="false" aria-label="选用 [^"]*，发布标注"/)
  assert.ok((full.match(/<tr\b/g) ?? []).length > (preview.match(/<tr\b/g) ?? []).length)
  const stock = { status: '', versions: [], specs: librarySpecs({ resolution: '720p' }, 'Jellyfin') }
  assert.match(await compare(other, false, stock), /role="switch" aria-checked="false"/)
  assert.match(await compare(evaluate(release(2))), /role="switch" aria-checked="false"/)
  assert.doesNotMatch(await compare(other, true), /role="switch"/)
})

test('long task previews preserve the current step and leave explicit history views complete', async () => {
  const events = ['download_error', 'running', 'queued', 'submitted', 'manual']
    .map((kind, i) => ({ kind, time: 1710000000 - i * 20, detail: i === 0 ? '磁盘空间不足' : '事件' + i }))
  const show = (length, preview = true, expanded = false) => page('ActivityTimeline', '/activity', false,
    state => { state.expanded.value = expanded }, [], { events: events.slice(0, length), preview })
  const recent = await show(5)
  assert.match(recent, /磁盘空间不足.*事件1.*更早的 3 条记录/s)
  assert.doesNotMatch(recent, /事件2/)
  const all = await show(5, true, true)
  assert.match(all, /事件1.*事件2.*事件3.*事件4/s)
  assert.equal(all.match(/aria-current="step"/g)?.length, 1)
  assert.equal((await show(5, false)).match(/<li\b/g)?.length, 5)
  const short = await show(3)
  assert.match(short, /事件2/)
  assert.doesNotMatch(short, /aria-expanded/)
})

test('only download history folds paired paths; the delivery method remains visible', async () => {
  const plan = { origin: '订阅', method: 'link', directory: '/transfer', destination: '/library' }
  const show = (compact, expanded = false, value = plan) => page('DeliveryInfo', '/downloads', false,
    state => { state.expanded.value = expanded }, [], { plan: value, compact })
  const summary = await show(true)
  assert.match(summary, /订阅.*自动硬链接.*文件位置/s)
  assert.doesNotMatch(summary, /\/transfer|\/library/)
  for (const html of [await show(false), await show(true, true)]) assert.match(html, /\/transfer.*\/library/s)
  const limited = await show(true, false, { origin: '订阅', method: 'save' })
  assert.match(limited, /不自动入库/)
  assert.doesNotMatch(limited, /文件位置|保存位置|预计位置/)
})

test('comparison and score tables keep status and retry without an empty library column', async () => {
  const local = { resolution: '1080p', file: 'Local.mkv', size: '6 GB' }
  const stock = { status: '', versions: [local], file: local.file, specs: librarySpecs(local, 'Jellyfin') }
  for (const mobile of [false, true]) {
    for (const name of ['ResourceComparison', 'ResourceScore']) {
      const show = library => page(name, '/resources/demo', mobile, state => {
        if (name === 'ResourceComparison') state.names.value = true
      }, [], name === 'ResourceComparison'
        ? { items: [item], active: item, canChange: false, shelf: library, version: 0 }
        : { item, shelf: library, weight: 15, device: 'Apple TV', busy: false, error: '' })
      for (const status of ['未入库', '无片库权限', '馆藏信息不全']) {
        const missing = await show({ ...shelf, status })
        assert.equal(missing.split(status).length, 2)
        assert.doesNotMatch(missing, /库内版本|当前版本|已入库/)
        assert.match(missing, /2160p/)
        if (name === 'ResourceComparison') assert.match(missing, /Mountains.1.2160p/)
      }
      const failed = await show({ ...shelf, failed: true, status: '馆藏读取失败' })
      assert.match(failed, /馆藏读取失败.*重试/s)
      const owned = await show(stock)
      const rows = owned.match(/<tr\b.*?<\/tr>/gs).map(row => row.replace(/<[^>]*>/g, ' ').trim().replace(/\s+/g, ' '))
      assert.ok(rows.some(row => row.startsWith('分辨率 1080p 2160p')))
      assert.ok(rows.some(row => row.startsWith('大小 6 GB 10 GB')))
      if (name === 'ResourceComparison') assert.match(owned, /Local.mkv.*Mountains.1.2160p/s)
    }
  }
})

test('confirmation shows current and remaining space while detailed disk usage stays with disk choices', async t => {
  const { session } = await server.ssrLoadModule('/src/api.ts')
  const original = session.permissions
  t.after(() => { session.permissions = original })
  session.permissions = [...original, '下载管理']
  const gb = 1024 ** 3
  const disk = { id: 'a', label: '电影', free: 90 * gb, used: 200 * gb, total: 300 * gb }
  const review = {
    size: 10 * gb, disk: disk.id, disks: [disk, { id: 'b', label: '备用', free: null }],
    method: 'save', download: '/downloads/Film', ticket: 'fixture', canOrganize: true,
  }
  for (const mobile of [false, true]) {
    const show = (changes = {}, modal, open = false, library = shelf) => page('DownloadConfirm', '/resources/demo', mobile, state => {
      state.review.value = { ...review, ...changes }
      state.modal.value = modal
      if (open) state.openDisk()
    }, [], { search: 'demo', item, shelf: library, fromComparison: false })
    const confirmation = await show()
    assert.match(confirmation, /确认下载.*10.0 GB.*当前可用 90.0 GB.*下载后预计可用.*80.0 GB.*添加下载/s)
    assert.match(confirmation, /路径详情/)
    assert.match(confirmation, /下载器.*下载盘.*完成后.*仅下载/s)
    const version = { size: '6 GB', resolution: '1080p', source: 'Blu-ray' }
    const linked = await show({ method: 'link', destination: '/library/New.mkv' }, undefined, false,
      { version, versions: [version], inferred: '片源', specs: librarySpecs(version, 'Jellyfin') })
    assert.match(linked, /入库预览.*保留.*Blu-ray.*6 GB.*推断项 · 片源.*新增.*10 GB.*New.mkv.*添加下载/s)
    assert.doesNotMatch(confirmation, /已用空间|已用 \d|<progress/)
    const details = await show({}, 'disk')
    assert.match(details, /电影 已用空间.*已用 66.7% · 200.0 GB \/ 300.0 GB/s)
    assert.match(details, /备用.*可用空间未知/s)
    const limited = await show({ disks: [disk, { ...disk, id: 'b', label: '备用', free: 8 * gb }] }, 'disk')
    assert.match(limited, /备用.*<span class="dc-error"[^>]*>还差 2.0 GB<\/span>/s)
    assert.equal(limited.match(/class="dc-error"/g)?.length, 1)
    assert.match(await show({}, undefined, true), /选择下载盘/)
    const fixed = await show({ disks: [disk] }, undefined, true)
    assert.match(fixed, /aria-expanded="true".*已用 66.7%/s)
    assert.doesNotMatch(fixed, /选择下载盘/)
    const plain = await show({ disks: [{ id: 'a', label: '电影', free: 90 * gb }] }, undefined, true)
    assert.doesNotMatch(plain, /选择下载盘|<progress|aria-expanded="true"/)
    const short = await show({ disks: [{ ...disk, free: 6 * gb }], issue: '空间不足', ticket: undefined })
    assert.match(short, /空间不足，还差 4.0 GB.*刷新确认/s)
    assert.doesNotMatch(short, /换一个下载盘/)
    const alternate = await show({ disks: [{ ...disk, free: 6 * gb }, { ...disk, id: 'b' }], issue: '空间不足' })
    assert.match(alternate, /换一个下载盘/)
    assert.match(short, /<button[^>]+disabled[^>]*>[^<]*<svg[^>]*lucide-arrow-down-to-line.*添加下载/s)
    const conflict = await show({ issue: '文件已存在', conflict: '/films/Old.mkv', suffix: '4K', ticket: undefined })
    assert.match(conflict, /文件已存在.*Old.mkv.*另存为4K版本/s)
  }
})
