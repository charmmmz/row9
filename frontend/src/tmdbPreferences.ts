import { computed, shallowRef, watch } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { request, session, type TMDBPreferences } from './api'

const queryKey = ['tmdb-preferences', session.scope]
export const tmdb = shallowRef(session.tmdbPreferences)
export const region = computed(() => tmdb.value?.region ?? 'US')
export const regions: Record<string, string> = {
  US: '美国', CN: '中国大陆', HK: '中国香港', TW: '中国台湾', JP: '日本', GB: '英国',
}
export const languages: Record<string, string> = {
  'zh-CN': '简体中文', 'zh-TW': '繁體中文', 'en-US': 'English', 'ja-JP': '日本語',
}
export const effectiveLanguage = computed(() =>
  tmdb.value?.language === 'inherit' ? tmdb.value.serverLanguage : tmdb.value?.language,
)

export const logoScope = computed(() => [session.scope, effectiveLanguage.value].join(':'))
export const tmdbSummary = computed(() => {
  const lang = effectiveLanguage.value
  return lang ? regions[region.value] + ' · ' + (languages[lang] ?? lang) : ''
})

export function syncTMDBPreferences() {
  const cache = useQueryClient()
  const { data } = useQuery({
    queryKey,
    queryFn: ({ signal }) => request<TMDBPreferences>('tmdb-preferences', signal),
    enabled: !!session.tmdbPreferences,
    initialData: session.tmdbPreferences,
    refetchOnWindowFocus: 'always',
  })
  watch(data, value => { tmdb.value = value })
  watch(effectiveLanguage, () => {
    const localized = ['films', 'film-info', 'discover-browse', 'discover-person', 'person-profile', 'calendar-movies', 'following']
    const filters = { predicate: (q: { queryKey: readonly unknown[] }) => localized.includes(String(q.queryKey[0])) }
    void cache.cancelQueries(filters)
    cache.removeQueries({ ...filters, type: 'inactive' })
    void cache.invalidateQueries(filters)
  })
}

export function useSaveTMDB() {
  const cache = useQueryClient()
  return async (key: 'region' | 'language', value: string) => {
    const next = await request<TMDBPreferences>('tmdb-preferences', undefined, { [key]: value })
    await cache.cancelQueries({ queryKey })
    cache.setQueryData(queryKey, next)
  }
}
