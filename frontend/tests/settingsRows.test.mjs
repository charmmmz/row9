import { after, test } from 'node:test'
import assert from 'node:assert/strict'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
import { createSSRApp, h, ref } from 'vue'
import { renderToString } from 'vue/server-renderer'
import { addressSummary, fieldSummary, needsCredential } from '../src/settingsSummary.ts'

test('credentials need reentry for a changed service endpoint, not a link or an unrelated field', () => {
  const key = { key: 'jellyfin.api_key', kind: 'secret', configured: true }
  const host = { 'jellyfin.host': 'https://new.example' }
  assert.equal(needsCredential('mediaserver', key, {}), false)
  assert.equal(needsCredential('mediaserver', key, { 'jellyfin.web_host': 'https://web.example' }), false)
  assert.equal(needsCredential('mediaserver', key, host), true)
  assert.equal(needsCredential('mediaserver', key, { ...host, [key.key]: 'replacement' }), false)
  assert.equal(needsCredential('mediaserver', { ...key, configured: false }, host), false)
  assert.equal(needsCredential('site', { ...key, key: 'COOKIE' }, { SIGNURL: 'https://new.example' }), true)
  assert.equal(needsCredential('site', { ...key, key: 'RSSURL' }, { SIGNURL: 'https://new.example' }), false)
  assert.equal(needsCredential('downloader', { ...key, key: 'qbittorrent.qbpassword' }, { 'qbittorrent.qbport': 8888 }), true)
})

test('summaries never include a typed credential or credentials embedded in a URL', () => {
  for (const kind of ['secret', 'proxy']) {
    assert.equal(fieldSummary({ kind }, 'new-key'), '待保存')
    assert.equal(fieldSummary({ kind, configured: true }, ''), '已配置')
    assert.equal(fieldSummary({ kind, required: true }, ''), '必填')
  }
  assert.equal(fieldSummary({ kind: 'proxy' }, false), '待停用')
  assert.equal(addressSummary('https://cinema.example:8443/jellyfin/'), 'cinema.example:8443/jellyfin')
  for (const url of ['https://user:password@server', 'https://server/?key=secret', 'https://server/#token']) {
    assert.equal(fieldSummary({ kind: 'url' }, url), '请检查地址')
  }
})

test('the folded value distinguishes zero, missing fields and named options', () => {
  assert.equal(fieldSummary({ kind: 'int' }, '0'), '0')
  assert.equal(fieldSummary({ kind: 'text', required: true }, ''), '必填')
  assert.equal(fieldSummary({ kind: 'select', options: { '': '自动' } }, ''), '自动')
  assert.equal(fieldSummary({ kind: 'multi', options: { a: '电影', b: '剧集' } }, ['a', 'b']), '电影、剧集')
  assert.equal(fieldSummary({ kind: 'multi' }, ['a', 'b', 'c']), '已选 3 项')
  assert.equal(fieldSummary({ kind: 'paths' }, '/media/1\n\n/media/2'), '2 个目录')
})

const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, watch: null },
  optimizeDeps: { noDiscovery: true },
  plugins: [vue()],
})
after(() => server.close())
const { default: Row } = await server.ssrLoadModule('/src/SettingRow.vue')
const { settingsGroup } = await server.ssrLoadModule('/src/settingsRows.ts')

function render(mobile, expanded = '') {
  const app = createSSRApp({
    render: () =>
      h(
        'form',
        ['host', 'key'].map((name) =>
          h(
            Row,
            { name, label: name, summary: '已配置', value: '' },
            {
              default: () => h('input', { name, type: name === 'key' ? 'password' : 'text' }),
            },
          ),
        ),
      ),
  })
  app.provide(settingsGroup, { mobile: ref(mobile), expanded: ref(expanded) })
  return renderToString(app)
}

test('phone renders only the selected editor with its local actions', async () => {
  const folded = await render(true)
  assert.equal(folded.match(/aria-expanded="false"/g)?.length, 2)
  assert.doesNotMatch(folded, /<input|完成|取消/)
  const editing = await render(true, 'key')
  assert.equal(editing.match(/aria-expanded="true"/g)?.length, 1)
  assert.match(editing, /inline-reveal.*type="password".*取消.*完成/s)
  assert.doesNotMatch(editing, /type="text"/)
})

test('desktop uses the original form controls without an extra disclosure', async () => {
  const html = await render(false)
  assert.equal(html.match(/<input/g)?.length, 2)
  assert.doesNotMatch(html, /setting-trigger|aria-expanded|完成|取消/)
})
