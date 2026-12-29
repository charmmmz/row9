import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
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

const profile = { scope: 'me', permissions: ['探索', '我的媒体库'] }
globalThis.document = { getElementById: () => ({ dataset: { session: JSON.stringify(profile) } }) }
const { session } = await server.ssrLoadModule('/src/api.ts')
delete globalThis.document
const { default: Menu } = await server.ssrLoadModule('/src/DiscoverMenu.vue')
const { default: NowPlaying } = await server.ssrLoadModule('/src/NowPlaying.vue')

async function avatar(items, permissions = profile.permissions) {
  session.permissions = permissions
  const queryClient = new QueryClient()
  queryClient.setQueryData(['now-playing', 'me'], { items })
  queryClient.setQueryData(['now-playing', 'other'], { items: [playing] })
  const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/:rest(.*)', component: {} }] })
  return renderToString(createSSRApp(Menu).use(router).use(VueQueryPlugin, { queryClient }))
}

const playing = { title: 'Gravity', state: 'playing', device: 'iPad', position_seconds: 3672, duration_seconds: 5460 }
const paused = { ...playing, title: 'The Martian', state: 'paused', device: '客厅', duration_seconds: 0 }

test('the avatar moves for any active device and stays still when all sessions are paused', async () => {
  const mixed = await avatar([paused, playing])
  assert.match(mixed, /class="(?:playing wave|wave playing)"/)
  assert.match(mixed, /个人菜单，正在播放/)
  assert.doesNotMatch(mixed, /Gravity|The Martian/)
  const still = await avatar([paused])
  assert.match(still, /class="wave"/)
  assert.match(still, /个人菜单，已暂停/)
})

test('empty or restricted profiles have no playback indicator, even with other cached sessions', async () => {
  for (const html of [await avatar([]), await avatar([playing], ['探索'])]) {
    assert.doesNotMatch(html, /\bwave\b|with-playback/)
    assert.match(html, /设置/)
  }
})

test('the compact menu shows the device, elapsed time and only known progress', async () => {
  const html = await renderToString(createSSRApp(NowPlaying, { items: [playing, paused] }))
  assert.match(html, /2 台设备/)
  assert.match(html, /Gravity.*1:01:12.*iPad.*<progress/s)
  assert.match(html, /The Martian.*已暂停.*客厅/s)
  assert.equal(html.match(/<progress/g)?.length, 1)
  assert.doesNotMatch(html, /<button/)
})

test('only identified playback entries offer a detail dialog, including paused movies', async () => {
  const film = { key: 'local:42', item_id: '42', title: paused.title, type: 'MOV', local: true }
  const html = await renderToString(createSSRApp(NowPlaying, { items: [playing, { ...paused, film }] }))
  assert.equal(html.match(/<button/g)?.length, 1)
  assert.match(html, /<button[^>]+aria-haspopup="dialog"/)
  assert.match(html, /<button[^>]+aria-label="The Martian，客厅，查看详情"/)
  assert.match(html, /The Martian<\/button>.*已暂停/s)
})
