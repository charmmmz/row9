import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import vue from '@vitejs/plugin-vue'
import { createSSRApp, h } from 'vue'
import { renderToString } from 'vue/server-renderer'
import { createMemoryHistory, createRouter } from 'vue-router'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'

// Render the real page, Notice and LoadingStatus with controlled query snapshots.
const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, watch: null },
  optimizeDeps: { noDiscovery: true },
  plugins: [
    vue(),
    {
      name: 'browse-fixture',
      enforce: 'pre',
      load(id) {
        if (id.endsWith('/src/api.ts')) return `
          export const session = { admin: true }, allowed = () => false, imageUrl = () => ''
          export const title = film => film.title, subtitle = () => '', request = () => { throw Error('unexpected request') }
        `
      },
    },
  ],
})
after(() => server.close())
const { default: Browse } = await server.ssrLoadModule('/src/DiscoverBrowse.vue')

async function render({ data, isFetching, error = null }, tab = 'ranking') {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { enabled: false, queryKeyHashFn: key => key[0] } },
  })
  const query = queryClient.getQueryCache().build(queryClient, {
    queryKey: ['discover-browse'],
    queryHash: 'discover-browse',
  })
  query.setState({
    data,
    error,
    status: error ? 'error' : data ? 'success' : 'pending',
    fetchStatus: isFetching ? 'fetching' : 'idle',
  })
  const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/discover', component: Browse }] })
  await router.push('/discover?source=trakt')
  return renderToString(createSSRApp(Browse, { tab }).use(router).use(VueQueryPlugin, { queryClient }))
}

test('the list name and the status never both announce the same wait', async () => {
  const html = await render({ isFetching: true })
  assert.match(html, /正在获取片单…/)
  assert.equal(html.match(/正在/g)?.length, 1)
  assert.equal(html.match(/role="status"/g)?.length, 1)
  assert.doesNotMatch(html, /暂无推荐|刷新/)
  const upcoming = await render({ isFetching: true }, 'upcoming')
  assert.match(upcoming, /正在获取上映日程…/)
  assert.doesNotMatch(upcoming, /正在获取片单|正在加载/)
})

test('errors, retry and empty results replace the previous status', async () => {
  const error = new Error('Trakt 连接失败')
  const failed = await render({ error })
  assert.match(failed, /Trakt 连接失败.*刷新/s)
  assert.doesNotMatch(failed, /正在|暂无推荐/)
  const retry = await render({ error, isFetching: true })
  assert.match(retry, /正在获取片单…/)
  assert.doesNotMatch(retry, /连接失败|刷新|暂无推荐/)
  const empty = await render({ data: { items: [] } })
  assert.match(empty, /暂无推荐/)
  assert.doesNotMatch(empty, /正在/)
})

test('refresh leaves the list and its real title visible', async () => {
  const data = { label: 'Trakt 推荐', items: [{ key: 'MOV:1', title: 'North by Northwest' }] }
  const html = await render({ data, isFetching: true })
  assert.match(html, /Trakt 推荐/)
  assert.match(html, /North by Northwest/)
  assert.doesNotMatch(html, /正在|暂无推荐|role="status"/)
})

test('film search switches from one submit button to a link for the submitted task', async () => {
  const { default: Action } = await server.ssrLoadModule('/src/FilmSearchAction.vue')
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/resources/:id', component: Action }],
  })
  const action = (props) => renderToString(createSSRApp({
    render: () => h(Action, { busy: false, ...props }, () => '查找资源'),
  }).use(router))

  assert.match(await action({}), /<button[^>]*>.*查找资源/)
  const pending = await action({ busy: true })
  assert.match(pending, /<button[^>]*disabled/)
  assert.doesNotMatch(pending, /href=/)
  const movie = await action({ searchId: 'movie-1' })
  assert.match(movie, /href="\/resources\/movie-1".*查看结果/)
  assert.doesNotMatch(movie, /<button|查找资源|已提交后台搜索/)
  assert.match(await action({ searchId: 'ep-2', resultLabel: '本集结果' }), /href="\/resources\/ep-2".*本集结果/)
})
