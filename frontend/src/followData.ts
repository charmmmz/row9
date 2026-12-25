import { computed, onUnmounted, shallowReactive, watch, type Ref } from 'vue'
import { useQueries, useQueryClient } from '@tanstack/vue-query'
import { request, allowed, type Download } from './api'
import { useFilmFeed, type Holdings } from './filmDetail'
import { episodes, key, type Air, type Work } from './following'

// Keep room for foreground requests even with a large subscription list.
let active = 0
const waiting: (() => void)[] = []
async function limited<T>(path: string, signal: AbortSignal) {
  if (active >= 4) await new Promise<void>((resolve) => waiting.push(resolve))
  else active++
  try {
    signal.throwIfAborted()
    return await request<T>(path, signal)
  } finally {
    const next = waiting.shift()
    if (next) next()
    else active--
  }
}
export function useSeasonData(works: Ref<Work[]>, today: Ref<string>, savedDates: (work: Work) => Air[] | undefined) {
  const watchJobs = allowed('下载管理') && allowed('资源搜索')
  const feed = useFilmFeed(() => watchJobs && works.value.length > 0)
  const client = useQueryClient()
  const checking = shallowReactive(new Map<string, Download>())
  const timers = new Set<number>()
  // A removed download may still be in transit to Jellyfin. Recheck only the
  // affected film, and keep those episodes out of the missing list meanwhile.
  watch(
    () => Array.from(feed.tasks.values()),
    (_, before) => {
      for (const t of before) {
        if (
          !t.film_key ||
          feed.tasks.has(t.id) ||
          !works.value.some((w) => w.type + ':' + w.tmdbid === t.film_key)
        )
          continue
        checking.set(t.id, t)
        const queryKey = ['film-library', ...t.film_key.split(':')]
        client.invalidateQueries({ queryKey })
        const timer = window.setTimeout(async () => {
          timers.delete(timer)
          await client.invalidateQueries({ queryKey })
          if (checking.get(t.id) === t) checking.delete(t.id)
        }, 45000)
        timers.add(timer)
      }
    },
  )
  onUnmounted(() => timers.forEach((timer) => clearTimeout(timer)))
  const agenda = useQueries({
    queries: computed(() =>
      works.value.map((w) => ({
        queryKey: ['schedule', key(w)],
        enabled: !savedDates(w) && !!w.tmdbid && (w.type === 'MOV' || (w.season > 0 && /^\d+$/.test(w.tmdbid))),
        queryFn: ({ signal }: { signal: AbortSignal }) =>
          limited<{ episodes: Air[] }>(
            'following/schedule/' + w.type + '/' + w.tmdbid + '/' + w.season,
            signal,
          ),
        staleTime: 600000,
        refetchOnWindowFocus: true,
      })),
    ),
  })
  const library = useQueries({
    queries: computed(() =>
      works.value.map((w) => ({
        queryKey: ['film-library', w.type, w.tmdbid, undefined, w.season || 1],
        enabled: allowed('我的媒体库') && /^\d+$/.test(w.tmdbid) && (w.type === 'MOV' || w.season > 0),
        queryFn: ({ signal }: { signal: AbortSignal }) =>
          limited<Holdings>(
            'films/' + w.type + '/' + w.tmdbid + '/library?season=' + (w.season || 1),
            signal,
          ),
        staleTime: 45000,
        refetchOnWindowFocus: true,
      })),
    ),
  })
  const entries = computed(() => {
    const tasks =
      watchJobs && !feed.waiting.value && !feed.failure.value ? Array.from(feed.tasks.values()) : undefined
    return new Map(
      works.value.map((w, i) => {
        const calendar = agenda.value[i],
          shelf = library.value[i]
        const stock = shelf?.isError ? undefined : shelf?.data
        const saved = savedDates(w)
        const dates = saved ?? calendar?.data?.episodes ?? []
        const list = episodes(w, dates, stock, tasks, today.value, Array.from(checking.values()))
        return [
          key(w),
          {
            list,
            stock,
            loading: (!saved && !!calendar?.isFetching) || !!shelf?.isFetching,
            failed: (!saved && !!calendar?.isError) || !!shelf?.isError,
            partial: !dates.length || !stock?.complete || !tasks || list.some((ep) => ep.state === 'unknown'),
          },
        ]
      }),
    )
  })
  const retry = () => {
    for (const q of [...agenda.value, ...library.value]) if (q.isError) q.refetch()
    if (feed.failure.value) feed.refresh()
  }
  return { entries, feed, retry }
}
export type SeasonData = ReturnType<typeof useSeasonData>
