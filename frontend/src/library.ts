import type { Film } from './api'
import type { AudioTrack, Holdings, StreamField, Version } from './filmDetail'

export const formats = {
  vision: ['Dolby Vision', '杜比视界'],
  atmos: ['Dolby Atmos', '杜比全景声'],
  plus: ['HDR10+', '动态元数据'],
  dtsx: ['DTS:X', '沉浸式音效'],
  hdr: ['HDR10', '静态元数据'],
  ma: ['DTS-HD MA', '无损音频'],
  uhd: ['4K UHD', '3840 × 2160'],
  fhd: ['FHD', '1080p'],
  hd: ['HD', '720p'],
  sd: ['SD', '480p / 576p'],
  thd: ['Dolby TrueHD', '无损音频'],
  imax: ['IMAX Enhanced', '增强影音格式'],
  dd: ['Dolby Digital', '杜比数字'],
  ddp: ['Dolby Digital Plus', '增强型杜比数字'],
  thdatmos: ['Dolby TrueHD + Atmos', 'TrueHD 全景声'],
  ddpatmos: ['Dolby Digital Plus + Atmos', 'Digital Plus 全景声'],
} as const
export type Mark = keyof typeof formats
export const formatGroups = {
  画面: ['uhd', 'fhd', 'hd', 'sd', 'vision', 'hdr', 'plus', 'imax'],
  声音: ['atmos', 'thd', 'dtsx', 'dd', 'ddp', 'ma'],
  全景声组合: ['thdatmos', 'ddpatmos'],
} as const satisfies Record<string, readonly Mark[]>
export type Specs = {
  resolution?: string
  effect?: 'vision' | 'hdr' | 'plus' | 'sdr' | ''
  sound?: Mark | ''
  carrier?: Mark | ''
  enhanced?: boolean
  chinese?: boolean | null
  lossless_surround?: boolean | null
  source?: string
  size?: string
}
export type Choice = Specs & Pick<Version, 'item_id' | 'file_key'> & { season: number; episode: number; count: number }
export type ShelfItem = Film & { type: 'MOV' | 'TV'; seasons: Record<string, number>; choices: Choice[] }
export type Shelf = { items: ShelfItem[]; server: string; needsIndex: boolean }
export type Edition = Version & Specs & { languages?: string[] }

export function editionSource(file: Edition) {
  const source = file.source?.trim()
  return source && !['未知', '未标注', 'unknown'].includes(source.toLowerCase()) ? source : ''
}

export function editionSummary(file: Edition) {
  return [editionSource(file), file.codec, file.size].filter(Boolean).join(' · ')
}

export function movieEdition(file: Edition, index: number, multiple: boolean) {
  return {
    title: file.cut?.label || (multiple ? '版本 ' + (index + 1) : '电影文件'),
    version: file.cut?.name,
    description: [multiple && file.resolution, editionSource(file)].filter(Boolean).join(' · '),
  }
}

export function originalNameParts(file: Edition) {
  const name = file.original_file || ''
  const marker = file.cut?.matched
  const start = marker ? name.lastIndexOf(marker) : -1
  if (!marker || start < 0) return { before: name }
  return { before: name.slice(0, start), marker, after: name.slice(start + marker.length) }
}

export function editionIndex(versions: Version[], selection?: Film['initialVersion']) {
  const { fileKey, index = 0 } = selection ?? {}
  if (fileKey) return Math.max(0, versions.findIndex(v => v.file_key === fileKey))
  return versions[index] ? index : 0
}

// Discovery and search can group several library copies under one title.
// Only the selected file identifies the movie or series that owns its subtitles.
export function editionSubtitles(film: Film, stock: Holdings | undefined, file: Version | undefined,
  season: number, episode: number) {
  if (!stock?.local || !['jellyfin', 'emby'].includes(stock.media_server || stock.server)) return
  if (!file?.item_id || !/^[a-zA-Z0-9-]{1,128}$/.test(file.item_id) || !/^[a-f0-9]{64}$/.test(file.file_key || '')) return
  const type = film.type || 'MOV'
  if (type === 'TV') {
    if (!Number.isInteger(season) || season < 1 || season > 999 ||
        !Number.isInteger(episode) || episode < 1 || episode > 9999) return
  } else {
    season = episode = 0
  }
  const id = String(film.tmdbid || '')
  const tmdbid = /^[1-9]\d{0,15}$/.test(id) ? id : 'local'
  return {
    key: [type, tmdbid, file.item_id, season, episode, file.file_key].join(':'),
    film: { type, tmdbid, item_id: file.item_id },
    version: file, season, episode,
  }
}

