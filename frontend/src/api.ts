export type ReleaseDates = Record<string, Record<string, string>>
export type Film = {
  initialTab?: import('./filmDetail').FilmTab
  calendarNote?: string
  releaseSchedule?: { dates: ReleaseDates; region: string; today: string; status?: string }
  key: string
  originTaskId?: number
  initialVersion?: { fileKey?: string; index: number }
  title: string
  display_title?: string
  original_title?: string
  year?: string | number
  type?: 'TV' | 'MOV'
  season?: number | string
  episode?: string
  item_id?: string
  tmdbid?: string | number
  pending?: boolean
  local?: boolean
  media_server?: string
  media_server_url?: string
  resolution?: string
  spec_episode?: number
  runtime_minutes?: number
  progress_percent?: number
  image?: string
  backdrop?: string
  genres?: string[]
  reason?: string
  overview?: string
  rating?: { source?: string; label: string; display: string; url?: string }
}

export type Section = { id: string; title: string; subtitle: string; items: Film[] }
export type Discovery = { personalized: boolean; sections: Section[] }
export type Library = { server: string; total: number; pages: number; items: Film[] }
export type Download = {
  id: string
  name: string
  state: string
  film_key?: string
  target?: string
  season?: number
  progress?: number
  noprogress?: boolean
  nomenu?: boolean
  download_speed?: string
  upload_speed?: string
  eta_text?: string
}
export type Feed = { cursor: string; reset: boolean; changed: Download[]; removed: string[] }

export type DiscoveryChart = {
  id: string
  provider: string
  title: string
  kinds: ('MOV' | 'TV' | 'all')[]
  regional: boolean
  interleave: boolean
}

export type TMDBPreferences = { region: string; language: string; serverLanguage: string }

export const session: {
  tmdbPreferences?: TMDBPreferences
  charts: DiscoveryChart[]
  logoPreload?: boolean
  movieReleases?: boolean
  releaseAlerts?: boolean
  watchedActivity?: boolean
  movieTickets?: boolean
  personalDouban?: boolean
  accountLinks?: boolean
  releasePreferences?: boolean
  subtitleCenter?: boolean
  permissions: string[]
  csrf: string
  source: string
  admin: boolean
  username: string
  home?: string
  scope: string
} = JSON.parse(document.getElementById('app')!.dataset.session!)
export const allowed = (permission: string) => session.permissions.includes(permission)

export async function request<T>(
  path: string,
  signal?: AbortSignal,
  body?: Record<string, unknown>,
): Promise<T> {
  if (body && !navigator.onLine) throw new Error('网络已断开，未提交修改。')
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 35000)
  const cancel = () => controller.abort()
  signal?.addEventListener('abort', cancel)
  if (signal?.aborted) cancel()
  try {
    const res = await fetch(path.startsWith('/api/v1/search/films?') ? path : '/api/web/' + path, {
      signal: controller.signal,
      credentials: 'same-origin',
      ...(body
        ? {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-UI-CSRF': session.csrf },
            body: JSON.stringify(body),
          }
        : {}),
    })
    if (res.status === 401) {
      window.dispatchEvent(new Event('row9:expired'))
      throw new Error('登录已过期')
    }
    // Read errors belong to the result area. A failed write may already have taken effect.
    if (res.status === 500 && body) window.dispatchEvent(new Event('row9:write-unconfirmed'))
    const data = await res.json().catch(() => null)
    if (!res.ok || !data)
      throw Object.assign(new Error(data?.msg || '服务暂时不可用'), { status: res.status })
    return data
  } catch (error) {
    if (controller.signal.aborted) throw new Error('连接超时，请重试')
    if (error instanceof TypeError) throw new Error('连接失败，请检查网络')
    throw error
  } finally {
    clearTimeout(timer)
    signal?.removeEventListener('abort', cancel)
  }
}

export { validFilmId } from './filmCommands'
export function playLink(film: Film) {
  const href = film.media_server_url || ''
  return /^https?:\/\//i.test(href) ? href : ''
}
export function serverName(film: Film) {
  return (
    ({ jellyfin: 'Jellyfin', emby: 'Emby', plex: 'Plex', clouddrive: 'CloudDrive' } as Record<string, string>)[
      film.media_server || ''
    ] || '媒体服务器'
  )
}
export { imageUrl, backdrop } from './artwork'
export const title = (item: Film) => item.display_title || item.title
export function subtitle(item: Film) {
  const original = item.original_title || item.title
  return original !== title(item) ? original : ''
}
export function filmRuntime(minutes?: number) {
  if (!minutes || minutes < 0) return ''
  if (minutes < 60) return minutes + ' 分钟'
  return Math.floor(minutes / 60) + ' 小时' + (minutes % 60 ? ' ' + (minutes % 60) + ' 分' : '')
}
export function facts(item: Film) {
  return [item.year, filmRuntime(item.runtime_minutes), item.genres?.slice(0, 2).join(' / ')].filter(Boolean)
}
export const progress = (value?: number) => Math.round(Math.min(100, Math.max(0, Number(value) || 0)))
export function badge(item: Film) {
  return item.progress_percent
    ? '已看 ' + progress(item.progress_percent) + '%'
    : item.local
      ? '已入库'
      : 'TMDB'
}
