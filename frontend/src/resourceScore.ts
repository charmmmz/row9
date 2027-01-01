import type { Version, VersionSpecs } from './filmDetail'
import { formatBytes } from './fileSize.ts'

export type Resource = {
  available?: boolean
  specs?: VersionSpecs
  id: number
  media: string
  tmdbid: string
  kind: string
  episode: string
  site: string
  torrent_name: string
  spec_title: string
  restype: string
  releasegroup: string | null
  respix: string
  size: string | number | null
  seeders: number | null
  preference?: { tier?: number; group: number }
  video_encode: string
  reseffect: string
  audio_tags: string[]
  downloadvalue: number | null
}
export const weights = [5, 10, 15, 20] as const
export const capabilities = { dv: '4K 杜比视界', truehd: 'Dolby TrueHD', dtsx: 'DTS:X' }
export type Profile = Record<keyof typeof capabilities, boolean> & { device: string; player: string }
export type ReleasePreference = { fourKAtmos: boolean; groups: string[] }
export type Preferences = { weight: (typeof weights)[number]; profile: Profile | null; release?: ReleasePreference }
export const defaults: Preferences = { weight: 15, profile: null }
export const unknown = '未知'
export const labels = {
  source: '片源',
  res: '分辨率',
  codec: '视频编码',
  hdr: '动态范围',
  audio: '音轨',
  subs: '字幕',
  size: '大小',
  site: '站点',
  seeds: '做种',
}
export type Field = keyof typeof labels
export type Specs = Record<Field, string>
export const scoreFields = ['audio', 'res', 'hdr', 'source', 'seeds', 'subs', 'size'] as const

// Rates are relative to the best known format in each category. A missing tag
// remains unknown. In particular a release without an HDR tag need not be SDR.
const audioRates: Record<string, number> = {
  'TrueHD Atmos': 40,
  'DTS:X': 40,
  TrueHD: 36,
  'DTS-HD MA': 34,
  PCM: 34,
  FLAC: 34,
  'DTS-HD': 31,
  'DD+ Atmos': 30,
  DTS: 25,
  'DD+': 23,
  'Dolby Digital': 20,
  AAC: 18,
}
const resRates: Record<string, number> = {
  '4320p': 24,
  '2160p': 24,
  '1080p': 14,
  '1080i': 12,
  '720p': 9,
  '576p': 5,
  '480p': 4,
}
const rangeRates: Record<string, number> = { DV: 16, 'HDR10+': 14, HDR10: 13, HDR: 11, HLG: 11, SDR: 7 }
const sourceRates: Record<string, number> = {
  'UHD Remux': 15,
  Remux: 13,
  'UHD Blu-ray': 12,
  'Blu-ray': 11,
  'WEB-DL': 9,
  WEB: 8,
  BDRip: 8,
  WEBRip: 7,
  HDTV: 5,
  DVD: 4,
}
export function bytes(size: string) {
  const match = size.trim().match(/^(\d+(?:\.\d+)?)\s*([KMGT]?)(?:i?B)?$/i)
  return match ? Number(match[1]) * 1024 ** ' KMGT'.indexOf(match[2].toUpperCase()) : 0
}
function sizeLabel(value: Resource['size']) {
  if (!value) return unknown
  if (typeof value === 'number') return formatBytes(value, 'release')
  return value.replace(/^(\d+(?:\.\d+)?)\s*([KMGT])(?:i?B)?$/i, '$1 $2B')
}
// Older servers still supply some parsed fields. Never reparse filenames on the client.
export function librarySpecs(v: Version, server: string): Specs {
  const s = v.specs
  const tracks = v.subtitles?.map((t) => t.label + (t.external ? ' · 外挂' : ''))
  return {
    res: s?.res || v.resolution || unknown,
    hdr: s?.hdr || v.range || unknown,
    source: s?.source || v.source || unknown,
    codec: s?.codec || v.codec || unknown,
    audio: s?.audio || v.audio?.join(' / ') || unknown,
    subs: s?.subs || (tracks ? tracks.join(' / ') || '无字幕' : unknown),
    size: sizeLabel(v.size),
    site: server,
    seeds: '—',
  }
}