export type EditionTarget = NonNullable<ReturnType<typeof editionSubtitles>>

export function upgradeLocation(key: string, season?: number, episode?: number, file?: Pick<Version, 'item_id' | 'file_key'>) {
  const pin = file?.item_id && file.file_key ? { item: file.item_id, file: file.file_key } : {}
  return { path: '/upgrade', query: { key, season: season || undefined, episode: episode || undefined, ...pin } }
}

export function removalNotice(refreshed: boolean) {
  return refreshed ? '已删除所选视频，片库同步可能稍有延迟。' : '已删除所选视频，请手动刷新媒体服务器的片库。'
}

export function upgradeIndex(versions: Version[], item: unknown, key: unknown) {
  if (item === undefined && key === undefined) return 0
  if (typeof item !== 'string' || !item || typeof key !== 'string' || !key) return -1
  return versions.findIndex(v => v.item_id === item && v.file_key === key)
}

export function withoutEdition(stock: Holdings, target: EditionTarget) {
  const { episode, film, version } = target
  const files = episode ? stock.episodes[episode] : stock.versions
  if (!files) return stock
  const remaining = files.filter(v => v.item_id !== film.item_id || v.file_key !== version.file_key)
  if (remaining.length === files.length) return stock
  if (!episode) return { ...stock, versions: remaining, local: !!remaining.length, url: remaining[0]?.url || '' }
  const episodes = { ...stock.episodes }
  if (remaining.length) episodes[episode] = remaining
  else delete episodes[episode]
  return { ...stock, episodes }
}

export type Filters = { resolution: string; effect: string; copies: boolean; lossless: boolean; subtitles: string }
export const emptyFilters = (): Filters => ({ resolution: '', effect: '', copies: false, lossless: false, subtitles: '' })
export const types = { all: '全部', MOV: '电影', TV: '剧集' }
export type Kind = keyof typeof types
export const sorts = ['最近入库', '上映年份', '按片名']
export const effects = { vision: '杜比视界', hdr: 'HDR10', plus: 'HDR10+', sdr: 'SDR' }
export const fileChoices = { yes: '有中文字幕', no: '无中文字幕' }
export const filterCount = (filters: Filters) => Object.values(filters).filter(Boolean).length

export function matches(v: Specs, count: number, filters: Filters) {
  return (
    (!filters.resolution || v.resolution === filters.resolution) &&
    (!filters.effect || v.effect === filters.effect) &&
    (!filters.copies || count > 1) &&
    (!filters.lossless || v.lossless_surround === true) &&
    (!filters.subtitles || v.chinese === (filters.subtitles === 'yes'))
  )
}
export function pick(item: ShelfItem, filters: Filters) {
  return item.choices?.find((v) => matches(v, v.count, filters))
}
export function subset(items: ShelfItem[], keyword: string, filters: Filters) {
  const q = keyword.trim().toLowerCase()
  const filtered = filterCount(filters) > 0
  return items.filter(
    (item) =>
      (!q ||
        [item.title, item.original_title, item.year].some((v) =>
          String(v ?? '')
            .toLowerCase()
            .includes(q),
        )) &&
      (!filtered || !!pick(item, filters)),
  )
}
export function order(items: ShelfItem[], kind: Kind, sort: number) {
  const rows = items.filter((item) => kind === 'all' || item.type === kind)
  if (sort === 1) rows.sort((a, b) => (Number(b.year) || 0) - (Number(a.year) || 0))
  if (sort === 2) rows.sort((a, b) => a.title.localeCompare(b.title, 'zh-CN', { numeric: true }))
  return rows
}

export const markName = (mark?: Mark | '') => (mark ? formats[mark][0] : '')
export function audioMark({ sound, carrier }: Pick<Specs, 'sound' | 'carrier'>): Mark | undefined {
  if (sound === 'atmos' && carrier === 'thd') return 'thdatmos'
  if (sound === 'atmos' && carrier === 'ddp') return 'ddpatmos'
  return sound || carrier || undefined
}

