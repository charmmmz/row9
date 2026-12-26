import type { Download, Film, ReleaseDates } from './api'
import type { Holdings } from './filmDetail'
import type { Preferences, Resource } from './resourceScore'

export const strategies = { score: '评分优先', seeder: '做种优先', site: '站点优先' }
export type Strategy = keyof typeof strategies
export type SelectionOptions = { order: 'seeder' | 'site'; weight: Preferences['weight'] }
export type Selection = { mode: 'score'; weight: Preferences['weight'] } | { mode: 'seeder' | 'site' }
export function selection(mode: Strategy, options: SelectionOptions): Selection {
  return mode === 'score' ? { mode, weight: options.weight } : { mode }
}
export type Rules = {
  quality: string; source: string[]; word: string; rss: string[]; search: string[]; selection?: Selection
}
export type Work = Film & {
  feature_rank?: number
  type: 'TV' | 'MOV'
  season: number
  tmdbid: string
  total?: number
  start?: number
}
export type Sub = Work & { rid: number; state: string; revision: string; rules: Rules | null }
export type RecordItem = Work & { time: string; action: string; status?: SearchStatus }
export type Board = { items: Sub[]; history: RecordItem[]; today: string }
export type Air = { n: number; date: string; name: string; region?: string; digital_date?: string }
export type Episode = Air & { state: 'have' | 'miss' | 'later' | 'job' | 'unknown'; task?: Download }
export type Part = { work: Work; ep?: Episode }
export const logs: Record<string, string> = {
  added: '新增订阅',
  edit: '修改订阅条件',
  pause: '暂停订阅',
  resume: '恢复订阅',
  cancel: '取消订阅',
  search: '开始搜索资源',
  digital_search: '数字发行日自动搜索',
  watching: '搜索结束，继续订阅',
  finished: '订阅完成',
}
export const states: Record<string, string> = {
  D: '等待搜索',
  S: '正在搜索',
  P: '订阅已暂停',
  R: '已订阅',
  F: '已完成',
}
export const labels: Record<string, string> = {
  WEB: 'WEB-DL / WebRip',
  BLURAY: '蓝光',
  REMUX: 'Remux',
  DOLBY: '杜比视界',
  '4k': '4K',
  '8k': '8K',
}
export const pad = (n: number) => String(n).padStart(2, '0')
export const seasonLabel = (w: Work) =>
  w.type === 'MOV' ? '电影' : w.season ? '第 ' + w.season + ' 季' : '剧集'
export const code = (w: Work, n: number) => 'S' + pad(w.season) + 'E' + pad(n)
export const key = (w: Work) => (w.tmdbid ? [w.type, w.tmdbid, w.season].join(':') : w.key)
export const ruleLabel = (r?: Rules | null) =>
  r
    ? [r.quality, ...r.source, r.selection ? strategies[r.selection.mode] : '']
        .filter(Boolean)
        .map((k) => labels[k] || k)
        .join(' · ') || '不限'
    : '条件只读'
export const numbers = (eps: Episode[]) => eps.map((ep) => 'E' + pad(ep.n)).join('、') || '无'
export const iso = (d: Date) => d.toISOString().slice(0, 10)
export const dayName = (d: string) => '一二三四五六日'[(new Date(d).getUTCDay() + 6) % 7]
export const shortDay = (d: string) =>
  d ? Number(d.slice(5, 7)) + ' 月 ' + Number(d.slice(8)) + ' 日' : '日期待定'
export function moveDay(day: string, delta: number, month = false) {
  const d = new Date(day)
  if (month) {
    const end = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + delta + 1, 0))
    d.setUTCMonth(d.getUTCMonth() + delta, Math.min(end.getUTCDate(), d.getUTCDate()))
  } else d.setUTCDate(d.getUTCDate() + delta)
  return iso(d)
}
export function calendarDays(day: string, month: boolean) {
  const start = month ? day.slice(0, 7) + '-01' : day
  const offset = (new Date(start).getUTCDay() + 6) % 7
  const count = month
    ? Math.ceil((offset + new Date(moveDay(moveDay(start, 1, true), -1)).getUTCDate()) / 7) * 7
    : 7
  return Array.from({ length: count }, (_, i) => moveDay(start, i - offset))
}

