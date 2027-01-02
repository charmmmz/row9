import { computed, inject, provide, ref, reactive, watch, type InjectionKey } from 'vue'
import { useRoute } from 'vue-router'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { allowed, request, type Download } from './api'
import { listFormats, releaseFormats } from './library'
import { queueProgress, scheduleActions, type ScheduleAction } from './queueModel'
import type { Activity, Stage } from './activity'
import { digits, formatBytes as bytes } from './fileSize'

export { bytes, digits }

export type Job = Download & {
  identity: string
  client: string
  complete: boolean
  title?: string
  type?: 'MOV' | 'TV'
  tmdbid?: string
  year?: string
  episode?: string
  image?: string
  backdrop?: string
  size: number
  up: number
  down: number
  uploaded: number
  added: number
  seeds?: number
  peers?: number
  ratio: number
  queuePosition?: number | null
  forced?: boolean
  controls?: string[]
  specs?: { basis: string; res?: string; hdr?: string; audio?: string }
  eta?: number
  finished?: number
  resolution?: string
  activity?: number
  issue?: boolean
  plan?: Activity['plan']
  removal?: Activity['removal']
  failure?: string
  retry?: boolean
  stage?: Stage
  delivery?: 'save' | 'link'
  date?: string
  site?: string
}
export type JobFile = { name: string; size: number }
export type Choice = { id: string; label: string }
export type DownloadDisk = Choice & { free: number | null; used?: number | null; total?: number | null }
export type Snapshot = { clients: Choice[]; client: string; items: Job[] }
export const destination = (job?: Job) => ({
  path: '/downloads',
  query: {
    id: job?.id,
    added: job?.added || undefined,
    view: job?.complete ? 'seed' : undefined,
    client: job?.client,
  },
})
export const payload = (job: Job) => ({ client: job.client, id: job.id, identity: job.identity })
export const act = <T = unknown>(op: string, params: Record<string, unknown>, signal?: AbortSignal) =>
  request<T>('downloads/manager/' + op, signal, params)
export const speed = (n?: number) => bytes(n || 0) + '/s'
export const eta = (n?: number) =>
  !n || n < 0 || n >= 8640000
    ? ''
    : n < 60
      ? '少于 1 分钟'
      : n < 3600
        ? '约 ' + Math.ceil(n / 60) + ' 分钟'
        : '约 ' + digits(n / 3600) + ' 小时'
export const description = (t: Job) =>
  t.state === 'Metadata'
    ? '等待元数据'
    : t.date
      ? '下载记录'
      : t.state === 'Stoped'
        ? '已暂停'
        : t.state === 'Error'
          ? '异常'
          : t.state === 'Queued'
            ? '排队中'
            : t.state === 'Checking'
              ? '校验中'
              : t.complete
                ? t.up
                  ? '上传中'
                  : '等待连接'
                : '下载中'
// A download name can describe multiple streams. It cannot establish a default audio track.
export function queueFormats(t: Job) {
  if (t.specs?.basis === 'release') {
    const { res, hdr, audio } = t.specs
    return releaseFormats({ res: res || t.resolution, hdr, audio: audio?.includes('/') ? undefined : audio })
  }
  const name = t.name || ''
  const resolution = t.resolution || name.match(/\b(2160p|1080p|720p|576p|480p|4k|uhd)\b/i)?.[1]
  const effect = /\b(DV|DoVi|Dolby[ .-]?Vision)\b/i.test(name) ? 'vision'
    : /\bHDR10(?:plus|\+)/i.test(name) ? 'plus' : /\bHDR10\b/i.test(name) ? 'hdr' : undefined
  return listFormats({ resolution: resolution?.toLowerCase() === 'uhd' ? '4K' : resolution, effect })
}
export const jobTitle = (job: Job) =>
  job.title ||
  (/^(?:[a-f0-9]{40}|[a-f0-9]{64})$/i.test(job.name) ? '磁力任务 · ' + job.name.slice(0, 8) : '') ||
  job.name?.split(/[ ._-](?:19\d\d|20\d\d|S\d{1,2}E|2160p|1080p|720p)/i)[0].replace(/[._]/g, ' ') ||
  job.name
const key: InjectionKey<ReturnType<typeof provideQueue>> = Symbol('queue')
export function provideQueue() {
  const route = useRoute(),
    cache = useQueryClient()
  const open = ref(false),
    client = ref(''),
    message = ref(''),
    busy = reactive(new Set<string>())
  const managing = computed(() => route.path === '/downloads')
  watch(
    () => route.query.client,
    (v) => {
      if (managing.value && typeof v === 'string') client.value = v
    },
    { immediate: true },
  )
  const query = useQuery({
    queryKey: computed(() => ['manager', client.value] as const),
    queryFn: ({ signal, queryKey }) =>
      request<Snapshot>('downloads/manager?client=' + encodeURIComponent(queryKey[1]), signal),
    enabled: allowed('下载管理'),
    staleTime: 0,
    refetchOnWindowFocus: true,
    refetchInterval: computed(() => (open.value || managing.value ? 3000 : 30000)),
  })
  const rows = computed(() => query.data.value?.items || [])
  // Acknowledged commands can precede the downloader's next snapshot.
  const awaiting = reactive(new Map<string, string>())
  watch(rows, (jobs) => {
    for (const [identity, state] of awaiting) {
      const job = jobs.find((item) => item.identity === identity)
      if (!job || job.state !== state) awaiting.delete(identity)
    }
  })
  const running = computed(() => rows.value.filter((t) => !t.complete))
  const overall = computed(() => queueProgress(running.value))
  const totals = computed(() =>
    rows.value.reduce((a, t) => ({ down: a.down + (t.down || 0), up: a.up + (t.up || 0) }), {
      down: 0,
      up: 0,
    }),
  )
  const refresh = async () => {
    await Promise.all([
      query.refetch(),
      cache.invalidateQueries({ queryKey: ['activity'] }),
      cache.invalidateQueries({ queryKey: ['activityCount'] }),
      cache.invalidateQueries({ queryKey: ['download-history'] }),
    ])
  }
  watch([open, managing], ([a, b]) => {
    if (allowed('下载管理') && (a || b)) query.refetch({ cancelRefetch: false })
  })
  async function control(task: Job, schedule?: ScheduleAction) {
    if (!task.identity || task.nomenu || busy.has(task.id) || query.error.value) return
    if (schedule && !scheduleActions(task).includes(schedule)) return
    if (task.state === 'Error' && !task.retry) return
    const action = schedule ?? (task.state === 'Error' ? 'retry' : task.state === 'Stoped' ? 'resume' : 'pause')
    busy.add(task.id)
    awaiting.delete(task.identity)
    message.value = ''
    try {
      await act(action, payload(task))
      await refresh()
      if (!schedule && rows.value.find((t) => t.identity === task.identity)?.state === task.state)
        awaiting.set(task.identity, task.state)
    } catch (e) {
      message.value = (e as Error).message
    } finally {
      busy.delete(task.id)
    }
  }
  const state = { query, rows, totals, running, overall, open, client, message, busy, awaiting, control, refresh }
  provide(key, state)
  return state
}
export function useQueue() {
  return inject(key)!
}
