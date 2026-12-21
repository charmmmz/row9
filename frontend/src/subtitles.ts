type Adjustment = {
  total: number
  changed: number
  resized: number
  min_ms: number
  max_ms: number
  segments?: { first: number; start_ms: number; offset_ms: number; count: number }[]
}

export type SubtitleSync = {
  state: 'queued' | 'running' | 'aligned' | 'synced' | 'review' | 'failed' | 'stopping' | 'stopped'
  offset_ms?: number
  adjustment?: Adjustment
  confidence?: number
  output?: string
}
export type Track = {
  label: string
  language: string
  format: string
  external: boolean
  source: string
  file: string
  default?: boolean
  forced?: boolean
  sdh?: boolean
  commentary?: boolean
  indexed?: boolean
  sync?: SubtitleSync
  sync_ticket?: string
  synced_copy?: boolean
  cue_ms?: number[]
}
export type SubtitleListing = {
  known: boolean
  tracks: Track[]
  reason: string
  chinese?: boolean | null
  sources?: string[]
}
export type Candidate = {
  candidate: string
  source?: string
  language: string
  format: string
  name: string
  release: string
  rate: string
  match: boolean
  hash_match?: boolean
  filename_match?: boolean
  video_rate?: string
  rate_mismatch?: boolean
}

export function providerName(source = 'assrt') {
  return source === 'opensubtitles' ? 'OpenSubtitles' : source === 'assrt' ? 'Assrt' : source
}

export function matchLabel(row: Candidate) {
  if (row.rate_mismatch) return '帧率不同'
  if (row.hash_match) return '文件哈希匹配'
  if (row.filename_match) return '文件名匹配'
  return row.match ? '片源规格相符' : '待核对'
}

export function matched(row: Candidate) {
  return !row.rate_mismatch && (row.hash_match || row.filename_match || row.match)
}

export function candidateSources(sources: string[], rows: Candidate[]) {
  return [...new Set([...sources, ...rows.map((row) => row.source || 'assrt')])]
}

export type Output = {
  file: string
  copy: string
  replace: string | null
  ticket: string
  can_replace: boolean
  can_sync?: boolean
}

export function syncing(track: Track) {
  return track.sync?.state === 'queued' || track.sync?.state === 'running' || track.sync?.state === 'stopping'
}

export function canSync(track: Track) {
  return track.external && !track.synced_copy && !!track.sync_ticket && !syncing(track)
}

const seconds = (ms: number) => (Math.abs(ms) / 1000).toFixed(3)

export function shiftText(ms: number) {
  if (!ms) return '未调整'
  return (ms > 0 ? '延后 ' : '提前 ') + seconds(ms) + ' 秒'
}

export function adjustmentText(sync?: SubtitleSync) {
  if (!sync) return ''
  if (sync.state === 'aligned' || sync.state === 'review') return '未调整时间轴'
  if (sync.state !== 'synced') return ''
  const change = sync.adjustment
  if (!change) return sync.offset_ms ? '整体' + shiftText(sync.offset_ms) : '无法核对调整量'
  if (!change.changed) return '时间码未变化'
  const { min_ms: low, max_ms: high, changed, total, segments, resized } = change
  const count = changed === total ? total.toLocaleString('zh-CN') : changed.toLocaleString('zh-CN') + ' / ' + total.toLocaleString('zh-CN')
  if (low === high) return '整体' + shiftText(low) + ' · ' + count + ' 条'
  const range = low < 0 && high > 0 ? shiftText(low) + '至' + shiftText(high)
    : (high > 0 ? '延后 ' : '提前 ') + seconds(high > 0 ? low : high) + '–' + seconds(high > 0 ? high : low) + ' 秒'
  const mode = resized ? '起止时间' : segments ? '分 ' + segments.length + ' 段' : '逐条'
  return mode + range + ' · ' + count + ' 条'
}

export function syncLabel(track: Track, detail = false) {
  if (track.synced_copy) return '校时版'
  if (!track.sync) return ''
  const { state, offset_ms: offset } = track.sync
  switch (state) {
    case 'queued': return '等待校准'
    case 'stopping': return '正在停止校准'
    case 'stopped': return '已停止，原字幕已保留'
    case 'running': return '正在校准时间轴'
    case 'aligned': return '时间轴已匹配'
    case 'synced':
      return '已生成校时版' + (!detail && offset ? ' · ' + shiftText(offset) : '')
    case 'review': return '匹配不确定，请核对片源'
    case 'failed': return '校准失败，原字幕已保留'
    default: return '校准状态未知'
  }
}

