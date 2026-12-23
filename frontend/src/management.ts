import { Activity, Download, Globe, LibraryBig, User } from '@lucide/vue'
import { computed, ref } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { allowed, request, session } from './api'
import { reloadViewing, takeViewingWarning } from './viewingNotices'

export const tabs = {
  overview: '概览',
  logs: '日志',
  activity: '活动',
  messages: '消息',
  schedule: '调度',
  backups: '备份',
}
export type Tab = keyof typeof tabs
export type Setting = {
  id: string
  title: string
  description: string
  permission?: string
  tab?: Tab
}
function setting(id: string, title: string, description: string, permission?: string): Setting {
  return { id, title, description, permission }
}
function tool(tab: Tab, title: string, description: string): Setting {
  return { id: tab, title, description, tab, permission: tab === 'schedule' ? '服务' : undefined }
}
const sites = '站点管理',
  system = '系统设置'
export const groups = [
  {
    title: '站点',
    icon: Globe,
    items: [
      setting('site', '站点维护', '订阅状态、优先级和连接检查', sites),
      setting('statistics', '站点统计', '上传、下载与分享率', sites),
      setting('brushtask', '刷流任务', '种子筛选与运行时段', sites),
      setting('sitelist', '站点资源', '按站点浏览最新资源', sites),
      setting('userdownloader', '自定义下载器', '刷流任务使用的下载器', sites),
    ],
  },
  {
    title: '下载与规则',
    icon: Download,
    items: [
      setting('downloader', '下载器与下载盘', 'qBittorrent、Transmission 和下载目录', system),
      setting('downloaddir', '下载目录', '按媒体类型、分类选择下载路径和容器目录'),
      setting('disks', '下载盘映射', 'qBittorrent 下载路径与本地路径'),
      setting('groups', '过滤规则组', '规则分组与导入'),
      setting('download_setting', '下载设置', '默认下载器和下载行为', system),
      setting('indexer', '索引器', session.admin ? 'Jackett、Prowlarr、内置索引器与 TRAWL 服务' : 'Jackett 与其他索引源', system),
      setting('filterrule', '过滤规则', '包含、排除、优先级和测试', system),
      setting('torrent_remove', '自动删种', '分享率、做种时长和保留条件', '下载管理'),
    ],
  },
  {
    title: '媒体与整理',
    icon: LibraryBig,
    items: [
      setting('library', '媒体库目录', '电影、剧集和动漫目录', system),
      setting('directorysync', '目录同步', '目录监控和整理方式', system),
      setting('customwords', '自定义识别词', '替换、排除和测试识别', system),
      setting('mediaserver', '媒体服务器', 'Jellyfin、Emby、Plex 与 CloudDrive'),
      setting('subtitle', '字幕设置', '入库自动校准、批量校准和字幕服务', system),
      setting('tmdbcache', 'TMDB 缓存', '查询和清理缓存', '媒体整理'),
    ],
  },
  {
    title: '账号与集成',
    icon: User,
    items: [
      setting('basic', '基础设置', '服务器访问、网络、工具权限预览和个人首页'),
      setting('users', '用户与权限', '分配观看账号、功能权限'),
      setting('notification', '消息通知', '渠道配置和测试通知', system),
      setting('douban', '豆瓣', session.admin ? '豆瓣账号及同步范围' : '查看同步间隔', system),
      setting('trakt', 'Trakt', '设备授权和推荐'),
      setting('mdblist', 'MDBList', session.admin ? '评分来源和访问密钥' : '查看评分来源配置状态', system),
    ],
  },
  {
    title: '服务与工具',
    icon: Activity,
    items: [
      session.admin
        ? tool('schedule', '服务调度', '执行周期和手动执行')
        : tool('schedule', '服务检查', '检查已配置的媒体服务器、下载器和索引器连接'),
      tool('messages', '消息中心', '查看服务通知'),
      tool('logs', '运行日志', '按等级筛选和检索'),
      tool('backups', '备份与恢复', '创建本地备份和恢复预览'),
    ],
  },
]
  .map((g) => ({
    ...g,
    items: g.items.filter((i) => session.admin || (i.permission && allowed(i.permission))),
  }))
  .filter((g) => g.items.length)

