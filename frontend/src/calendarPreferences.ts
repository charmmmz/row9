import { computed, ref } from 'vue'
import { releaseFormats, releaseRanges, type CalendarType } from './following.ts'

type Filters = {
  kind: CalendarType
  format: string
  only: boolean
  list: boolean
  days: number
  subKind: CalendarType
}

function mediaKind(value: unknown): CalendarType {
  return value === 'MOV' || value === 'TV' ? value : 'all'
}

function restore(value: Partial<Filters> | null): Filters {
  const kind = mediaKind(value?.kind)
  return {
    kind,
    format: kind === 'MOV' && value?.format && releaseFormats.includes(value.format) ? value.format : '',
    only: value?.only === true,
    list: value?.list === true,
    days: value?.days && releaseRanges.includes(value.days) ? value.days : 45,
    subKind: mediaKind(value?.subKind),
  }
}

export function createCalendarPreferences(scope: string, canFilter: boolean, storage?: Pick<Storage, 'getItem' | 'setItem'>) {
  const key = 'row9:' + scope + ':calendar:filters'
  let saved = restore(null)
  try {
    if (scope) saved = restore(JSON.parse((storage ?? localStorage).getItem(key) ?? 'null'))
  } catch { /* Use the defaults when browser storage is unavailable. */ }
  const current = ref(saved)
  function update(change: Partial<Filters>) {
    current.value = { ...current.value, ...change }
    saved = { ...saved, ...change }
    try {
      if (scope) (storage ?? localStorage).setItem(key, JSON.stringify(saved))
    } catch { /* Keep the active selection for this visit. */ }
  }
  function setKind(kind: CalendarType) {
    update({ kind, format: kind === 'MOV' ? current.value.format : '' })
  }
  function openView(view: unknown, days: unknown) {
    // An upcoming-movies link overrides this visit only. Persist explicit choices, never the URL.
    current.value = view === 'upcoming'
      ? { ...saved, kind: 'MOV', list: true, days: releaseRanges.includes(Number(days)) ? Number(days) : saved.days }
      : saved
  }
  return {
    openView, setKind, canFilter,
    kind: computed(() => current.value.kind),
    format: computed({
      get: () => current.value.format,
      set: (format: string) => update({ format, kind: format ? 'MOV' : 'all' }),
    }),
    only: computed({
      get: () => canFilter && current.value.only,
      set: (only: boolean) => { if (canFilter) update({ only }) },
    }),
    list: computed({ get: () => current.value.list, set: (list: boolean) => update({ list }) }),
    days: computed({ get: () => current.value.days, set: (days: number) => update({ days, list: true }) }),
    subKind: computed({ get: () => current.value.subKind, set: (subKind: CalendarType) => update({ subKind }) }),
    reset: () => update({ kind: 'all', format: '', only: false }),
  }
}
