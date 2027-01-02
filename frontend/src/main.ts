import { createApp } from 'vue'
import { createRouter, createWebHistory } from 'vue-router'
import { VueQueryPlugin } from '@tanstack/vue-query'
import App from './App.vue'
import { destinations, filmSearch, homeKey, pages, resourceHistory, recentKey, recentPages } from './pages'
import { allowed, session } from './api'
import './style.css'
import './workspace.css'

const activity = pages.find(page => page.path === '/activity')
const activityRoutes = activity
  ? [
      { path: '/activity/issues', component: activity.component },
      ...(allowed('下载管理') ? [{ path: '/downloads', component: activity.component }] : []),
    ]
  : []

// A direct link always wins. Only the same account may resume an expired session.
try {
  const back = sessionStorage.getItem('row9:return')
  sessionStorage.removeItem('row9:return')
  if (back && location.pathname === '/' && !location.search) {
    const { path, scope } = JSON.parse(back)
    const page = typeof path === 'string' ? path.split('?')[0] : ''
    if (
      scope === session.scope &&
      ([...destinations, ...activityRoutes].some(p => p.path === page) ||
        (resourceHistory.visible && /^\/resources\/[A-Za-z0-9_-]+$/.test(page)))
    )
      history.replaceState(null, '', path)
  }
} catch {}
const home = destinations.find((page) => homeKey(page.path) === session.home)
const router = createRouter({
  history: createWebHistory(),
  routes: [
    ...destinations.map(({ path, component }) => ({ path, component })),
    ...(resourceHistory.visible
      ? [{ path: '/resources/:id([A-Za-z0-9_-]+)', component: () => import('./ResourceList.vue') }]
      : []),
    ...activityRoutes,
    { path: '/', redirect: home?.path || pages[0].path },
    { path: '/:pathMatch(.*)*', component: () => import('./Unavailable.vue') },
  ],
  scrollBehavior: (to, from, saved) =>
    saved ||
    (from.path === to.path && to.path === '/downloads' && !(to.query.id && history.state?.fromQueue)
      ? false
      : to.path === filmSearch.path && from.path === to.path && from.query.q === to.query.q
        ? false
        : { top: 0 }),
})

router.beforeEach((to) => {
  if (to.path === '/discover' && to.query.tab === 'upcoming' && allowed('探索')) {
    const { days } = to.query
    return { path: '/following', query: { view: 'upcoming', days }, replace: true }
  }
  if (to.path === '/downloads' && !allowed('下载管理') && allowed('媒体整理'))
    return { path: '/files', query: { tab: 'history', from: 'activity' } }
})

router.afterEach((to, from, failed) => {
  if (failed || from.path === to.path || !destinations.some((p) => p.path === from.path)) return
  try {
    const last = [
      from.path,
      ...recentPages()
        .map((p) => p.path)
        .filter((k) => k !== from.path && k !== to.path),
    ]
    sessionStorage.setItem(recentKey, JSON.stringify(last.slice(0, 4)))
  } catch {}
})

createApp(App)
  .use(router)
  .use(VueQueryPlugin, {
    queryClientConfig: {
      defaultOptions: {
        queries: { retry: false, staleTime: 60000, refetchOnWindowFocus: false },
        mutations: { retry: false, networkMode: 'always' },
      },
    },
  })
  .mount('#app')