type ListSpecs = Pick<Specs, 'resolution' | 'sound' | 'carrier' | 'enhanced'> & {
  effect?: string
  inferred?: string[]
}
type PictureBadge = { mark: Mark; text?: never } | { text: string; mark?: never }
export type ListFormats = { picture: PictureBadge[]; audio?: Mark; codec?: string; channels?: string; label: string }

const resolutionMarks = new Map<string, Mark>([
  ['4k', 'uhd'], ['2160p', 'uhd'], ['1080p', 'fhd'], ['720p', 'hd'], ['576p', 'sd'], ['480p', 'sd'],
  ['fhd', 'fhd'], ['hd', 'hd'], ['sd', 'sd'],
])
const resolutionMark = (value?: string) => resolutionMarks.get(value?.trim().toLowerCase() ?? '')

// Search returns display names, while the shelf returns the short effect codes.
const rangeMarks = new Map<string, Mark>([
  ['vision', 'vision'], ['dv', 'vision'], ['dolby vision', 'vision'],
  ['hdr', 'hdr'], ['hdr10', 'hdr'], ['plus', 'plus'], ['hdr10+', 'plus'],
])

export function listFormats(spec?: ListSpecs, layout: 'list' | 'poster' = 'list'): ListFormats | undefined {
  if (!spec) return
  const picture: PictureBadge[] = []
  const resolution = resolutionMark(spec.resolution)
  if (resolution) picture.push({ mark: resolution })
  else if (spec.resolution) picture.push({ text: spec.resolution })
  const effect = spec.effect?.toLowerCase()
  const range = effect && rangeMarks.get(effect)
  if (range) picture.push({ mark: range })
  else if (layout === 'list' && spec.effect) picture.push({ text: effect === 'sdr' ? 'SDR' : spec.effect })
  // A poster has room for one picture mark alongside the resolution.
  if (spec.enhanced && (layout === 'list' || !range)) picture.push({ mark: 'imax' })
  const audio = spec.inferred?.includes('audio') ? undefined : audioMark(spec)
  if (!picture.length && !audio) return
  const names = picture.map(b => b.mark ? markName(b.mark) : b.text)
  if (audio) names.push(markName(audio))
  return { picture, audio, label: names.join(' · ') }
}

// A release can advertise several audio formats. Only an exact single entry can
// form a combined logo. Preserve multiple formats and generic HDR verbatim.
const releaseSounds = new Map<string, Mark>([
  ['TrueHD Atmos', 'thdatmos'], ['DD+ Atmos', 'ddpatmos'], ['Dolby Atmos', 'atmos'],
  ['TrueHD', 'thd'], ['DD+', 'ddp'], ['Dolby Digital', 'dd'], ['DTS:X', 'dtsx'], ['DTS-HD MA', 'ma'],
])
type ReleaseSpecs = { res?: string; hdr?: string; audio?: string }
export function releaseFormats(spec: ReleaseSpecs): ListFormats | undefined {
  const known = (s?: string) => s && s !== '未知' && s !== '未标注' ? s : undefined
  const resolution = known(spec.res)
  const hdr = known(spec.hdr)
  const picture = listFormats({ resolution })?.picture ?? []
  for (const value of hdr?.split(' / ') ?? []) {
    const mark = value.toUpperCase() === 'HDR' ? undefined : rangeMarks.get(value.toLowerCase())
    picture.push(mark ? { mark } : { text: value })
  }
  const track = known(spec.audio)
  const parts = track?.match(/^([^/]+?) (\d+\.\d(?:\.\d)?)$/)
  const format = parts?.[1] || track
  const channels = parts?.[2]
  const audio = format ? releaseSounds.get(format) : undefined
  if (!picture.length && !format) return
  return {
    picture, audio, codec: audio ? undefined : format, channels,
    label: '发布标注 · ' + [resolution, hdr, track].filter(Boolean).join(' · '),
  }
}

export function activityFormats(item: { state: string; formats?: ListSpecs; resolution?: string; effect?: string }) {
  if (item.state === 'ready') return listFormats(item.formats)
  // Older servers provide release fields only. Never advertise a soundtrack from a release name.
  const { resolution, effect } = item.formats ?? item
  return listFormats({ resolution, effect })
}