export type Entry = {
  id?: string | number
  name: string
  detail: string
  value: string
  version?: string
  level?: string
  enabled?: boolean
  priority?: string
  include?: string
  exclude?: string
  group?: string
  rename?: boolean
  size?: number
  seeds?: number
  up?: number
  down?: number
  target?: string
  pageUrl?: string
  downloadable?: boolean
  series?: { date: string; up: number | null; down: number | null }[]
  today?: { up: number | null; down: number | null }
  tmdb?: number | string
  original?: string
}
type Data = {
  scheduled?: boolean
  platform?: string
  version?: string
  restart?: boolean
  rows?: Entry[]
  sites?: { id: string; name: string }[]
  groups?: { id: string; name: string; default: boolean }[]
  choices?: Record<string, string>
  kind?: string
  server?: string
  connected?: boolean
  configured?: boolean
  count?: number
  storage?: {
    unavailable?: boolean
    version?: string
    active?: string
    disks?: { name: string; free: number | null }[]
  }
  services?: Entry[]
  disks?: { path: string; kinds: string[]; used: number; total: number; free: number }[]
  counts?: Record<string, string | number | null>
  unavailable?: string[]
  interval?: number | string
  container?: boolean
}
type Reply = {
  message: string
  ticket?: string
  target?: string
  code?: string
  files?: string[]
  checksum?: string
}
export type Action = { title: string; description: string; action: string; body?: Record<string, unknown> }
export function useManagement(section: string, query = ref(''), pause = ref(false), enabled = ref(true)) {
  const { data, isPending, error, refetch, isFetching } = useQuery({
    queryKey: computed(() => ['management', session.scope, section, query.value] as const),
    queryFn: ({ signal, queryKey }) => request<Data>('manage/' + section + queryKey[3], signal),
    enabled,
    refetchInterval: computed(() => (section === 'logs' && !pause.value ? 5000 : (false as const))),
    refetchOnWindowFocus: false,
    staleTime: 0,
    gcTime: 0,
    retry: false,
  })
  const rows = computed(() => data.value?.rows || [])
  const pending = ref(false),
    result = ref<Reply>(),
    failure = ref(''),
    confirm = ref<Action>()
  if (section === 'users') {
    const warning = takeViewingWarning()
    if (warning) result.value = { message: warning }
  }
  async function run(task: Action | undefined = confirm.value) {
    if (!task || pending.value) return
    pending.value = true
    failure.value = ''
    result.value = undefined
    confirm.value = undefined
    try {
      const body = { ...task.body, action: task.action, confirm: true }
      if (task.action === 'assign') {
        const { warning } = await request<{ warning?: string }>('viewing/assign', undefined, task.body)
        result.value = { message: ['已更新观看账号', warning].filter(Boolean).join('。') }
        if (task.body?.account === rows.value[0]?.id) reloadViewing(warning)
      } else if (task.action === 'download') {
        await downloadBackup(body)
        result.value = { message: '已交给浏览器下载，请妥善保管备份。' }
      } else result.value = await request<Reply>('manage/' + section, undefined, body)
      if (
        !['test', 'verify', 'download', 'authorize', 'version', 'restart'].includes(task.action) ||
        (section === 'trakt' && task.action === 'verify')
      )
        await refetch()
      return result.value
    } catch (e) {
      failure.value = e instanceof Error ? e.message : '操作失败，请重试'
    } finally {
      pending.value = false
    }
  }
  return { data, isPending, error, refetch, isFetching, rows, pending, result, failure, confirm, run }
}

async function downloadBackup(body: Record<string, unknown>) {
  const response = await fetch('/api/web/manage/backups', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json', 'X-UI-CSRF': session.csrf },
    body: JSON.stringify(body),
  })
  if (response.status === 401) window.dispatchEvent(new Event('row9:expired'))
  if (!response.ok || !response.headers.get('content-type')?.includes('application/zip'))
    throw new Error('无法下载，请刷新页面后重新检查备份。')
  const url = URL.createObjectURL(await response.blob())
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = String(body.id)
  anchor.click()
  window.setTimeout(() => URL.revokeObjectURL(url), 60000)
}
