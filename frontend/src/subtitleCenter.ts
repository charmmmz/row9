import type { Edition, ShelfItem } from './library'
import type { Holdings } from './filmDetail'
import type { Track } from './subtitles'

export const sections = { issues: '待处理', all: '全部字幕', tasks: '任务记录' }
export const filters = {
  issues: { missing: '缺少中文', review: '待核对', failed: '校准失败' },
  all: { external: '外挂', internal: '内嵌', copy: '校时版' },
  tasks: { active: '进行中', review: '待核对', failed: '失败', done: '已完成' },
}
export const states = {
  missing: '缺少中文', review: '待核对', failed: '校准失败', ready: '未校准', external: '外挂字幕',
  unknown: '尚未探测', internal: '内嵌字幕', copy: '校时版', queued: '排队中', running: '校准中',
  aligned: '已对齐', synced: '已校准', saved: '已下载',
  stopping: '停止中', stopped: '已停止',
}
export type CenterTab = keyof typeof sections
export type FileEntry = {
  id: string
  version: Pick<Edition, 'file_key' | 'item_id' | 'file' | 'resolution' | 'size' | 'source' | 'sound' | 'carrier' | 'enhanced' | 'effect'>
  season: number
  episode: number
  state: keyof typeof states
  track: Track | null
  writable: boolean
  time?: number
  stop?: string
}
export type CenterRow = {
  id: string
  film: Pick<ShelfItem, 'key' | 'type' | 'title' | 'original_title' | 'tmdbid' | 'year' | 'item_id' | 'image' | 'media_server' | 'local'>
  entries: FileEntry[]
  others: FileEntry[]
}
export type CenterPage = {
  items: CenterRow[]
  issues: number
  counts: Record<string, number>
  formats: string[]
  languages: string[]
  sources: string[]
  total: number
  pages: number
  page: number
  scanning: boolean
  indexed?: boolean
  updating?: boolean
  checked: number
  expected: number
  skipped: number
  warning: string
  active: boolean
  engine: boolean
}

export function inventoryInterval(data?: Pick<CenterPage, 'scanning' | 'updating' | 'active'>, tasks = false) {
  if (data?.scanning || data?.updating) return 1800
  if (data?.active) return 5000
  return tasks ? 15000 : 30000
}

export function inventoryLabel(data?: Pick<CenterPage, 'indexed' | 'scanning' | 'checked' | 'expected'>) {
  if (!data?.scanning) return '正在读取片库字幕'
  const label = data.indexed === false ? '正在建立字幕索引' : '正在核对片库'
  return data.expected ? label + ' ' + data.checked + ' / ' + data.expected : label
}
export type Selected = { film: CenterRow['film']; entry: FileEntry }

// A group may include copies from different library items. Artwork belongs to
// the selected owner, while two episodes of the same series share a cover.
export function subtitleCover({ film, entry }: Selected) {
  const owner = entry.version.item_id || film.item_id
  const key = JSON.stringify([film.media_server, film.type, film.key, film.tmdbid, owner])
  if (!owner || owner === film.item_id) return { key, film }
  const image = '/mediaserver/image?item_id=' + encodeURIComponent(owner) + '&image_type=Primary'
  return { key, film: { ...film, item_id: owner, image } }
}

export function subtitleEdition(entry: FileEntry, stock?: Holdings) {
  const { file_key, item_id } = entry.version
  if (!file_key || !item_id) return
  const versions = entry.episode ? stock?.episodes[entry.episode] : stock?.versions
  return versions?.find(v => v.file_key === file_key && v.item_id === item_id)
}
export const operations = { fill: '补全中文', sync: '校准', retry: '重试', duplicates: '检查重复', stop: '停止' }
export type Operation = keyof typeof operations
export function episodeName(e: FileEntry) {
  return e.episode ? 'S' + String(e.season).padStart(2, '0') + 'E' + String(e.episode).padStart(2, '0') : ''
}
export function actionable(e: FileEntry, op: Operation, engine: boolean) {
  if (!e.writable || e.state === 'saved') return false
  if (op === 'stop') return !!e.stop && ['queued', 'running'].includes(e.state)
  if (op === 'fill') return e.state === 'missing'
  if (!e.track?.external || e.state === 'missing') return false
  if (op === 'duplicates') return true
  return engine && (op === 'retry' ? e.state === 'failed' : ['failed', 'review', 'ready', 'stopped'].includes(e.state))
}
export function targets(rows: Selected[], op: Operation, engine: boolean) {
  const unique = new Map<string, Selected>()
  for (const item of rows) {
    if (!actionable(item.entry, op, engine)) continue
    const id = op === 'duplicates' ? item.entry.version.file_key : item.entry.id
    if (id) unique.set(id, item)
  }
  return [...unique.values()]
}
export function batchRequest({ film, entry }: Selected, task: Operation, source: string, auto: boolean) {
  return {
    kind: film.type, item: entry.version.item_id, mid: String(film.tmdbid || 'local'), key: entry.version.file_key,
    season: entry.season, episode: entry.episode, selection: task === 'stop' ? entry.stop : entry.id, task, source, auto, confirmed: true,
  }
}