// Only a specific movie or single episode has a comparable library file.
// Keep packs separate even when the search groups them under one title.
export function identity(row: Resource) {
  const kind = row.kind === 'ANI' ? 'TV' : row.kind
  const ep = kind === 'TV' ? row.episode.match(/^S(\d{1,3})\s*E(\d{1,4})$/i) : null
  const season = ep ? Number(ep[1]) : 1
  const episode = ep ? Number(ep[2]) : 0
  const target = JSON.stringify([
    kind,
    row.tmdbid || 'title:' + row.media,
    ep ? [season, episode] : row.episode,
  ])
  const valid =
    /^[1-9]\d{0,15}$/.test(row.tmdbid) && (kind === 'MOV' || (kind === 'TV' && season > 0 && episode > 0))
  return { kind, season, episode, target, valid }
}
const seedRate = (n: number) => (n >= 50 ? 1 : n >= 20 ? 0.8 : n >= 5 ? 0.4 : n > 0 ? 0.2 : 0)

export function evaluate(row: Resource, pref: Preferences = defaults) {
  const { weight, profile } = pref
  const release = row.torrent_name
  const parsed = row.specs
  const audio = row.audio_tags.filter((tag) => tag && tag !== '未标注')
  const seeds = row.seeders !== null && Number.isInteger(row.seeders) && row.seeders >= 0 ? row.seeders : null
  const specs: Specs = {
    res: (parsed ? parsed.res : row.respix) || unknown,
    hdr: (parsed ? parsed.hdr : row.reseffect) || unknown,
    codec: (parsed ? parsed.codec : row.video_encode) || unknown,
    source: (parsed ? parsed.source : row.restype) || unknown,
    audio: parsed?.audio || audio.join(' / ') || unknown,
    subs: parsed?.subs || unknown,
    size: sizeLabel(row.size),
    seeds: seeds == null ? unknown : String(seeds),
    site: row.site || unknown,
  }
  const { hdr, res, source } = specs
  const bestAudio = Math.max(0, ...audio.map((tag) => audioRates[tag] || 0))
  const rangeRate = rangeRates[hdr.startsWith('DV') ? 'DV' : hdr]
  const limits = { audio: 35, res: 25, hdr: 15, source: 25 - weight, seeds: weight }
  const points = {
    audio: bestAudio ? Math.round((limits.audio * bestAudio) / 40) : null,
    res: resRates[res] ? Math.round((limits.res * resRates[res]) / 24) : null,
    hdr: rangeRate ? Math.round((limits.hdr * rangeRate) / 16) : null,
    source: sourceRates[source] ? Math.round((limits.source * sourceRates[source]) / 15) : null,
    seeds: seeds === null ? null : Math.round(weight * seedRate(seeds)),
  }
  let total = 0,
    missing = 0
  for (const k of Object.keys(points) as (keyof typeof points)[]) {
    if (points[k] === null) missing += limits[k]
    else total += points[k]
  }
  const issues: string[] = []
  if (profile) {
    if (hdr.startsWith('DV') && !profile.dv) issues.push(capabilities.dv)
    if (audio.some((t) => t.startsWith('TrueHD')) && !profile.truehd) issues.push(capabilities.truehd)
    if (audio.includes('DTS:X') && !profile.dtsx) issues.push(capabilities.dtsx)
  }
  const group = row.releasegroup?.trim() || ''
  const name = [
    res === '2160p' ? '4K' : res,
    source === 'UHD Remux' ? '原盘封装' : source === 'UHD Blu-ray' ? '蓝光' : source,
  ]
    .filter((v) => v !== unknown)
    .join(' ')
  const short = group || row.site || '#' + row.id
  const sourceLabel = [source, group].filter(v => v && v !== unknown).join(' · ') || short
  const title = [name, group].filter(Boolean).join(' · ') || release
  const summary = [res === '2160p' ? '4K' : res, source, hdr, specs.audio].filter((v) => v !== unknown)
  const primary = res === unknown && source === unknown ? release : summary.join(' · ')
  return {
    ...identity(row),
    row,
    id: row.id,
    group,
    short,
    sourceLabel,
    title,
    primary,
    specs,
    issues,
    points,
    limits,
    total,
    missing,
    grade: missing === 100 ? '—' : String(total) + (missing ? '+' : ''),
    seeds,
    volume: bytes(specs.size),
  }
}
export type Candidate = ReturnType<typeof evaluate>

