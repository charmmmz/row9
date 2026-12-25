import { computed, ref, onMounted, onBeforeUnmount } from 'vue'
import { useQueryClient } from '@tanstack/vue-query'
import { request, allowed } from './api'
import type { Activity } from './activity'
import type { DownloadDisk } from './queue'

export type Options = { setting: string; disk: string; method: 'link' | 'save'; rename: boolean }
type Receipt = Pick<Activity, 'id' | 'revision' | 'state' | 'live' | 'client'> & {
  options: Options & { episodePack?: boolean }
}
type Review = Partial<Options> & {
  episodePack?: boolean
  libraryRoot?: string
  reference: string
  title: string
  original?: string
  year: string
  episode: string
  backdrop: string
  tmdbBackdrop?: string
  size: number
  task: Receipt | null
  profiles?: { id: string; label: string }[]
  disks?: DownloadDisk[]
  ticket?: string
  issue?: string
  paused?: boolean
  download?: string
  destination?: string
  canOrganize?: boolean
  conflict?: string
  suffix?: string
  linkUnavailable?: string
}
type Result = { task: Receipt | null }
const path = 'downloads/confirm/'
export function useConfirmation(search: string, id: number) {
  const client = useQueryClient()
  const review = ref<Review>()
  const task = ref<Receipt>()
  const busy = ref<'preview' | 'submit' | 'verify' | 'pause' | 'resume'>()
  const error = ref('')
  const uncertain = ref(false)
  const active = ref(true)
  const canDownload = allowed('下载管理')
  const options = computed(() => {
    const r = review.value
    return { setting: r?.setting, disk: r?.disk, method: r?.method, rename: r?.rename }
  })
  const profile = computed(() => review.value?.profiles?.find((p) => p.id === review.value?.setting))
  const disk = computed(() => review.value?.disks?.find((p) => p.id === review.value?.disk))
  const remaining = computed(() =>
    disk.value?.free == null ? null : disk.value.free - (review.value?.size || 0),
  )
  let timer: number | undefined
  let poll = false
  let version = 0
  const controller = new AbortController()
  function track(value: Receipt) {
    const changed = task.value?.revision !== value.revision
    task.value = value
    uncertain.value = value.state === 'manual'
    if (changed) client.invalidateQueries({ queryKey: ['activity'] })
    window.clearTimeout(timer)
    if (active.value && ['submitted', 'running', 'queued', 'paused', 'awaiting'].includes(value.state)) {
      timer = window.setTimeout(() => verify(true), 4500)
    }
  }
  async function preview(change: Partial<Options> = {}) {
    if (!canDownload || busy.value || task.value) return
    busy.value = 'preview'
    error.value = ''
    const next = { ...options.value, ...change }
    if (change.setting) delete next.disk
    if (change.setting || change.disk || change.method) next.rename = false
    try {
      const result = await request<Review>(path + 'preview', controller.signal, { search, id, ...next })
      if (!active.value) return
      review.value = result
      uncertain.value = false
      if (result.task) track(result.task)
    } catch (e) {
      error.value = (e as Error).message
      review.value = undefined
    } finally {
      busy.value = undefined
    }
  }
  async function submit() {
    const ticket = review.value?.ticket
    if (!ticket || busy.value || task.value || uncertain.value) return
    busy.value = 'submit'
    error.value = ''
    try {
      // The server owns the claim even if this page is closed mid-request.
      const result = await request<Result>(path + 'submit', undefined, {
        search,
        id,
        ...options.value,
        ticket,
      })
      if (!result.task) throw new Error('下载器未返回明确结果')
      track(result.task)
    } catch (e) {
      const status = (e as { status?: number }).status
      uncertain.value = !status || status >= 500
      error.value = (e as Error).message
      if (review.value) review.value.ticket = undefined
    } finally {
      busy.value = undefined
    }
  }
  async function verify(quiet = false) {
    if (busy.value || poll || !review.value) return
    if (!quiet) busy.value = 'verify'
    poll = true
    const sequence = version
    try {
      const result = await request<Result>(path + 'status', controller.signal, {
        reference: review.value.reference,
      })
      if (!active.value || sequence !== version) return
      error.value = ''
      if (result.task) track(result.task)
      else {
        error.value = '暂未找到提交记录，请稍后再次核对。'
        uncertain.value = true
      }
    } catch (e) {
      if (sequence === version) error.value = (e as Error).message
    } finally {
      poll = false
      if (!quiet) busy.value = undefined
    }
  }
  async function control(operation: 'pause' | 'resume') {
    const item = task.value
    if (!item || busy.value) return
    window.clearTimeout(timer)
    version++
    busy.value = operation
    error.value = ''
    try {
      await request('activity/action', undefined, { operation, id: item.id, revision: item.revision })
      busy.value = undefined
      if (active.value) {
        if (poll) timer = window.setTimeout(() => verify(), 600)
        else await verify()
      }
    } catch (e) {
      error.value = (e as Error).message
    } finally {
      busy.value = undefined
    }
  }
  onMounted(() => preview())
  onBeforeUnmount(() => {
    active.value = false
    controller.abort()
    window.clearTimeout(timer)
  })
  return {
    review,
    task,
    busy,
    error,
    uncertain,
    canDownload,
    profile,
    disk,
    remaining,
    preview,
    submit,
    verify,
    control,
  }
}
