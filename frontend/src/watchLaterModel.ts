import type { Film } from './api'

export type WatchMode = 'local' | 'plugin'
export type WatchEntry = {
  item_id: string
  entry_id: string
  mode: WatchMode
  title: string
  type: 'MOV' | 'TV'
  image?: string
  tmdbid?: string | number
  year?: string | number
  series_id?: string
  season?: number
  episode?: number
}
export type WatchState = {
  revision: string
  enabled: boolean
  name: string
  mode: WatchMode
  available: boolean
  reason: string
  items: WatchEntry[]
}
export type EpisodeChoice = {
  item_id: string
  season: number
  episode: number
  title: string
  played: boolean
  in_progress: boolean
}
export type WatchRequest =
  | { action: 'preference'; mode: WatchMode }
  | { action: 'add'; mode: WatchMode; item_id: string; move_entry_id?: string }
  | { action: 'remove'; mode: WatchMode; item_id: string; entry_id: string }

export const modes = { plugin: '跨端待播', local: '仅在 Row 9' } as const
export type WatchPanel = 'preference' | 'once' | 'manage' | 'episode' | 'move'
export const episodeCode = (season: number, episode: number) =>
  'S' + String(season).padStart(2, '0') + 'E' + String(episode).padStart(2, '0')
// Jellyfin accepts both dashed and compact UUIDs. Keep all other IDs opaque.
function identity(id: string) {
  return /^(?:[a-f0-9]{32}|[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})$/i.test(id)
    ? id.toLowerCase().replaceAll('-', '')
    : id
}
export function sortedEpisodes(items: EpisodeChoice[]) {
  return items
    .filter(
      (e) =>
        e.item_id &&
        Number.isInteger(e.season) &&
        e.season >= 0 &&
        Number.isInteger(e.episode) &&
        e.episode >= 0,
    )
    .sort((a, b) => a.season - b.season || a.episode - b.episode)
}
export function queuedFor(items: WatchEntry[], film: Film) {
  if (!film.item_id || !film.local || film.media_server !== 'jellyfin') return []
  const id = identity(film.item_id)
  return items.filter((e) => e.type === (film.type || 'MOV') && identity(e.series_id || e.item_id) === id)
}
export function asFilm(e: WatchEntry, local?: Film): Film {
  const id = e.series_id || e.item_id
  const base = local?.item_id === id && local.type === e.type ? local : undefined
  // A pending episode opens its series panel while retaining an episode-specific key.
  return {
    key: 'local:' + e.item_id,
    type: e.type,
    item_id: id,
    title: base?.title || e.title,
    year: e.year || base?.year,
    tmdbid: e.tmdbid || base?.tmdbid,
    local: true,
    media_server: 'jellyfin',
    image:
      e.image ||
      base?.image ||
      '/mediaserver/image?item_id=' + encodeURIComponent(id) + '&image_type=Primary',
    ...(e.series_id && e.season != null && e.episode != null
      ? { season: e.season, episode: episodeCode(e.season, e.episode) }
      : {}),
  }
}
export function removeRequest(e: WatchEntry): WatchRequest {
  return { action: 'remove', mode: e.mode, item_id: e.item_id, entry_id: e.entry_id }
}
export function addRequest(
  film: Film,
  mode: WatchMode,
  episode?: EpisodeChoice,
  move?: WatchEntry,
): WatchRequest | undefined {
  if (!film.item_id || !film.local || film.media_server !== 'jellyfin') return
  if (
    move &&
    (mode !== 'plugin' ||
      move.mode !== 'local' ||
      identity(move.item_id) !== identity(film.item_id) ||
      !move.entry_id ||
      move.type !== (film.type || 'MOV'))
  )
    return
  let id = film.item_id
  if (mode === 'plugin' && film.type === 'TV') {
    if (
      !episode?.item_id ||
      episode.played ||
      episode.in_progress ||
      identity(episode.item_id) === identity(id)
    )
      return
    id = episode.item_id
  } else if (mode === 'plugin' && film.progress_percent) return
  return {
    action: 'add',
    mode,
    item_id: id,
    ...(move ? { move_entry_id: move.entry_id } : {}),
  }
}
