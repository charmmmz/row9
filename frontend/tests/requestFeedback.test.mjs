import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { QueryClient, VueQueryPlugin } from '@tanstack/vue-query'
import { createRenderer, nextTick } from 'vue'
import { createMemoryHistory, createRouter } from 'vue-router'
import { createServer } from 'vite'

const server = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  configFile: false,
  server: { middlewareMode: true, hmr: false, ws: false, watch: null },
  optimizeDeps: { noDiscovery: true },
})
after(() => server.close())
globalThis.document = { getElementById: () => ({ dataset: { session: '{"permissions":["下载管理"]}' } }) }
const { request } = await server.ssrLoadModule('/src/api.ts')
const { provideQueue } = await server.ssrLoadModule('/src/queue.ts')
delete globalThis.document
Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { onLine: true } })

test('a failed read only reports to its caller, while an unconfirmed write still warns', async t => {
  const events = []
  globalThis.window = { dispatchEvent: event => events.push(event.type) }
  t.after(() => { delete globalThis.window })
  t.mock.method(globalThis, 'fetch', async () => Response.json({ msg: '失败' }, { status: 500 }))
  await assert.rejects(request('library/shelf'), { status: 500, message: '失败' })
  assert.deepEqual(events, [])
  await assert.rejects(request('downloads/manager/add', undefined, {}), { status: 500 })
  assert.deepEqual(events, ['row9:write-unconfirmed'])
})

test('a delayed queue response follows its task and clears on state change or replacement', async t => {
  const task = { client: 'qb', id: 'one', identity: 'original', state: 'Downloading' }
  const other = { ...task, id: 'two', identity: 'second' }
  let items = [task, other]
  t.mock.method(globalThis, 'fetch', async (_, options) =>
    Response.json(options.method === 'POST' ? { submitted: true } : { items }))
  const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/downloads', component: {} }] })
  await router.push('/downloads')
  const queryClient = new QueryClient()
  let queue
  const { createApp } = createRenderer({ createComment: () => ({}), insert() {}, remove() {} })
  const app = createApp({ setup() { queue = provideQueue(); return () => null } })
    .use(router).use(VueQueryPlugin, { queryClient })
  app.mount({})
  t.after(() => { app.unmount(); queryClient.clear() })
  await queue.refresh()
  await queue.control(task)
  assert.equal(queue.message.value, '')
  assert.deepEqual([...queue.awaiting.keys()], ['original'])
  items = [{ ...task, state: 'Stoped' }, other]
  await queue.refresh()
  await nextTick()
  assert.equal(queue.awaiting.size, 0)
  await queue.control(other)
  assert.equal(queue.awaiting.has('second'), true)
  items = [{ ...other, identity: 'replacement' }]
  await queue.refresh()
  await nextTick()
  assert.equal(queue.awaiting.size, 0)
})