export function searchFormats(film: Film & ListSpecs, fallback?: string) {
  if (!film.local || (film.type === 'TV' && !film.spec_episode)) return
  // Never splice the resolution of a different version into indexed badges.
  return listFormats(film) ?? listFormats({ resolution: fallback })
}

const audioCodecs: Record<string, Mark> = {
  'DTS-HD MA': 'ma',
  TrueHD: 'thd',
  'Dolby Digital': 'dd',
  'DD+': 'ddp',
}
const languageNames = new Intl.DisplayNames('zh-CN', { type: 'language', fallback: 'none' })
const layouts: Record<number, string> = { 1: '1.0', 2: '2.0', 6: '5.1', 8: '7.1' }
function channelsOf(track: AudioTrack) {
  if (track.channel_label != null) return track.channel_label
  const layout = track.layout?.split('(')[0]
  if (layout && /^\d+\.\d/.test(layout)) return layout
  const n = track.channels
  return n ? layouts[n] || n + ' 声道' : layout || ''
}

function mixLabel(title: string) {
  if (/\b(?:unrestored|original) (?:mono |stereo )?mix\b|原始混音/i.test(title)) return '原始混音'
  if (/\brestored (?:mono |stereo )?mix\b|修复混音/i.test(title)) return '修复混音'
  if (/公映配音|公映版/.test(title)) return '公映版'
  if (/电视配音|电视版/.test(title)) return '电视版'
  return ''
}

function describeTrack(track: AudioTrack, raw?: string) {
  const title = [track.title, raw].find(s => s?.trim() && s.trim() !== '未标注')?.trim() || ''
  const carrier = audioCodecs[track.codec]
  const sound = track.spatial === 'Dolby Atmos' ? 'atmos' : track.spatial === 'DTS:X' ? 'dtsx' : carrier
  const code = track.language?.toLowerCase() || ''
  const language = code === 'cmn' ? '普通话' :
    !/^(und|mis|mul|zxx)$/.test(code) && /^[a-z]{2,3}(-[a-z]{2}|-[a-z]{4})?$/.test(code)
      ? languageNames.of(code) : undefined
  const name = language || '音轨 ' + (track.id + 1)
  const commentary = track.commentary ?? /commentary|评论音轨|解说音轨|講評/i.test(title || track.label)
  const score = !commentary && /\bisolated (?:score|music)\b|独立配乐/i.test(title || track.label)
  return {
    id: track.id, title, name, language, commentary, score, disclosureKey: '',
    original: track.title == null ? title : track.title.trim(),
    detail: track.label,
    bitrate: track.bitrate,
    mark: audioMark({ sound, carrier }),
    codec: track.codec || track.spatial || '',
    spatial: track.spatial,
    lossless: track.lossless === true,
    channels: channelsOf(track),
    preferred: track.is_default,
    best: !commentary && !score && track.is_best,
    mix: score ? '独立配乐' : commentary ? name + '评论' : mixLabel(title),
  }
}

export type AudioRow = ReturnType<typeof describeTrack>

// Older servers expose only a preformatted description. Split only known measurements.
export function videoFields(version: Edition, fields?: StreamField[]): StreamField[] {
  const rows = [...(fields ?? version.stream_details?.video ?? [])]
  if (!rows.length && !version.stream_details && version.video_detail) {
    for (const part of version.video_detail.split(/\s*·\s*/)) {
      if (!part) continue
      const m = part.match(/^([\d.]+)\s*(bit|fps|[kM]bps)$/i)
      if (m) {
        const label = ({ bit: '色深', fps: '帧率' } as Record<string, string>)[m[2].toLowerCase()] || '平均码率'
        rows.push({ label, value: m[1], unit: m[2] })
      } else rows.push({ label: /^\d+\s*[×x]\s*\d+$/.test(part) ? '分辨率' : '视频参数', value: part })
    }
  }
  if (version.effect && version.range?.includes('/')) {
    rows.push({ label: '兼容格式', value: version.range.split('/').slice(1).join('/').trim() })
  }
  return rows
}

