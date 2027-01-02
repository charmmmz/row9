import {
  ArrowDownToLine,
  BookmarkCheck,
  CircleAlert,
  CircleArrowDown,
  CircleCheck,
  CircleHelp,
  CircleMinus,
  FileQuestion,
  Files,
  Copy,
  Clock3,
  Eye,
  FolderCheck,
  Pause,
  Plus,
  Send,
} from '@lucide/vue'
import type { Specs } from './library'
import type { Film } from './api'
import type { Download } from './api'
import { formatBytes } from './fileSize.ts'

export const status = {
  match: ['订阅找到资源', BookmarkCheck, 'saved'],
  manual: ['手动添加', Plus, ''],
  submitted: ['已提交下载', Send, 'blue'],
  running: ['下载中', ArrowDownToLine, 'blue'],
  queued: ['排队中', Clock3, ''],
  paused: ['已暂停', Pause, ''],
  awaiting: ['订阅命中', BookmarkCheck, 'saved'],
  complete: ['下载完成', CircleArrowDown, 'blue'],
  sorted: ['整理完成', FolderCheck, ''],
  indexed: ['已入库', FolderCheck, ''],
  ready: ['已入库', CircleCheck, 'green'],
  watched: ['已看完', Eye, 'green'],
  download_error: ['下载失败', CircleAlert, 'issue'],
  missing: ['未找到任务', CircleHelp, 'issue'],
  unlinked: ['下载待核对', CircleHelp, 'issue'],
  transfer_error: ['整理失败', CircleAlert, 'issue'],
  identify: ['待确认片名', FileQuestion, 'review'],
  conflict: ['入库重名', Files, 'review'],
  skipped: ['已跳过入库', CircleMinus, ''],
  handled: ['已处理', CircleCheck, ''],
  copying: ['复制中', Copy, 'blue'],
} as const
export type Stage = keyof typeof status
export type DeliveryPlan = {
  origin: string
  method?: 'link' | 'save'
  directory?: string
  destination?: string
}
export type Ticket = {
  pullEnabled?: boolean
  imported?: boolean
  personalStars?: number
  checkedAt?: number
  stars: number
  note: string
  version: number
  sentStars?: number | null
  sentAt?: number | null
  number?: number
  previous?: number
  previousStars?: number
  logo?: string
}
export type Activity = {
  ticket?: Ticket
  canHandleMissing?: boolean
  formats?: Pick<Specs, 'resolution' | 'sound' | 'carrier' | 'enhanced'> & { effect?: string }
  plan?: DeliveryPlan
  removal?: { time: number; erase: boolean }
  review?: 'identify' | 'conflict'
  torrentChoices?: { tmdbid: string; type: 'MOV' | 'TV'; title: string; year: string }[]
  origin?: string
  directory?: boolean
  delivery?: 'link' | 'save'
  watchable?: boolean
  watchUrl?: string
  item_id?: string
  media_server?: string
  runtime_minutes?: number
  tmdbid?: string
  id: number
  revision: number
  unread: boolean
  shared: boolean
  state: Stage
  title: string
  original_title?: string
  image?: string
  backdrop?: string
  year?: string
  episode?: string
  resolution?: string
  effect?: string
  client?: string
  subscription: boolean
  size?: string
  type: 'MOV' | 'TV'
  files?: string[]
  live?: { progress: number; at: number; speed: number } | null
  events: { kind: Stage; time: number; detail: string; watchable?: boolean }[]
  conflict?: { old: string; new: string; oldSize: number; newSize: number }
}
export type ReviewOutcome = {
  id: number
  title: string
  image?: string
  state: 'sorted' | 'copying' | 'skipped'
  both: boolean
}
export function reviewLabel(result: ReviewOutcome) {
  if (result.state === 'skipped') return '已跳过'
  if (result.state === 'copying') return '已提交复制'
  return result.both ? '已保留两版' : '已整理'
}
export type ReleaseAlert = { id: string; date: string; film: Film; unread: boolean }
export type Inbox = {
  ticketCount?: number
  releases?: ReleaseAlert[]
  releaseUnread?: string[]
  items: Activity[]
  history?: Activity['events']
  queueKeys?: string[]
  fallback?: boolean
  partial?: boolean
  unread: number
  issues: number
  more: boolean
  revision: number
}

export function filmRecords(pages: Inbox[] = []) {
  // The shared history accompanies only the first page. It has no task actions.
  const tasks = new Map<number, Activity>()
  for (const page of pages) {
    for (const item of page.items) if (!tasks.has(item.id)) tasks.set(item.id, item)
  }
  return { tasks: [...tasks.values()], history: pages[0]?.history ?? [] }
}
export const tabs = { all: '全部', unread: '未读', active: '进行中', watchable: '可观看', watched: '已看完', issues: '待处理' }
export type Tab = keyof typeof tabs
export function activityLabel(item: Pick<Activity, 'state' | 'delivery' | 'watchable'>) {
  if (item.state === 'ready' && item.watchable) return '可以观看'
  if (item.state === 'sorted' || (item.state === 'complete' && item.delivery !== 'save')) return '正在入库'
  return status[item.state][0]
}
export const labels: Record<string, string> = {
  pause: '暂停',
  resume: '继续',
  organize: '立即整理',
  keep: '保留两个版本',
  sync: '同步片库',
}
export const toolsLink = { path: '/downloads' }
export function task(item: Activity): Download {
  return { id: String(item.id), state: 'Downloading', name: item.title, progress: item.live?.progress }
}
export function time(seconds: number) {
  return new Date(seconds * 1000).toLocaleTimeString('zh-CN', {
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  })
}
export function day(seconds: number) {
  const stamp = new Date(seconds * 1000)
  const date = new Date()
  if (date.toDateString() === stamp.toDateString()) return '今天'
  date.setDate(date.getDate() - 1)
  if (date.toDateString() === stamp.toDateString()) return '昨天'
  return stamp.toLocaleDateString('zh-CN', { month: 'long', day: 'numeric', year: 'numeric' })
}
const eventClock = new Intl.DateTimeFormat('zh-CN', {
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
  hourCycle: 'h23',
})

export function timelineSteps(events: Activity['events'], live?: Download) {
  // The API sorts by event ID. Several transitions can share the same second.
  let lastDay = ''
  return events.map((event, index) => {
    const date = new Date(event.time * 1000)
    const stamp = day(event.time)
    const [, icon, tone] = status[event.kind]
    const label = event.kind === 'ready' && event.watchable ? '可以观看' : status[event.kind][0]
    const title =
      event.kind === 'awaiting' ? '等待开始' : index > 0 && event.kind === 'running' ? '开始下载' : label
    const detail = event.detail?.replace(/^qbittorrent$/i, 'qBittorrent')
    const dateLabel = stamp !== lastDay && stamp !== '今天' ? stamp : ''
    lastDay = stamp
    const running =
      index === 0 &&
      event.kind === 'running' &&
      live?.state === 'Downloading' &&
      !live.noprogress &&
      Number.isFinite(live.progress)
        ? live
        : undefined
    return { title, icon, tone, detail, time: eventClock.format(date), dateLabel, date, running }
  })
}
export function volume(bytes: number) {
  return formatBytes(bytes, 'activity')
}
