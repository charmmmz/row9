import { computed, ref, inject, provide, watch, type InjectionKey, type Ref } from 'vue'
import { useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/vue-query'
import { allowed, request, session, validFilmId, type Download, type Film } from './api'
import { filmRecords, type Inbox } from './activity'
import { createStreamPreferences } from './streamPreferences'
import { useDownloadFeed } from './downloadFeed'
import type { FilmSubscription, Specs } from './filmStatus'
import type { Caption } from './subtitles'
import type { Credit } from './discoverModel'
import { filmPresentation, libraryCatalog, type LibraryMetadata } from './libraryMetadata'
import { logoKey, useTitleLogo, type LogoSources } from './titleLogo'

// The search list and the phone sheet can be mounted at the same time.
const filmFeed: InjectionKey<{ feed: ReturnType<typeof useDownloadFeed>; viewers: Ref<number> }> =
  Symbol('filmFeed')

export function provideFilmFeed() {
  const viewers = ref(0)
  const feed = useDownloadFeed(() => viewers.value > 0, true)
  provide(filmFeed, { feed, viewers })
}

export function useFilmFeed(enabled: () => boolean) {
  const { feed, viewers } = inject(filmFeed)!
  watch(
    enabled,
    (active, _, cleanup) => {
      if (!active) return
      viewers.value++
      cleanup(() => {
        viewers.value--
      })
    },
    { immediate: true },
  )
  return feed
}

export const streamPreferences = createStreamPreferences(session.scope)
export type FilmTab = '概览' | '季集' | '版本与文件' | '任务记录'
export type Catalog = Film & {
  logo?: string
  premiere?: string
  countries?: string[]
  languages?: string[]
  last_aired?: { season: number; episode: number }
  cast?: string[]
  directors?: string[]
  people?: Credit[]
  seasons?: { number: number; total?: number; date?: string }[]
  related?: Film[]
  imdb_id?: string
  vote?: number
}
export type VersionSpecs = {
  basis: 'release' | 'server' | 'filename' | 'unknown'
  res: string
  hdr: string
  codec: string
  source: string
  audio: string
  subs: string
}
export type AudioTrack = {
  id: number
  label: string
  title?: string
  commentary?: boolean
  codec: string
  spatial: string
  layout: string
  channel_label?: string
  language: string
  channels: number | null
  bitrate: number | null
  lossless: boolean | null
  is_default: boolean
  is_best: boolean
}
export type StreamField = { label: string; value: string; unit?: string }
export type StreamDetails = { video: StreamField[]; audio: Record<string, StreamField[]> }
export type StreamProbe = { kind: 'MOV' | 'TV'; item: string; season: number; key: string }
export type Version = Specs & {
  cut?: { name: string; label: string; matched?: string }
  original_file?: string
  specs?: VersionSpecs
  video_detail?: string
  stream_details?: StreamDetails
  stream_probe?: StreamProbe
  audio_tracks?: AudioTrack[]
  default_audio?: string | null
  best_audio?: string | null
  inferred?: string[]
  inference_note?: string
  lossless_surround?: boolean
  source?: string
  file_key?: string
  item_id?: string
  chinese?: boolean | null
  file: string
  folder: string
  range: string
  audio: string[]
  subtitles: Caption[] | null
  url: string
}
export type Holdings = {
  metadata?: LibraryMetadata
  server: string
  media_server?: string
  item_id?: string
  local: boolean
  complete: boolean
  versions: Version[]
  episodes: Record<string, Version[]>
  url: string
}

export function seasonNumber(value?: string | number) {
  const match = String(value || '').match(/^S?(\d{1,3})$/i)
  return match ? Number(match[1]) : 0
}

export function episodeTask(tasks: Download[], season: number, ep: number) {
  return tasks.find((t) => {
    const capture = t.target?.match(/^E(\d+)(?:–(\d+))?$/)
    return (
      t.season === season && capture && ep >= Number(capture[1]) && ep <= Number(capture[2] || capture[1])
    )
  })
}

export function useFilmMedia(seed: Film, season: Ref<number>) {
  // A panel is keyed by its film. Different providers and media types have independent caches.
  const kind = seed.type || 'MOV'
  const id = String(seed.tmdbid || '')
  const numeric = /^[1-9]\d{0,15}$/.test(id)
  const valid = validFilmId(id)
  const key = kind + ':' + id
  const info = useQuery({
    queryKey: ['film-info', key],
    enabled: valid,
    queryFn: ({ signal }) => request<Catalog>('films/' + kind + '/' + id + '/info', signal),
    staleTime: 600000,
  })
  const libraryId = numeric ? id : 'local'
  const canLoad = allowed('我的媒体库') && (numeric || !!seed.item_id)
  const library = useQuery({
    queryKey: ['film-library', kind, libraryId, seed.item_id, season, 'metadata'] as const,
    enabled: canLoad,
    queryFn: ({ queryKey, signal }) => {
      const params = new URLSearchParams({ season: String(queryKey[4]), metadata: '1' })
      if (seed.item_id) params.set('item', seed.item_id)
      return request<Holdings>('films/' + kind + '/' + libraryId + '/library?' + params, signal)
    },
    // Recheck the current Jellyfin revision when reopening a detail, even within 30 seconds.
    staleTime: 0,
    refetchOnWindowFocus: true,
  })
  const metadata = computed(() => canLoad ? library.data.value?.metadata : undefined)
  // The logo belongs to the series, not the season being refreshed.
  const logos = computed<LogoSources>((previous) => {
    if (canLoad && library.isPending.value) return previous ?? { pending: true }
    return { local: metadata.value?.logo, online: info.data.value?.logo, pending: valid && info.isPending.value }
  })
  const logo = useTitleLogo(logoKey(seed, session.scope, canLoad), () => logos.value)
  const catalog = computed(() => libraryCatalog(seed, info.data.value, metadata.value))
  const film = computed<Film>(() => {
    const stock = library.data.value
    return {
      ...filmPresentation(seed, info.data.value, metadata.value),
      type: kind,
      local: stock?.local ?? seed.local,
      item_id: stock?.item_id ?? seed.item_id,
      media_server: stock?.media_server || stock?.server || seed.media_server,
      media_server_url: stock ? stock.url : seed.media_server_url,
    }
  })
  return { seed, key, kind, id, valid, numeric, canLoad, film, catalog, metadata, logo, info, library }
}

export function useFilmSubscriptions(film: () => Film | undefined) {
  return useQuery(() => {
    const item = film()
    const kind = item?.type || 'MOV'
    const id = String(item?.tmdbid || '')
    return {
      queryKey: ['film-subscriptions', kind + ':' + id],
      enabled: validFilmId(id) && allowed('订阅管理'),
      queryFn: ({ signal }) =>
        request<{ items: FilmSubscription[]; mid?: string }>('films/' + kind + '/' + id + '/subscriptions', signal),
      staleTime: 15000,
    }
  })
}

export function useFilmDetail(seed: Film, season: Ref<number>) {
  const media = useFilmMedia(seed, season)
  const { kind, valid } = media
  const canFollow = valid && allowed('订阅管理')
  const subs = useFilmSubscriptions(() => seed)
  const subscriptions = computed(() => canFollow ? subs.data.value?.items ?? [] : [])
  const currentSub = computed(() =>
    subscriptions.value.find((sub) => kind === 'MOV' || seasonNumber(sub.season) === season.value),
  )
  return { ...media, canFollow, subs, currentSub, subscriptions }
}

// Use the same first page to decide whether to offer the tab and to render it.
export function useFilmRecords(key: string, enabled: () => boolean, viewing: Ref<boolean>) {
  const query = useInfiniteQuery({
    queryKey: ['activity', 'film', key],
    enabled: computed(enabled),
    initialPageParam: 0,
    queryFn: ({ pageParam, signal }) => {
      const params = new URLSearchParams({ film: key })
      if (pageParam) params.set('before', String(pageParam))
      else params.set('history', '1')
      return request<Inbox>('activity?' + params, signal)
    },
    getNextPageParam: (p) => (p.more ? p.items.at(-1)?.revision : undefined),
    staleTime: 0,
    refetchInterval: computed(() => viewing.value ? 12000 : false),
    refetchOnWindowFocus: viewing,
  })
  const records = computed(() => filmRecords(query.data.value?.pages))
  return { ...query, records }
}

export function useSubscriptionChange() {
  const cache = useQueryClient()
  const saving = ref(false)
  const error = ref('')
  async function change(film: Film, season?: number, sub?: FilmSubscription) {
    if (saving.value) return false
    const part = film.type === 'TV' ? seasonNumber(sub?.season) || season : undefined
    const label = '《' + (film.display_title || film.title) + '》' + (part ? '第 ' + part + ' 季' : '')
    if (
      !window.confirm(
        sub
          ? '取消' + label + '的共享订阅？'
          : '订阅' + label + '？全站共享，可能自动下载。',
      )
    )
      return false
    saving.value = true
    error.value = ''
    try {
      await request('films/subscription', undefined, {
        id: String(film.tmdbid),
        type: film.type || 'MOV',
        title: film.title,
        operation: sub ? 'remove' : 'add',
        season: sub ? sub.season : part,
        subscription: sub?.id,
      })
      await Promise.all(
        ['films', 'film-subscriptions', 'following'].map((k) => cache.invalidateQueries({ queryKey: [k] })),
      )
      return true
    } catch (e) {
      error.value = (e as Error).message
      return false
    } finally {
      saving.value = false
    }
  }
  return { saving, error, change }
}