export function episodes(
  work: Work,
  dates: Air[],
  stock: Holdings | undefined,
  tasks: Download[] | undefined,
  today: string,
  checking: Download[] = [],
): Episode[] {
  const tv = work.type === 'TV'
  const byNumber = new Map(dates.map((air) => [air.n, air]))
  const total = tv
    ? Math.min(
        9999,
        Math.max(
          work.total || 0,
          ...byNumber.keys(),
          ...Object.keys(stock?.episodes || {})
            .map(Number)
            .filter(Number.isInteger),
        ),
      )
    : 0
  const matching = [...(tasks || []), ...checking].filter((t) => t.film_key === work.type + ':' + work.tmdbid)
  const pending = new Map<number, Download>()
  const settling = new Set<number>()
  let ambiguous = false
  for (const task of matching) {
    if (!tv) {
      if (checking.includes(task)) settling.add(0)
      else pending.set(0, task)
      continue
    }
    if (task.season && task.season !== work.season) continue
    const m = task.target?.match(/^E(\d+)(?:–(\d+))?$/)
    if (!m || !task.season || Number(m[1]) < 1 || Number(m[2] || m[1]) < Number(m[1])) {
      ambiguous = true
      continue
    }
    for (let n = Number(m[1]); n <= Math.min(total, Number(m[2] || m[1])); n++) {
      if (checking.includes(task)) settling.add(n)
      else pending.set(n, task)
    }
  }
  const rows: Episode[] = []
  for (let n = tv ? 1 : 0; n <= total; n++) {
    const air = byNumber.get(n) || { n, date: '', name: '' }
    const have = tv ? !!stock?.episodes[n]?.length : !!stock?.local
    const task = pending.get(n)
    const verified =
      stock?.complete &&
      !!tasks &&
      !ambiguous &&
      !settling.has(n) &&
      !!air.date &&
      (!tv || n >= (work.start || 1))
    const state = have ? 'have' : task ? 'job' : air.date > today ? 'later' : verified ? 'miss' : 'unknown'
    rows.push({ ...air, state, task })
  }
  return rows
}
export function pickEpisode(list: Episode[], today: string) {
  return (
    list.find((ep) => ep.date === today) ||
    list.find((ep) => ep.state === 'miss') ||
    list.find((ep) => ep.state === 'job') ||
    list.find((ep) => ep.state === 'later') ||
    list.at(-1)
  )
}
// A season label is a candidate, not a verified torrent file manifest.
export function matchesPart(row: Resource, work: Work, n: number, total: number) {
  if (String(row.tmdbid) !== work.tmdbid || (row.kind === 'ANI' ? 'TV' : row.kind) !== work.type) return false
  if (work.type === 'MOV') return !row.episode
  const parts = row.episode.match(/^S(\d{1,3})(?:\s*E(\d{1,4})(?:-E?(\d{1,4}))?)?$/i)
  if (!parts || Number(parts[1]) !== work.season) return false
  if (n) return Number(parts[2]) === n && !parts[3]
  return !parts[2] || (Number(parts[2]) === 1 && Number(parts[3]) === total)
}

export type CalendarType = 'MOV' | 'TV' | 'all'
export const releaseMarkets: Record<string, string> = {
  US: '美国', CN: '中国大陆', HK: '中国香港', TW: '中国台湾', JP: '日本', GB: '英国', GLOBAL: '全球',
}
export const releaseRanges = [7, 14, 30, 45, 60, 90]
export const releaseFormats = ['影院上映', '数字发行', '实体发行']
export type SearchStatus = 'searching' | 'matched' | 'unmatched' | 'failed'
export type CalendarFeed = {
  today: string
  canRefresh?: boolean
  start?: string
  end?: string
  updated?: string
  nextUpdate?: string
  stale?: boolean
  schedules: Record<string, Air[]>
  events: (Work & Air)[]
  releases?: Record<string, ReleaseDates>
  searches: { tmdbid: string; date: string; status: SearchStatus }[]
  partial: boolean
  pending: boolean
}

export function calendarRefreshMessage(feed: CalendarFeed, previous?: string) {
  if (!feed.updated || feed.updated === previous) return '日历未更新，请稍后重试'
  return feed.partial ? '日历已刷新，部分排期未能更新' : '日历已刷新'
}

export type CalendarEvent = {
  id: string
  work: Work
  ep: Air
  sub?: Sub
  status?: SearchStatus
  state?: Episode['state']
}
export const releaseStatus: Record<SearchStatus, string> = {
  searching: '正在自动搜索',
  matched: '自动搜索已匹配',
  unmatched: '暂无匹配资源',
  failed: '自动搜索失败',
}

// The film's subscription button already reports an active subscription.
export function releaseDetailStatus(status = '', paused?: boolean) {
  if (status && status !== '已订阅' && status !== '订阅已暂停') return status
  return (paused ?? (status === '订阅已暂停')) ? '订阅已暂停' : ''
}

export function calendarFeature(rows: CalendarEvent[]) {
  let best: CalendarEvent | undefined
  for (const row of rows) {
    if (!row.work.backdrop) continue
    if (!best || (row.work.feature_rank ?? Infinity) < (best.work.feature_rank ?? Infinity)) best = row
  }
  return best
}