// Compare independently known values. A higher overall score or a larger file
// does not by itself tell us that any stream has improved.
export type Quality = 'res' | 'audio' | 'hdr' | 'source'
export type Delta = 'up' | 'down' | 'same' | 'unknown'
export function assessUpgrade(c: Candidate, file: Version) {
  const existing = librarySpecs(file, '')
  const rates = (specs: Specs, audio: number) => ({
    res: specs.res === '4320p' ? 25 : resRates[specs.res],
    audio,
    hdr: rangeRates[specs.hdr.startsWith('DV') ? 'DV' : specs.hdr],
    source: sourceRates[specs.source],
  })
  const localAudio = Math.max(
    0,
    ...(file.audio_tracks || [])
      .filter((t) => !t.commentary)
      .map((t) => {
        if (t.spatial === 'DTS:X') return audioRates['DTS:X']
        const name = t.spatial === 'Dolby Atmos' ? t.codec + ' Atmos' : t.codec
        return audioRates[name] || audioRates[t.codec] || 0
      }),
  )
  const before = rates(existing, localAudio)
  const after = rates(c.specs, Math.max(0, ...c.row.audio_tags.map((tag) => audioRates[tag] || 0)))
  const changes = {} as Record<Quality, Delta>
  const keys = Object.keys(before) as Quality[]
  for (const k of keys) {
    changes[k] =
      !before[k] || !after[k]
        ? 'unknown'
        : after[k] > before[k]
          ? 'up'
          : after[k] < before[k]
            ? 'down'
            : 'same'
  }
  const gains = keys.filter((k) => changes[k] === 'up')
  const loss = keys.filter((k) => changes[k] === 'down')
  const missing = keys.filter((k) => changes[k] === 'unknown')
  const baseline = bytes(existing.size)
  return {
    changes,
    gains,
    loss,
    missing,
    extra: c.volume && baseline ? c.volume - baseline : null,
    priority: !gains.length ? 3 : c.issues.length || !c.seeds ? 2 : loss.length ? 1 : 0,
  }
}

export function upgradeCandidates(
  items: Candidate[],
  key: string,
  season: number,
  episode: number,
  file: Version,
) {
  return items
    .filter(
      (c) =>
        c.valid &&
        c.row.available !== false &&
        c.kind + ':' + c.row.tmdbid === key &&
        (c.kind === 'MOV' ? !c.row.episode : c.season === season && c.episode === episode),
    )
    .map((c) => ({ ...c, assessment: assessUpgrade(c, file) }))
    .sort((a, b) => a.assessment.priority - b.assessment.priority || rank(a, b))
}

export function rank(a: Candidate, b: Candidate) {
  return (b.row.preference?.tier ?? 0) - (a.row.preference?.tier ?? 0)
    || b.total - a.total
    || (b.row.preference?.group ?? 0) - (a.row.preference?.group ?? 0)
    || (b.seeds ?? -1) - (a.seeds ?? -1)
}
export function sortCandidates(items: Candidate[], sort: string) {
  if (sort === 'original') return items
  if (sort === 'seeds') return items.sort((a, b) => (b.seeds ?? -1) - (a.seeds ?? -1))
  if (sort === 'small' || sort === 'large')
    return items.sort((a, b) =>
      !a.volume || !b.volume
        ? Number(!a.volume) - Number(!b.volume)
        : (a.volume - b.volume) * (sort === 'small' ? 1 : -1),
    )
  return items.sort(rank)
}