export function audioFields(track: AudioRow, fields?: StreamField[]): StreamField[] {
  if (fields?.length) return fields
  const bps = track.bitrate
  if (bps && bps > 0) {
    return [{ label: '码率', value: bps >= 1e6 ? (bps / 1e6).toFixed(2) : String(Math.round(bps / 1000)),
      unit: bps >= 1e6 ? 'Mbps' : 'kbps' }]
  }
  const m = track.detail?.match(/([\d.]+)\s*([mk]bps)/i)
  return m ? [{ label: '码率', value: m[1], unit: m[2] }] : []
}
type AudioSection = { title: string; rows: AudioRow[] }

// Only the display order changes. IDs, defaults and original names stay on their own streams.
export function groupAudio(version: Edition) {
  const rows = (version.audio_tracks ?? []).map((track, i) => describeTrack(track, version.audio?.[i]))
  const main = rows.filter(t => !t.commentary && !t.score)
  const rank = (t: AudioRow) => t.best ? 0 : t.preferred ? 1 : 2
  main.sort((a, b) => rank(a) - rank(b))
  const languages = new Map<string, AudioRow[]>()
  for (const track of main) {
    const group = languages.get(track.name)
    if (group) group.push(track)
    else languages.set(track.name, [track])
  }

  // Keep language groups in priority order. Only adjacent singles share a list.
  const sections: AudioSection[] = []
  for (const [name, tracks] of languages) {
    const previous = sections.at(-1)
    if (tracks.length === 1 && previous?.title === '') {
      previous.rows.push(tracks[0])
    } else {
      sections.push({ title: tracks.length > 1 ? name : '', rows: tracks })
    }
  }
  const scores = rows.filter(t => t.score)
  const comments = rows.filter(t => t.commentary)
  if (scores.length || comments.length) {
    const title = scores.length && comments.length ? '配乐与评论' : scores.length ? '独立配乐' : '评论音轨'
    sections.push({ title, rows: [...scores, ...comments] })
  }
  // Follow display order within each kind. Stream IDs are local to the file.
  const positions = { main: 0, score: 0, commentary: 0 }
  for (const section of sections) {
    for (const row of section.rows) {
      const kind = row.commentary ? 'commentary' : row.score ? 'score' : 'main'
      row.disclosureKey = `audio.${kind}.${positions[kind]++}`
    }
  }
  const count = new Set(main.map(t => t.language).filter(Boolean)).size
  const total = rows.length || version.audio?.length || 0
  return {
    primary: main.at(0),
    sections,
    total,
    summary: (count > 1 ? count + ' 种语言 · ' : '') + total + ' 条',
  }
}
export const versionLabel = (v: Edition, i: number) =>
  [v.resolution, editionSource(v)].filter(Boolean).join(' ') || '版本 ' + (i + 1)

// Use the same main track in the overview, version picker and collapsed file details.
export function editionFormats(v: Edition): ListFormats | undefined {
  const effect = v.effect || v.range
  if (!v.audio_tracks?.length) return listFormats({ ...v, effect })
  const picture = listFormats({ resolution: v.resolution, enhanced: v.enhanced, effect })
  const track = groupAudio(v).primary
  if (!track || v.inferred?.includes('audio')) return picture
  const audio = track.mark
  const codec = audio ? undefined : track.codec
  if (!audio && !codec) return picture
  const channels = track.channels || undefined
  const label = [picture?.label, markName(audio) || codec, channels].filter(Boolean).join(' · ')
  return { picture: picture?.picture ?? [], audio, codec, channels, label }
}

export function badges(v?: Specs, full = false): Mark[] {
  if (!v) return []
  const result: Mark[] = []
  if (full && v.resolution === '4K') result.push('uhd')
  if (v.effect && v.effect !== 'sdr') result.push(v.effect)
  if (v.enhanced && (full || !v.effect || v.effect === 'sdr')) result.push('imax')
  const audio = audioMark(v)
  if (audio) result.push(audio)
  return result
}
export function guideMarks(v?: Specs) {
  const result = new Set(badges(v, true))
  const resolution = resolutionMark(v?.resolution)
  if (resolution) result.add(resolution)
  if (v?.sound) result.add(v.sound)
  if (v?.carrier) result.add(v.carrier)
  return result
}
export function seasonList(f: ShelfItem) {
  return Object.keys(f.seasons || {})
    .map(Number)
    .filter((n) => n > 0)
    .sort((a, b) => a - b)
}
export function canIdentify(item: Film) {
  return /^[1-9]\d{0,15}$/.test(String(item.tmdbid || ''))
}