export function releaseLabel(date: string, today: string, format: string) {
  const days = (Date.parse(date) - Date.parse(today)) / 86400000
  if (!Number.isFinite(days)) return ''
  if (days < 0) return format === '影院上映' ? '已上映' : '已发行'
  return days === 0 ? '今天' : days === 1 ? '明天' : days + ' 天后'
}

export function digitalReleaseHint(dates: ReleaseDates, today: string) {
  const day = dates.GLOBAL?.['数字发行']
  if (!day) return '数字发行日期待定'
  const date = day.slice(0, 4) === today.slice(0, 4) ? shortDay(day).replaceAll(' ', '') : day
  return '全球最早数字发行 ' + date + ' · ' + releaseLabel(day, today, '数字发行')
}

export function releasePhase(dates: ReleaseDates, region: string, today: string) {
  const local = dates[region] || {}
  // Prefer digital when two formats arrive on the same day.
  const next = ['数字发行', '影院上映', '实体发行']
    .filter(name => local[name] >= today)
    .sort((a, b) => local[a].localeCompare(local[b]))[0]
  if (next) {
    const day = local[next]
    return { name: next, day, countdown: releaseLabel(day, today, next) }
  }
  if (!local['数字发行'] && !local['实体发行'] &&
      (local['影院上映'] || dates.GLOBAL?.['数字发行'] >= today)) {
    return { name: '数字发行', day: undefined, countdown: '' }
  }
}

export function hasReleaseDates(dates: ReleaseDates) {
  return Object.values(dates).some(market => releaseFormats.some(name => !!market[name]))
}

export function releaseTimeline(dates: ReleaseDates, region: string, today: string) {
  const local = dates[region] || {}
  const digital = dates.GLOBAL?.['数字发行']
  return {
    global: digital && digital !== local['数字发行'] ? digital : undefined,
    digital,
    points: releaseFormats.map(name => {
      const day = local[name]
      const year = day?.slice(0, 4)
      return {
        name, day,
        year: year && year !== today.slice(0, 4) ? year : '',
        countdown: name === '数字发行' && day >= today ? releaseLabel(day, today, name) : '',
      }
    }),
  }
}

export function logLabel(record: RecordItem) {
  const outcomes = { searching: '搜索中', matched: '已匹配', unmatched: '暂无匹配', failed: '搜索失败' }
  return [logs[record.action], record.status && outcomes[record.status]].filter(Boolean).join(' · ')
}

// A subscribed season wins over the public list, including any corrected air date.
export function calendarEvents(
  catalog: CalendarFeed | undefined,
  scheduled: { work: Sub; ep: Episode }[],
  items: Sub[],
  kind: CalendarType,
  only: boolean,
  region = 'GLOBAL',
  format = '',
) {
  const merged = new Map<string, CalendarEvent>()
  const subs = new Map(items.map((s) => [key(s), s]))
  const searches = new Map(catalog?.searches.map((s) => [s.tmdbid + ':' + s.date, s.status]))
  const states = new Map(scheduled.map(({ work, ep }) => [key(work) + ':' + ep.n, ep.state]))
  function add(work: Work, ep: Air) {
    const sub = subs.get(key(work))
    if (!ep.date || (only && !sub) || (kind !== 'all' && kind !== work.type)) return
    if (sub && work.type === 'TV' && ep.n < (sub.start || 1)) return
    const movie = work.type === 'MOV'
    const name = ep.name || '数字发行'
    if (movie && ((ep.region || 'GLOBAL') !== region || (format && name !== format))) return
    const part = key(work) + ':' + ep.n
    const id = movie ? [part, region, name, ep.date].join(':') : part
    const previous = merged.get(id)?.work
    const status = movie && name === '数字发行' && (!ep.digital_date || ep.digital_date === ep.date)
      ? searches.get(work.tmdbid + ':' + ep.date) : undefined
    const state = work.local || previous?.local ? 'have' : states.get(part)
    merged.set(id, {
      id, ep, sub, state, status,
      work: {
        ...previous,
        ...work,
        backdrop: previous?.backdrop || work.backdrop,
        image: work.image || previous?.image,
      },
    })
  }
  for (const work of catalog?.events || []) add(work, work)
  for (const { work, ep } of scheduled) add(work, ep)
  return [...merged.values()].sort((a, b) =>
    a.ep.date.localeCompare(b.ep.date) ||
    Number(!!b.sub) - Number(!!a.sub) ||
    a.work.type.localeCompare(b.work.type) ||
    (key(a.work) === key(b.work) ? a.ep.n - b.ep.n : 0),
  )
}
