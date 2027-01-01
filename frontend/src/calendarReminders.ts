import type { CalendarEvent } from './following'

export type ReminderScope = 'movies' | 'shows' | 'public'
export type ReminderSettings = Record<ReminderScope, boolean> & {
  active: boolean
  domain: string
  items: { id: string; title: string; label: string; excluded: boolean }[]
  included: string[]
}

export function reminderID({ work, ep }: CalendarEvent, season = false) {
  return work.type === 'TV'
    ? ['TV', work.tmdbid, work.season, season ? 0 : ep.n].join(':')
    : ['MOV', work.tmdbid, ep.region || 'GLOBAL', ep.name || '数字发行'].join(':')
}

export function calendarAddress(domain: string, origin: string, path: string) {
  if (!/^\/calendar\/[a-f0-9]{32}\.[a-f0-9]{64}\.ics$/.test(path)) return
  try {
    const url = new URL((domain || origin).replace(/\/+$/, '') + path)
    if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash) return
    return { https: url.href, webcal: url.href.replace(/^https:/, 'webcal:') }
  } catch { return }
}
