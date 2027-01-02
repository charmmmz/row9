import type { Film } from './api'
import type { Activity } from './activity'
import type { Job } from './queue'

export function validFilmId(id: unknown) {
  return (typeof id === 'string' || typeof id === 'number') && /^(DB:)?[1-9]\d{0,15}$/.test(String(id))
}

export function resourceLabels(season?: number, episode?: number) {
  if (episode) return { action: '查找本集', result: '本集结果' }
  if (season) return { action: '查找本季', result: '本季结果' }
  return { action: '查找资源', result: '查看结果' }
}

export function activityFilm(item: Activity | Job): Film | undefined {
  if (item.type !== 'MOV' && item.type !== 'TV') return
  const { id, type, title, tmdbid, year, image, backdrop } = item
  if (!title?.trim()) return
  if (item.state === 'watched' && 'item_id' in item && item.item_id && type === 'MOV') {
    return {
      key: 'local:' + item.item_id, item_id: item.item_id, media_server: item.media_server, local: true,
      type, title, tmdbid, year, original_title: item.original_title, image, backdrop, initialTab: '概览',
    }
  }
  if (!validFilmId(tmdbid)) return
  const original_title = 'original_title' in item ? item.original_title : undefined
  const originTaskId = typeof id === 'number' ? id : 'activity' in item ? item.activity : undefined
  const episode = type === 'TV' ? item.episode : undefined
  const season = episode?.match(/^S(\d{1,3})(?:\s*E|$)/i)?.[1]
  return {
    key: (typeof id === 'number' ? 'activity:' : 'queue:') + id, originTaskId, type, title, tmdbid, original_title,
    year, image, backdrop, episode, season,
  }
}

// Only propagate a single, known episode. Season packs must remain a season search.
export function filmTarget(film?: Film) {
  const id = String(film?.tmdbid || '')
  const name = (film?.display_title || film?.title || '').trim()
  if (!film || !validFilmId(film.tmdbid) || !name || name.length > 250) return
  const base = { type: film.type || 'MOV', id, title: name }
  if (base.type === 'MOV') return { ...base, season: undefined, episode: undefined }
  if (base.type !== 'TV') return
  const tag = film.episode?.match(/^S(\d{1,3})(?:\s*E(\d{1,4}))?$/i)
  const season = Number(String(film.season || tag?.[1] || 1).replace(/^S/i, ''))
  if (!Number.isInteger(season) || season < 1 || season > 999) return
  const episode = tag && Number(tag[1]) === season ? Number(tag[2]) || undefined : undefined
  return { ...base, season, episode }
}
