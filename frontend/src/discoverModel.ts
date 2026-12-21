import type { Film, Section } from './api'

export const shelfNames = {
  continue: '继续观看',
  festival: '本周影展',
  recent: '最近入库',
  trending: '本周热门',
  because_watched: '同类影片',
  high_rated: '高分电影',
  saved: '我的收藏',
}
export type ShelfId = keyof typeof shelfNames
export const densities = { spacious: '宽松', standard: '标准', compact: '紧凑' }
export type Layout = {
  order: ShelfId[]
  hidden: ShelfId[]
  density: keyof typeof densities
}
export const baseLayout = (): Layout => ({
  order: Object.keys(shelfNames) as ShelfId[],
  hidden: [],
  density: 'standard',
})
export type DiscoverySettings = {
  layout: Layout
  revision: string
  saved: Film[]
  favorites_error?: string
  queue?: Film[]
  removed: Record<string, number>
}
export type BrowseFilm = Film & {
  event_id?: string
  event_date?: string
  event_type_name?: string
  weekday?: string
  role?: string
}
export type BrowseResult = { items: BrowseFilm[]; more: boolean; label: string; offset?: number }
export type Credit = {
  id: string
  name: string
  role: 'creator' | 'actor'
  image?: string
  character?: string
}

export function personLink(id: string) {
  return /^[1-9][0-9]{0,12}$/.test(id) ? 'https://www.themoviedb.org/person/' + id : undefined
}

export function personInitials(name: string) {
  return name.trim().split(/\s+/).slice(0, 2).map(part => Array.from(part)[0]).join('').toUpperCase()
}

export function lineupView(items: Film[], selection: string | undefined, full: boolean) {
  const size = 5
  const selected = Math.max(0, items.findIndex((film) => film.key === selection))
  const offset = full ? 0 : selected - selected % size
  const visible = full ? items : items.slice(offset, offset + size)
  const index = selected - offset
  const pages = Math.ceil(items.length / size)
  function adjacent(step: number) {
    if (full || pages < 2) return
    const page = (offset / size + step + pages) % pages
    return items[Math.min(page * size + index, items.length - 1)]
  }
  // Both layouts follow the same selection. Swiping crosses desktop page boundaries.
  const carousel = { visible: items, index: selected, previous: items[selected - 1], next: items[selected + 1] }
  return { current: visible[index], index, visible, offset, previous: adjacent(-1), next: adjacent(1), carousel }
}

export function moved(layout: Layout, index: number, step: number): Layout {
  const order = [...layout.order]
  if (index < 0 || index >= order.length || index + step < 0 || index + step >= order.length) return layout
  order.splice(index + step, 0, ...order.splice(index, 1))
  return { ...layout, order }
}

export function bookmarkKey(item: Film) {
  if (item.tmdbid) return (item.type || 'MOV') + ':' + item.tmdbid
  return item.item_id ? 'local:' + item.item_id : item.key
}

export function withEpisodes(sections: Section[], episodes: Film[]) {
  if (!episodes.length) return sections
  const resume = sections.find((row) => row.id === 'continue')
  const stamp = (item: Film) =>
    Date.parse((item as Film & { last_played_date?: string }).last_played_date || '') || 0
  const items = [...(resume?.items || []), ...episodes].sort((a, b) => stamp(b) - stamp(a))
  return [
    ...sections.filter((row) => row.id !== 'continue'),
    { id: 'continue', title: shelfNames.continue, subtitle: '', items },
  ]
}

// Only films eligible for this viewer are considered. No extra external search or hidden-title replay.
export function festival(sections: Section[], now = new Date()): Section | undefined {
  const day = Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()) / 86400000
  const week = Math.floor((day + 3) / 7)
  const groups = new Map<string, Map<string, Film>>()
  for (const section of sections) {
    if (['continue', 'saved', 'trending'].includes(section.id)) continue
    for (const item of section.items) {
      if (!item.local || item.type === 'TV' || item.progress_percent) continue
      for (const g of item.genres || []) {
        const name = g.trim()
        if (!name) continue
        const list = groups.get(name) || new Map<string, Film>()
        list.set(bookmarkKey(item), item)
        groups.set(name, list)
      }
    }
  }
  const genres = [...groups.keys()].filter((g) => groups.get(g)!.size >= 3).sort()
  if (!genres.length) return
  const genre = genres[week % genres.length]
  const all = [...groups.get(genre)!.values()].sort((a, b) => a.key.localeCompare(b.key))
  const offset = week % all.length
  return {
    id: 'festival',
    title: '本周影展',
    subtitle: genre,
    items: [...all.slice(offset), ...all.slice(0, offset)].slice(0, 6),
  }
}

