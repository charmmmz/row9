import {
  CalendarDays,
  Captions,
  Compass,
  History,
  Inbox,
  LibraryBig,
  Search,
  User,
  Settings,
  Activity,
  Folder,
  Layers,
  Rss,
} from '@lucide/vue'
import { allowed, session } from './api'
import type { Component } from 'vue'

export const resourceHistory = {
  name: '资源搜索与历史',
  path: '/resources',
  icon: History,
  visible: allowed('资源搜索'),
  component: () => import('./ResourceHistory.vue'),
}

type Page = {
  name: string
  path: string
  icon: Component
  visible: boolean
  component: () => Promise<{ default: Component }>
}
export const pages: Page[] = [
  {
    name: '发现',
    path: '/discover',
    icon: Compass,
    visible: allowed('探索'),
    component: () => import('./Discover.vue'),
  },
  {
    name: '日历',
    path: '/following',
    icon: CalendarDays,
    visible: allowed('订阅管理') || allowed('探索'),
    component: () => import('./Following.vue'),
  },
  {
    name: '片库',
    path: '/library',
    icon: LibraryBig,
    visible: allowed('我的媒体库'),
    component: () => import('./Library.vue'),
  },
  {
    name: '动态',
    path: '/activity',
    icon: Inbox,
    visible: allowed('下载管理') || allowed('媒体整理') || allowed('订阅管理'),
    component: () => import('./Activity.vue'),
  },
].filter((item) => item.visible)

// Search-only accounts still need a landing page.
if (!pages.length && resourceHistory.visible) pages.push(resourceHistory)
export const filmSearch = {
  name: '影视搜索',
  path: '/search',
  icon: Search,
  visible: allowed('资源搜索'),
  component: () => import('./FilmSearch.vue'),
}
export const canManage =
  session.admin || ['站点管理', '系统设置', '服务', '下载管理', '媒体整理'].some(allowed)
export const additional: Page[] = [
  {
    path: '/library/subtitles',
    name: '字幕管理',
    icon: Captions,
    visible: allowed('我的媒体库') && !!session.subtitleCenter,
    component: () => import('./SubtitleCenter.vue'),
  },
  { path: '/settings', name: '设置', icon: User, visible: true, component: () => import('./Profile.vue') },
  {
    path: '/manage',
    name: '管理与设置',
    icon: Settings,
    visible: canManage,
    component: () => import('./Management.vue'),
  },
  {
    path: '/operations',
    name: '运行与维护',
    icon: Activity,
    visible: session.admin || allowed('服务'),
    component: () => import('./Management.vue'),
  },
  {
    path: '/files',
    name: '文件与整理',
    icon: Folder,
    visible: allowed('媒体整理'),
    component: () => import('./FileManager.vue'),
  },
  {
    path: '/subscriptions',
    name: '高级订阅',
    icon: Rss,
    visible: allowed('订阅管理'),
    component: () => import('./Subscriptions.vue'),
  },
  {
    path: '/upgrade',
    name: '版本升级',
    icon: Layers,
    visible: allowed('资源搜索') && allowed('我的媒体库'),
    component: () => import('./Upgrade.vue'),
  },
]
if (!pages.length) pages.push(additional.find((p) => p.path === '/manage' && p.visible) || additional[0])
export const destinations = [
  ...pages,
  ...[filmSearch, resourceHistory, ...additional].filter((p) => p.visible && !pages.includes(p)),
]
// Saved home keys are account preferences, independent of browser URLs.
export function homeKey(path: string) {
  return path === '/settings' ? 'profile' : path.slice(1)
}
export const recentKey = 'row9:recent:' + session.scope
export function recentPages() {
  try {
    const paths = JSON.parse(sessionStorage.getItem(recentKey) || '[]')
    return Array.isArray(paths)
      ? paths.flatMap((k) => destinations.filter((p) => p.path === k)).slice(0, 4)
      : []
  } catch {
    return []
  }
}

export const shortcuts = [
  ['探索', '榜单推荐', '/discover?tab=ranking'],
  ['订阅管理', '订阅日历', '/following?calendar=1'],
  ['下载管理', '正在下载', '/downloads'],
  ['媒体整理', '手动识别', '/activity/issues'],
  ['媒体整理', '整理历史', '/files?tab=history'],
  ['媒体整理', '文件管理', '/files'],
  ['站点管理', '站点维护', '/manage?item=site'],
  ['服务', '服务', '/operations?tab=schedule'],
  ['系统设置', '下载盘设置', '/manage?item=downloader'],
  ...(session.admin
    ? [
        ['系统设置', '系统设置', '/manage?item=basic'],
        ['系统设置', '用户管理', '/manage?item=users'],
        ['系统设置', '媒体服务器', '/manage?item=mediaserver'],
      ]
    : []),
].filter(([permission]) => allowed(permission))
