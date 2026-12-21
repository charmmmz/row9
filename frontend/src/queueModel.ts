import type { DownloadDisk, Job } from './queue'

export function diskUsage(disk?: DownloadDisk) {
  const { used, total } = disk ?? {}
  // Reserved space can make total - free larger than the actual used bytes.
  if (used == null || total == null || !Number.isFinite(used) || !Number.isFinite(total) ||
      total <= 0 || used < 0 || used > total) return
  return { used, total, percent: (100 * used) / total }
}

// The iOS queue excludes finished transfers. A linked issue already has an inbox row.
export function extraQueueIssues(rows: Job[]) {
  const seen = new Set<string>()
  return rows.filter(job => {
    const id = job.identity || job.id
    if (job.complete || seen.has(id)) return false
    seen.add(id)
    return job.state === 'Error' && !job.issue
  })
}

export function matchesQueueJob(job: Job, title: string, word: string, keys: ReadonlySet<string>) {
  return !word || (!!job.type && !!job.tmdbid && keys.has(job.type + ':' + job.tmdbid)) ||
    [title, job.name, job.site, job.year, job.episode, job.client].join(' ').toLowerCase().includes(word.toLowerCase())
}

type Transfer = Pick<Job, 'size' | 'progress' | 'noprogress'>

export function queueProgress(running: Transfer[]) {
  let total = 0
  let done = 0
  for (const { size, progress, noprogress } of running) {
    if (noprogress || !Number.isFinite(size) || size <= 0 || progress == null || !Number.isFinite(progress))
      continue
    total += size
    done += size * Math.max(0, Math.min(100, progress))
  }
  return total ? Math.round((done / total) * 10) / 10 : undefined
}

export const scheduleLabels = {
  'force-start': '强制开始',
  'cancel-force': '取消强制开始',
  'start-now': '立即开始（跳过排队）',
  'priority-top': '移到队首',
  'priority-up': '上移一位',
  'priority-down': '下移一位',
  'priority-bottom': '移到队尾',
}
export type ScheduleAction = keyof typeof scheduleLabels

export function scheduleActions(job: Job) {
  if (job.nomenu || !job.identity || job.complete || ['Error', 'Checking'].includes(job.state)) return []
  return (Object.keys(scheduleLabels) as ScheduleAction[]).filter(key => job.controls?.includes(key))
}

export type SortKey = 'progress' | 'down' | 'up' | 'size' | 'added' | 'queuePosition'
export type QueueOrder = { key: SortKey | ''; ascending: boolean }

function sortValue(row: Job, key: SortKey) {
  const value = row[key]
  if (value == null || !Number.isFinite(value) || value < 0) return
  if (key === 'progress' && row.noprogress) return
  if ((key === 'added' || key === 'size' || key === 'queuePosition') && !value) return
  return value
}

export function sortJobs(rows: Job[], { key, ascending }: QueueOrder) {
  if (!key) return rows
  return [...rows].sort((a, b) => {
    const left = sortValue(a, key)
    const right = sortValue(b, key)
    // Unknown values stay last in either direction. Ties keep the downloader's order.
    if (left == null || right == null) return Number(left == null) - Number(right == null)
    return ascending ? left - right : right - left
  })
}

type Row = { id: string; added?: number }
export function selectedRow<T extends Row>(rows: T[], id: string, added?: string) {
  if (!id) return rows[0]
  return rows.find((row) => row.id === id && (!added || String(row.added) === added))
}

export const queuePage = 30
export function revealRow(index: number, limit: number) {
  return Math.max(limit, Math.ceil((index + 1) / queuePage) * queuePage)
}
export type TransferSample = { at: number; down: number; up: number; breakBefore?: boolean }
export const windowMs = 60_000

export function ratePaths(samples: TransferSample[], now: number) {
  const start = now - windowMs
  const rows = samples.filter((v) => v.at >= start && v.at <= now)
  const peak = Math.max(1, ...rows.map((v) => Math.max(v.down, v.up)))
  const path = (key: 'down' | 'up') =>
    rows
      .map((sample, i) => {
        // Each 3 s queue refresh is one observation. Never bridge a failed poll or a sleeping tab.
        const separate = !i || sample.breakBefore || sample.at - rows[i - 1].at > 6000
        const x = ((sample.at - start) * 360) / windowMs
        const y = 55 - (Math.max(0, sample[key]) * 50) / peak
        return (separate ? 'M' : 'L') + x.toFixed(1) + ' ' + y.toFixed(1)
      })
      .join(' ')
  return { down: path('down'), up: path('up') }
}