const genreNames = new Map(Object.entries({
  Action: '动作', Adventure: '冒险', Animation: '动画', Comedy: '喜剧', Crime: '犯罪',
  Documentary: '纪录片', Drama: '剧情', Family: '家庭', Fantasy: '奇幻', History: '历史',
  Horror: '恐怖', Music: '音乐', Mystery: '悬疑', Romance: '爱情', 'Science Fiction': '科幻',
  'Sci-Fi': '科幻', 'TV Movie': '电视电影', Thriller: '惊悚', War: '战争', Western: '西部',
}))

export function festivalDisplay({ subtitle, items }: Section) {
  const years = items.map(f => String(f.year ?? '').trim()).filter(y => /^[1-9]\d{3}$/.test(y)).sort()
  const range = years.length !== items.length ? '' : years[0] === years.at(-1)
    ? years[0] : years[0] + ' – ' + years.at(-1)
  // Prefer actual artwork in the window without changing the order of the full program.
  const posters = [...items.filter(f => f.image), ...items.filter(f => !f.image)].slice(0, 3)
  return {
    label: genreNames.get(subtitle) || '类型精选',
    caption: [range, items.length + ' 部'].filter(Boolean).join('　·　'),
    posters,
  }
}

export function progressItems(items: Film[], settings?: DiscoverySettings) {
  return items.filter(
    (f) => settings?.removed?.[f.key] == null || settings.removed[f.key] !== f.progress_percent,
  )
}

// Keep the latest real play first. Insert the first pending title after it,
// then one more for every two real plays, without merging distinct episodes.
export function withPending(playing: Film[], queue: Film[]) {
  const identity = (film: Film) => {
    if (!film.item_id) return film.key
    return [film.type || 'MOV', film.item_id, film.episode || ''].join(':')
  }
  const seen = new Set(playing.map(identity))
  const pending = queue.filter((film) => {
    const key = identity(film)
    if (seen.has(key)) return false
    seen.add(key)
    return true
  })
  const items: Film[] = []
  let next = 0
  playing.forEach((film, i) => {
    items.push(film)
    if (i % 2 === 0 && next < pending.length) items.push(pending[next++])
  })
  return items.concat(pending.slice(next))
}

export function homeRows(sections: Section[], settings?: DiscoverySettings, now = new Date()) {
  const layout = settings?.layout || baseLayout()
  const indexed = new Map(sections.map((s) => [s.id, s]))
  const special = festival(sections, now)
  if (special) indexed.set('festival', special)
  if (settings?.saved?.length)
    indexed.set('saved', {
      id: 'saved',
      title: shelfNames.saved,
      subtitle: '仅自己可见',
      items: settings.saved,
    })
  const resume = indexed.get('continue')
  if (resume || settings?.queue?.length) {
    const playing = progressItems(resume?.items || [], settings)
    indexed.set('continue', {
      id: 'continue',
      title: shelfNames.continue,
      subtitle: '',
      items: withPending(playing, settings?.queue || []),
    })
  }
  return layout.order
    .filter((key) => !layout.hidden.includes(key))
    .map((key) => indexed.get(key))
    .filter((s): s is Section => !!s?.items.length)
}

export function calendarEvent(item: BrowseFilm) {
  if (!item.event_date?.match(/^\d{4}-\d{2}-\d{2}$/)) return ''
  const escape = (s: string) =>
    s
      .replace(/\\/g, '\\\\')
      .replace(/\r?\n|\r/g, '\\n')
      .replace(/[,;]/g, '\\$&')
  const stamp = new Date()
    .toISOString()
    .replace(/[-:]/g, '')
    .replace(/\.\d+Z/, 'Z')
  return [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Row 9//Release calendar//ZH',
    'BEGIN:VEVENT',
    'UID:' + escape(item.event_id || item.key) + '@row9',
    'DTSTAMP:' + stamp,
    'DTSTART;VALUE=DATE:' + item.event_date.replace(/-/g, ''),
    'SUMMARY:' + escape(item.title + ' · ' + (item.event_type_name || '上映')),
    'BEGIN:VALARM',
    'ACTION:DISPLAY',
    'TRIGGER:-P1D',
    'DESCRIPTION:' + escape(item.title),
    'END:VALARM',
    'END:VEVENT',
    'END:VCALENDAR',
    '',
  ].join('\r\n')
}