const languages = new Intl.DisplayNames('zh-CN', { type: 'language', fallback: 'none' })
export type Caption = Pick<Track, 'label' | 'external'> & Partial<Track>
export function language(track: Caption) {
  const code = track.language?.toLowerCase().replace('_', '-') || ''
  const script = track.file?.match(/\.(zh[-_](?:cn|tw|hk|hans|hant)|chs|cht)(?=\.)/i)?.[1]
  const value = [track.label, code, script].join(' ')
  if (/简英|簡英/.test(value)) return '简英双语'
  if (/繁英/.test(value)) return '繁英双语'
  if (/中英|雙語|双语/.test(value)) return '双语字幕'
  if (/zh[-_]cn|\bhans\b|\bchs\b|[简簡]中|简体|簡體|simplified/i.test(value)) return '简体中文'
  if (/zh[-_](tw|hk)|\bhant\b|\bcht\b|繁中|繁体|繁體|traditional/i.test(value)) return '繁体中文'
  if (['zh', 'zho', 'chi'].includes(code)) return '中文'
  if (code !== 'und' && /^[a-z]{2,3}(-[a-z]{2}|-[a-z]{4})?$/.test(code)) {
    const label = languages.of(code)
    if (label) return label
  }
  return track.file === track.label ? '语言未知' : track.label || '语言未知'
}

const mainLanguages = ['简中', '繁中', '英语', '中文', '粤语', '简英双语', '繁英双语', '双语字幕']
function shortLanguage(t: Caption) {
  const name = language(t)
  if (name === '简体中文') return '简中'
  if (name === '繁体中文') return '繁中'
  if (/粤语|粵語|Cantonese/i.test(t.label)) return '粤语'
  if (name === '中文' || name.includes('双语')) return name
  if (/^英语|^英文/.test(name) || /\benglish\b/i.test(t.label)) return '英语'
  if (name !== t.label) return name
  if (/中文|Chinese/i.test(t.label)) return '中文'
  return name.replace(/\s*-?\s*\b(PGS|SRT|ASS|SSA|VTT|SUBRIP)\b.*/i, '').trim() || '语言未知'
}

function captionFormat(t: Caption) {
  const codec = t.format || t.label.match(/\b(PGS|SRT|ASS|SSA|VTT|SUBRIP)\b/i)?.[1] || ''
  return codec
    .toUpperCase()
    .replace(/^SUBRIP$/, 'SRT')
    .replace(/^HDMV_PGS_SUBTITLE$/, 'PGS')
}

export function groupCaptions(tracks: Caption[] | null) {
  const originals = new Map<string, Caption[]>()
  const groups = new Map<string, Map<string, Set<string>>>()
  const comments = new Map<string, Set<string>>()
  for (const t of tracks || []) {
    const name = shortLanguage(t)
    const format = captionFormat(t)
    const commentary = t.commentary || /commentary|评论字幕|讲评/i.test(t.label)
    const key = (commentary ? 'comment:' : 'main:') + name
    const rows = originals.get(key) ?? []
    rows.push(t)
    originals.set(key, rows)
    if (commentary) {
      const entries = comments.get(name) || new Set<string>()
      const number = t.label.match(/commentary\s*#?(\d+)/i)?.[1]
      entries.add([format, number && '评论 ' + number].filter(Boolean).join(' · '))
      comments.set(name, entries)
      continue
    }
    const kind = [
      (t.sdh || /\bsdh\b|hearing impaired|听障/i.test(t.label)) && '听障',
      (t.forced || /\bforced\b|强制/i.test(t.label)) && '强制',
    ]
      .filter(Boolean)
      .join(' · ')
    const byKind = groups.get(name) || new Map<string, Set<string>>()
    const formats = byKind.get(kind) || new Set<string>()
    if (format) formats.add(format)
    byKind.set(kind, formats)
    groups.set(name, byKind)
  }
  const describe = (name: string) => ({
    name,
    tracks: originals.get('main:' + name)!,
    details: [...groups.get(name)!]
      .sort(([a], [b]) => a.length - b.length)
      .map(([kind, formats]) => [kind, [...formats].join(' / ')].filter(Boolean).join(' · '))
      .filter(Boolean),
  })
  const main = mainLanguages.filter((name) => groups.has(name))
  const other = [...groups.keys()].filter((name) => !mainLanguages.includes(name))
  return {
    summary:
      (main.length ? main : other).slice(0, 3).join(' · ') ||
      (comments.size ? '评论字幕' : tracks ? '未发现字幕' : '暂无信息'),
    main: main.map(describe),
    other: other.map(describe),
    comments: [...comments].map(([name, entries]) => ({ name, tracks: originals.get('comment:' + name)!, details: [...entries].filter(Boolean) })),
  }
}

export function trackNote(t: Track) {
  return [
    t.source === 'assrt' ? 'Assrt' : t.source === 'opensubtitles' ? 'OpenSubtitles' : '',
    t.default && '默认',
    t.forced && '强制字幕',
    t.sdh && '听障辅助',
  ]
    .filter(Boolean)
    .join(' · ')
}

export function filterTracks(tracks: Track[], mode: number, term: string) {
  const words = term.trim().toLowerCase().split(/\s+/)
  return tracks.filter((t) => {
    if (mode && (mode === 1) !== t.external) return false
    const name = language(t)
    const label = [
      name,
      t.language,
      t.file,
      t.label,
      t.format,
      trackNote(t),
      syncLabel(t),
      /简体|简英/.test(name) ? '简中 中文' : /繁体|繁英/.test(name) ? '繁中 中文' : '',
    ]
      .join(' ')
      .toLowerCase()
    return words.every((word) => label.includes(word))
  })
}
