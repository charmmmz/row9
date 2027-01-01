import { selection, type Rules, type SelectionOptions } from './following.ts'

export type SubscriptionConditions = Rules & { audio: string[]; team: string }
export type ConditionOptions = Record<'quality' | 'source' | 'rss' | 'search', string[]> & {
  fourKAtmos?: boolean
  selection?: SelectionOptions
  audio?: string[]
}
type Season = { number: number; total: number; owned: number[] | null }
type Entry = {
  fourKAtmos?: boolean
  number: number
  id: number
  revision: string
  start: number
  limit: number | null
  busy: boolean
  upgrade: boolean
  rules: SubscriptionConditions | null
}
export type SubscriptionSettings = {
  options: ConditionOptions
  movieOwned: boolean | null
  entries: Entry[]
  seasons: Season[]
  future: string
}
export type SeasonChoice = Season & {
  subscribed: boolean
  selected: boolean
  start: number
  manualUpgrade?: boolean
}

export function seasonStatus(row: SeasonChoice) {
  if (row.subscribed) return '已订阅'
  if (!row.total) return '集数待定'
  if (!row.owned) return row.total + ' 集'
  if (row.owned.length === row.total) return row.total + ' 集 · 已收齐'
  return row.owned.length ? '已入库 ' + row.owned.length + ' / ' + row.total + ' 集' : row.total + ' 集 · 未入库'
}

export function hasFiles(row: SeasonChoice) {
  return !!row.owned?.some(n => n >= row.start)
}

export function upgrading(row: SeasonChoice) {
  if (!row.owned) return !!row.manualUpgrade
  if (!hasFiles(row)) return false
  return row.manualUpgrade ?? (row.owned.filter(n => n >= row.start).length === row.total - row.start + 1)
}

export function subscriptionDraft(settings: SubscriptionSettings, season: number, adding = false) {
  const entry = adding ? undefined : settings.entries.find(item => item.number === season)
  const rules: SubscriptionConditions = entry?.rules
    ? JSON.parse(JSON.stringify(entry.rules))
    : { quality: '', source: [], rss: [], search: [], word: '', team: '', audio: [] }
  if (!entry && settings.options.selection) rules.selection = selection('score', settings.options.selection)
  if (!entry && settings.options.fourKAtmos && settings.options.quality.includes('4k')) rules.quality = '4k'
  const rows = settings.seasons.map((item): SeasonChoice => {
    const editing = entry?.number === item.number
    const total = editing ? entry.limit ?? item.total : item.total
    const row: SeasonChoice = {
      ...item, total,
      owned: item.owned?.filter(n => n > 0 && n <= total) ?? null,
      subscribed: !editing && settings.entries.some(e => e.number === item.number),
      selected: editing || (!adding && item.number === season && total > 0),
      start: editing ? entry.start : 1,
      manualUpgrade: editing ? entry.upgrade : undefined,
    }
    // Missing inventory must not silently turn off an existing upgrade.
    if (editing && entry.upgrade && !hasFiles(row)) row.owned = null
    return row
  })
  if (!entry && !adding && rows.length === 1 && !rows[0].subscribed && rows[0].total) rows[0].selected = true
  return {
    entry, rules, rows, tv: season > 0, movieUpgrade: entry?.upgrade ?? !!settings.movieOwned,
    future: !!settings.future, revision: settings.future,
  }
}
export type SubscriptionDraft = ReturnType<typeof subscriptionDraft>

export function selectMissing(rows: SeasonChoice[]) {
  for (const row of rows) row.selected = !row.subscribed && row.owned !== null && row.owned.length < row.total
}

export function subscriptionPayload(draft: SubscriptionDraft, cancel = false) {
  const { entry, rules, tv, future, revision } = draft
  if (entry?.busy) return
  const identity = entry ? { id: entry.id, revision: entry.revision } : {}
  if (cancel) return entry ? { operation: 'cancel', items: [{ number: entry.number, ...identity }] } : undefined
  if ((entry && !entry.rules) || rules.team.length > 40 || rules.word.length > 40) return
  const selected = draft.rows.filter(row => row.selected)
  const changedFuture = tv && future !== !!revision
  if (tv && ((!selected.length && (entry || !changedFuture)) ||
      selected.some(row => row.subscribed || !Number.isInteger(row.start) || row.start < 1 || row.start > row.total))) return
  const items = tv
    ? selected.map(row => ({ number: row.number, start: row.start, upgrade: upgrading(row), ...identity }))
    : [{ number: 0, start: 1, upgrade: draft.movieUpgrade, ...identity }]
  return {
    operation: entry ? 'edit' : 'add', items,
    rules: { ...rules, team: rules.team.trim(), word: rules.word.trim() },
    ...(changedFuture ? { future: { enabled: future, revision } } : {}),
  }
}
