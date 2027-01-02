<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import ActivityFormats from './ActivityFormats.vue'
import { computed, nextTick, onUnmounted, ref, watch } from 'vue'
import { useInfiniteQuery, useQuery, useQueryClient, type InfiniteData } from '@tanstack/vue-query'
import { useRoute, useRouter } from 'vue-router'
import {
  Bell,
  CheckCheck,
  BookmarkCheck,
  ChevronRight,
  ChevronLeft,
  ChevronDown,
  ListChecks,
  Search,
  X,
  Undo2,
  CircleCheck,
  CircleAlert,
  Clock3,
  FileVideo,
  Ticket as TicketIcon,
  ArrowDown,
  ArrowUp,
  List,
} from '@lucide/vue'
import { allowed, request, session, type Film } from './api'
import { searchNotice } from './filmLookup'
import { destination, jobTitle, useQueue } from './queue'
import { extraQueueIssues, matchesQueueJob } from './queueModel'
import {
  day,
  time,
  task,
  tabs,
  activityLabel,
  status,
  toolsLink,
  reviewLabel,
  type ReviewOutcome,
  type Activity,
  type Ticket,
  type Inbox,
  type ReleaseAlert,
  type Tab,
} from './activity'
import ActivityDetail from './ActivityDetail.vue'
import MovieTicket from './MovieTicket.vue'
import { useCoverPreload } from './useCoverPreload'
import InlineReveal from './InlineReveal.vue'
import { shortDay } from './following'
import FileReview from './FileReview.vue'
import ActivityTools from './ActivityTools.vue'
import Poster from './Poster.vue'
import Notice from './Notice.vue'
import DownloadRing from './DownloadRing.vue'
import { reviewFilename, reviewRef, reviewSelection, reviewQuery } from './reviewSelection'

const emit = defineEmits<{ details: [film: Film]; manage: [film: Film] }>()
const route = useRoute()
const router = useRouter()
const cache = useQueryClient()
const downloads = allowed('下载管理')
const canReviewFiles = session.admin && allowed('媒体整理')
const canManage = downloads || allowed('媒体整理')
const queue = useQueue()
const unmatched = useQuery({
  queryKey: ['activity-unmatched'],
  enabled: canReviewFiles,
  queryFn: ({ signal }) => request<{ items: { id: number; path: string }[] }>('activity/unmatched', signal),
  staleTime: 0,
  gcTime: 0,
  refetchOnWindowFocus: true,
  refetchInterval: 15000,
})
const files = computed(() => canReviewFiles ? unmatched.data.value?.items ?? [] : [])
const failures = computed(() => downloads ? extraQueueIssues(queue.rows.value) : [])
const extraIssues = computed(() => failures.value.length + files.value.length)
const tools = computed(() => route.path === '/downloads')
function routeFilter(): Tab {
  if (route.path === '/activity/issues') return 'issues'
  const tab = route.query.tab
  if (tab === 'watched' && session.watchedActivity) return tab
  return tab === 'watchable' || tab === 'active' || tab === 'unread' ? tab : 'all'
}
const filter = ref<Tab>(routeFilter())
const sizeQuery = matchMedia('(max-width:800px)')
const mobile = ref(sizeQuery.matches)
function resized() {
  mobile.value = sizeQuery.matches
}
sizeQuery.addEventListener('change', resized)
onUnmounted(() => sizeQuery.removeEventListener('change', resized))
const deferred = ref<number[]>([])
const outcomes = ref<ReviewOutcome[]>([])
const last = ref<ReviewOutcome>()
const wrapping = ref(false)
const finished = ref(false)
const reviewKey = ref(0)
const restored = reviewQuery(route.query)
const query = ref(restored.filter||'')
const search = ref(query.value)
const checked = ref(reviewSelection(restored.checked))
const input = ref<HTMLInputElement>()
const searchTrigger = ref<HTMLButtonElement>()
const finding = ref(!!query.value)
const selected = ref<Activity>()
const undo = ref('')
const message = ref('')
const marking = ref(false)
const phoneDetail = computed(() => !!route.query.task)
const listMode = ref(false)
const oldest = ref(false)
const ticketTab = computed(() => filter.value === 'watched' && session.movieTickets)
const gallery = computed(() => ticketTab.value && !listMode.value)
const initialRating = ref<{id:number;stars:number}>()
const searchKey = computed(() => ['activity', filter.value, search.value, ticketTab.value && oldest.value] as const)
const results = useInfiniteQuery({
  queryKey: searchKey,
  initialPageParam: 0,
  enabled: computed(() => !tools.value),
  queryFn: ({ signal, pageParam, queryKey }) => {
    const params = new URLSearchParams({ tab: queryKey[1], q: queryKey[2] })
    if (session.releaseAlerts) params.set('alerts', '1')
    if (session.watchedActivity) params.set('watched', '1')
    if (queryKey[3]) params.set('oldest', '1')
    if (queryKey[1] === 'issues' && queryKey[2] && downloads && allowed('资源搜索') && allowed('我的媒体库'))
      params.set('queue', '1')
    if (pageParam) params.set('before', String(pageParam))
    return request<Inbox>('activity?' + params, signal)
  },
  getNextPageParam: (page) => (page.more ? page.items.at(-1)?.revision : undefined),
  refetchInterval: 12000,
  refetchOnWindowFocus: true,
  staleTime: 0,
})
const summary = computed(() => results.data.value?.pages[0])
const releases = computed(() => summary.value?.releases ?? [])
const showReleases = ref(false)
function openRelease(item: ReleaseAlert, subscribe = false) {
  if (item.unread) void mark('release', undefined, item.id)
  const film: Film = { ...item.film, initialTab: '概览' }
  if (subscribe) emit('manage', film)
  else openDetails(film)
}
// The server total is independent of the active filter and search.
const taskIssues = ref(0)
const issueCount = computed(() => taskIssues.value + extraIssues.value)
const issueTab = computed(() => filter.value === 'issues')
const shownFailures = computed(() => {
  if (!issueTab.value) return []
  const keys = new Set(summary.value?.queueKeys)
  return failures.value.filter(job => matchesQueueJob(job, jobTitle(job), search.value, keys))
})
const shownFiles = computed(() => {
  if (!issueTab.value) return []
  const word = search.value.toLowerCase()
  return files.value
    .filter(file => file.path.toLowerCase().includes(word))
    .map(file => ({ ...file, ...reviewFilename(file.path) }))
})
const waiting = computed(() => results.isPending.value || (issueTab.value && (
  (canReviewFiles && unmatched.isPending.value) || (downloads && queue.query.isPending.value)
)))
// A failed next page belongs to the existing pager, never to the first page.
const loadError = computed(() => (!results.isFetchNextPageError.value && results.error.value) || (issueTab.value && (
  (canReviewFiles && unmatched.error.value) || (downloads && queue.query.error.value)
)) || null)
function retryInbox() {
  if (results.error.value && !results.isFetchNextPageError.value) void results.refetch()
  if (issueTab.value && canReviewFiles && unmatched.error.value) void unmatched.refetch()
  if (issueTab.value && downloads && queue.query.error.value) void queue.query.refetch()
}
watch(summary, (data) => {
  if (!data) return
  taskIssues.value = data.issues
  cache.setQueryData(['activityCount'], { unread: data.unread })
}, { immediate: true })
const rows = computed(() => {
  const list = results.data.value?.pages.flatMap((p) => p.items) || []
  const seen = new Set<number>()
  const unique = list.filter((row) => !seen.has(row.id) && seen.add(row.id))
  if (filter.value !== 'issues') return unique
  const weight = (row: Activity) => (deferred.value.includes(row.id) ? 2 : row.review ? 0 : 1)
  return unique.sort((a, b) => weight(a) - weight(b))
})
const { root: feed, intent, cancel: cancelIntent } = useCoverPreload(() => rows.value)
const current = computed(() => {
  const target = Number(route.query.task) || selected.value?.id || Number(route.query.focus)
  return (
    rows.value.find((row) => row.id === target) ||
    (selected.value &&
    selected.value.id === target &&
    (!selected.value.review || filter.value === 'unread' || phoneDetail.value)
      ? selected.value
      : undefined) ||
    (phoneDetail.value ? undefined : rows.value[0])
  )
})
function openDetails(film: Film) {
  // Keep the initial desktop selection even when a new task arrives behind the dialog.
  selected.value = current.value
  emit('details', film)
}
const ticketOpen = computed(() => phoneDetail.value && current.value?.ticket)
const ticketIndex = computed(() => rows.value.findIndex(row => row.id === current.value?.id))
function openTicket(item:Activity, stars?:number, replace=false) {
  initialRating.value = stars ? {id:item.id,stars} : undefined
  selected.value = item
  if (item.unread) void mark('read', item)
  const to = {path:route.path,query:{...route.query,task:item.id}}
  if (replace) void router.replace(to)
  else void router.push(to)
}
function ticketSaved(item:Activity,ticket:Ticket) {
  if (selected.value?.id===item.id) selected.value={...selected.value,ticket}
  if (initialRating.value?.id===item.id) initialRating.value=undefined
  void cache.invalidateQueries({queryKey:['activity']})
}
async function nextTicket() {
  const id = current.value?.id
  if (!rows.value[ticketIndex.value+1] && results.hasNextPage.value)
    await results.fetchNextPage()
  const next = rows.value[ticketIndex.value+1]
  if (next && ticketOpen.value && current.value?.id === id && ticketIndex.value >= 0)
    openTicket(next,undefined,true)
}
const batchAvailable = computed(() => issueTab.value && canReviewFiles)
const eligible=computed(()=>rows.value.filter(r=>r.review==='identify').map(reviewRef))
const marked=computed(()=>checked.value.filter(v=>eligible.value.includes(v)))
const context=computed(()=>({
  filter:search.value||undefined,focus:current.value?.id?String(current.value.id):undefined,
  checked:marked.value.join(',')||undefined,
}))
async function openBatch(){
  const initial = context.value.checked || (current.value?.review==='identify'?reviewRef(current.value):undefined)
  const saved={...context.value,checked:initial}
  await router.replace({path:'/activity/issues',query:saved})
  await router.push({path:'/files',query:{tab:'unknown',issues:'1',...saved}})
}
const groups = computed(() => {
  const output = new Map<string, Activity[]>()
  for (const item of rows.value) {
    const key =
      filter.value === 'issues'
        ? deferred.value.includes(item.id)
          ? '稍后处理'
          : '待核对任务'
        : day(item.events[0].time)
    if (!output.has(key)) output.set(key, [])
    output.get(key)!.push(item)
  }
  return output
})
let timer: number
watch(query, (value) => {
  clearTimeout(timer)
  timer = window.setTimeout(() => {
    search.value = value.trim()
  }, 230)
})
onUnmounted(() => clearTimeout(timer))
watch([filter, search], () => {
  showReleases.value = false
  checked.value=[]
  selected.value = undefined
  message.value = ''
})
watch([() => route.path, () => route.query.tab], () => {
  if (tools.value) return
  filter.value = routeFilter()
  finished.value = false
  last.value = undefined
})
const itemPath = (id: number) => 'activity?item=' + id + (session.watchedActivity ? '&watched=1' : '')
watch(
  () => route.query.task,
  async (id, previous) => {
    if (!id) {
      if (previous && !tools.value) {
        await nextTick()
        feed.value?.querySelector<HTMLButtonElement>('[data-entry="' + Number(previous) + '"]')?.focus({ preventScroll: true })
      }
      return
    }
    const target = Number(id)
    if (selected.value?.id === target) return
    const data = await request<Inbox>(itemPath(target)).catch(() => null)
    if (Number(route.query.task) !== target) return
    if (data?.items[0]) selected.value = data.items[0]
    else back()
  },
  { immediate: true },
)
function back() {
  initialRating.value = undefined
  if (window.history.state?.back?.startsWith('/activity')) router.back()
  else router.replace({ path: route.path, query: { ...route.query, task: undefined } })
}
function resetFilters() {
  changeFilter('all')
  query.value = ''
}
function changeFilter(key: Tab) {
  finished.value = false
  last.value = undefined
  filter.value = key
  router.push({
    path: key === 'issues' ? '/activity/issues' : '/activity',
    query: { tab: key === 'all' || key === 'issues' ? undefined : key },
  })
}
function toggleSearch() {
  finding.value = !finding.value
  if (finding.value) nextTick(() => input.value?.focus())
  else {
    query.value = ''
    searchTrigger.value?.focus()
  }
}
async function refresh() {
  await cache.invalidateQueries({ queryKey: ['activity'] })
  await cache.invalidateQueries({ queryKey: ['activityCount'] })
}
async function mark(operation: string, item?: Activity, release?: string) {
  if (marking.value) return
  marking.value = true
  message.value = ''
  try {
    const result = await request<{ batch?: string }>('activity/read', undefined, {
      operation,
      id: item?.id,
      revision: item?.revision ?? summary.value?.revision,
      batch: undo.value,
      watched: session.watchedActivity,
      releases: release ? [release] : operation === 'all' ? summary.value?.releaseUnread : undefined,
    })
    undo.value = result.batch || ''
    if (item && selected.value?.id === item.id) selected.value = { ...item, unread: operation === 'unread' }
    if (!item && filter.value === 'unread') selected.value = undefined
    await refresh()
  } catch (e) {
    message.value = (e as Error).message
    await results.refetch()
  } finally {
    marking.value = false
  }
}
async function acted(item: Activity) {
  const response = await request<Inbox>(itemPath(item.id))
  if (response.items[0] && current.value?.id === item.id) selected.value = response.items[0]
  await refresh()
}
function select(item: Activity) {
  cancelIntent()
  if (item.ticket) return openTicket(item)
  finished.value = false
  last.value = undefined
  deferred.value = deferred.value.filter((id) => id !== item.id)
  selected.value = item
  message.value = ''
  if (item.unread) void mark('read', item)
  if (matchMedia('(max-width:800px)').matches) router.push({ path: route.path, query: { ...route.query, task: item.id } })
}
function move(e: KeyboardEvent, item: Activity) {
  const target = rows.value[rows.value.indexOf(item) + (e.key === 'ArrowDown' ? 1 : -1)]
  if (!target) return
  document.querySelector<HTMLButtonElement>('[data-entry="' + target.id + '"]')?.focus()
  if (!matchMedia('(max-width:800px)').matches) select(target)
}
async function openRecord(id: number) {
  finished.value = false
  last.value = undefined
  filter.value = 'all'
  query.value = search.value = ''
  try {
    const record = (await request<Inbox>(itemPath(id))).items[0]
    if (!record) throw new Error('没有找到这条动态')
    selected.value = record
    await router.replace({ path: '/activity', query: mobile.value ? { task: id } : {} })
    if (record.unread) void mark('read', record)
  } catch (e) {
    message.value = (e as Error).message
  }
}
async function reloadReview(item: Activity) {
  try {
    await acted(item)
    reviewKey.value++
  } catch {
    message.value = '无法重新核对任务，请稍后重试'
  }
}
async function advance(item: Activity, outcome?: ReviewOutcome) {
  if (wrapping.value) return
  wrapping.value = true
  try {
    if (outcome) {
      // Discard the exact revision that was consumed. The "全部" cache might
      // otherwise mount the old review before its background refresh finishes.
      cache.setQueriesData<InfiniteData<Inbox>>(
        { queryKey: ['activity'] },
        (data) =>
          data && {
            ...data,
            pages: data.pages.map((page) => ({
              ...page,
              items: page.items.filter((r) => r.id !== item.id || r.revision !== item.revision),
            })),
          },
      )
      outcomes.value = [outcome, ...outcomes.value.filter((r) => r.id !== item.id)].slice(0, 10)
      last.value = outcome
      void cache.invalidateQueries({ queryKey: ['history'] })
    } else {
      last.value = undefined
      if (item.unread) await mark('read', item)
      if (!deferred.value.includes(item.id)) deferred.value.push(item.id)
    }
    filter.value = 'issues'
    query.value = search.value = ''
    finding.value = false
    selected.value = undefined
    await nextTick()
    if (outcome) void cache.invalidateQueries({ queryKey: ['activity'], refetchType: 'none' })
    await results.refetch({ cancelRefetch: false, throwOnError: true })
    const candidate = () =>
      rows.value.find((r) => r.review && r.id !== item.id && !deferred.value.includes(r.id))
    while (!candidate() && results.hasNextPage.value) await results.fetchNextPage({ throwOnError: true })
    const next = candidate()
    await router.replace({ path: '/activity/issues', query: mobile.value && next ? { task: next.id } : {} })
    finished.value = !next
    selected.value = next
    if (next?.unread) void mark('read', next)
    await nextTick()
    if (next && !mobile.value)
      document
        .querySelector<HTMLButtonElement>('[data-entry="' + next.id + '"]')
        ?.focus({ preventScroll: true })
  } catch {
    message.value = outcome
      ? '操作已提交，动态刷新失败，请重新打开动态核对。'
      : '无法刷新待处理，请稍后重试。'
    finished.value = true
  } finally {
    wrapping.value = false
  }
}
const empty = computed(() => !rows.value.length && !releases.value.length && !shownFailures.value.length && !shownFiles.value.length)
const partialSearch = computed(() =>
  finding.value && !!search.value && search.value === query.value.trim() &&
  !waiting.value && !loadError.value ? searchNotice(summary.value) : '',
)
const hasOutstanding = computed(() => issueCount.value > 0 || waiting.value || !!loadError.value || results.isFetchNextPageError.value)
const retrying = computed(() => !!(
  (results.isRefetchError.value && results.isFetching.value) ||
  (issueTab.value && ((unmatched.error.value && unmatched.isFetching.value) ||
    (queue.query.error.value && queue.query.isFetching.value)))
))
const laterItems = computed(() => rows.value.filter((r) => deferred.value.includes(r.id)))
const remaining = computed(() => rows.value.find((r) => r.review && !deferred.value.includes(r.id)))
const reviewed = computed(() =>
  outcomes.value.filter(
    (r) => r.state !== 'copying' || !rows.value.some((item) => item.id === r.id && item.review),
  ),
)
</script>
<template>
  <div class="activity-page">
    <template v-if="tools">
      <div class="r9-line">
        <RouterLink class="link" to="/activity"><ChevronLeft />返回动态</RouterLink>
        <RouterLink v-if="session.admin&&allowed('媒体整理')" to="/files" class="link">文件与整理<ChevronRight/></RouterLink>
      </div>
      <ActivityTools :extra-issues="extraIssues" @details="emit('details', $event)" />
    </template>
    <div
      v-else
      ref="feed"
      class="feed"
      :class="{ 'on-detail': (phoneDetail && current) || finished || wrapping, 'ticket-tab': ticketTab || ticketOpen,
        'list-only': (issueTab || releases.length) && !current && !finished && !wrapping }"
      @keydown.esc="!$event.isComposing && (phoneDetail ? back() : finding && toggleSearch())"
    >
      <section class="entries" :class="{ extended: session.watchedActivity }" aria-label="我的动态">
        <div class="heading">
          <h1>动态</h1>
          <RouterLink v-if="session.releaseAlerts || session.watchedActivity" class="tool" to="/settings?section=notifications"
            aria-label="动态通知设置" title="动态通知设置"><Bell /></RouterLink>
          <button
            v-if="filter !== 'issues'"
            class="mark-all"
            :class="{ undo: !!undo }"
            :disabled="marking || !(summary?.unread || undo)"
            @click="mark(undo ? 'undo' : 'all')"
          >
            <Undo2 v-if="undo" /><CheckCheck v-else />{{ undo ? '撤销已读' : '全部已读' }}
          </button>
          <RouterLink
            v-if="canManage"
            :to="toolsLink"
            class="tool"
            :aria-label="allowed('下载管理')?'下载管理':'整理记录'"
            :title="allowed('下载管理') ? '下载管理' : '整理记录'"
            ><ListChecks
          /></RouterLink>
          <button
            ref="searchTrigger"
            class="tool inline-toggle"
            aria-label="搜索动态"
            title="搜索动态"
            :aria-expanded="finding"
            @click="toggleSearch"
          >
            <Search />
          </button>
        </div>
        <div class="filters r9-section-tabs r9-list-tabs" role="group" aria-label="动态筛选">
          <button
            v-for="(label, key) in tabs"
            v-show="key !== 'watched' || session.watchedActivity"
            :key="key"
            :aria-pressed="filter === key"
            @click="changeFilter(key)"
          >
            {{ label }}<small v-if="key === 'unread' && summary?.unread">{{ summary.unread }}</small>
            <small v-if="key === 'issues' && issueCount" class="issue-count">{{ issueCount }}</small>
          </button>
        </div>
        <div v-if="ticketTab && !ticketOpen" class="ticket-tools">
          <h2>观影票根</h2><small v-if="summary?.ticketCount">{{ summary.ticketCount }} 张</small>
          <span class="dash"></span>
          <button class="order" @click="oldest=!oldest" :aria-label="oldest?'切换到最新在前':'切换到最早在前'">
            观看时间<ArrowUp v-if="oldest"/><ArrowDown v-else/>
          </button>
          <div class="views">
            <button :aria-pressed="!listMode" aria-label="票根" @click="listMode=false"><TicketIcon/><span>票根</span></button>
            <button :aria-pressed="listMode" aria-label="列表" @click="listMode=true"><List/><span>列表</span></button>
          </div>
        </div>
        <InlineReveal :open="finding">
          <div class="r9-search r9-list-search">
            <Search /><input
              ref="input"
              v-model="query"
              type="text"
              inputmode="search"
              maxlength="120"
              :placeholder="issueTab ? '片名或文件名' : allowed('我的媒体库') ? '片名、别名、年份、集数或画质' : '片名、年份、集数或画质'"
              aria-label="筛选动态"
            />
            <button @click="toggleSearch" aria-label="关闭搜索"><X /></button>
          </div>
        </InlineReveal>
        <div v-if="empty && !partialSearch && !finished && !wrapping && !waiting && !loadError && !results.hasNextPage.value" class="notice" role="status">
          {{
            search
              ? '没有匹配的动态'
              : filter === 'all'
                ? '还没有新动态'
                : filter === 'unread'
                  ? '没有未读动态'
                  : filter === 'active'
                    ? '没有进行中的任务'
                    : filter === 'watched'
                      ? '暂无已看完的电影'
                      : filter === 'watchable'
                        ? '暂无可观看的影片或剧集'
                        : '没有待处理事项'
          }}
          <button v-if="search || filter !== 'all'" class="link" @click="resetFilters">查看全部动态</button>
          <RouterLink v-if="!search && filter === 'watched'" to="/settings?section=notifications" class="link">
            观影动态设置<ChevronRight />
          </RouterLink>
        </div>
        <section v-if="releases.length" class="group" aria-label="热门上线">
          <h3>热门上线</h3>
          <template v-for="(part, index) in [releases.slice(0, 3), releases.slice(3)]" :key="index">
            <button v-if="index && part.length" class="inline-toggle release-more" :aria-expanded="showReleases"
              @click="showReleases = !showReleases">{{ showReleases ? '收起' : '查看其余 ' + part.length + ' 部' }}<ChevronDown /></button>
            <InlineReveal :open="!index || showReleases">
              <div v-for="item in part" :key="item.id" class="release-row">
                <button class="entry-row" @click="openRelease(item)">
                  <span v-if="item.unread" class="dot" role="img" aria-label="未读" />
                  <Poster :src="item.film.image" />
                  <span class="copy">
                    <span class="name"><strong>{{ item.film.title }}</strong></span>
                    <small>{{ shortDay(item.date) }} · {{ item.film.type === 'TV' ? '第 ' + item.film.season + ' 季开播' : '数字发行' }}</small>
                  </span>
                </button>
                <button class="link subscribe" :aria-label="'订阅' + item.film.title" @click="openRelease(item, true)">订阅</button>
              </div>
            </InlineReveal>
          </template>
        </section>
        <section v-if="shownFailures.length" class="group">
          <h3>下载异常</h3>
          <RouterLink v-for="job in shownFailures" :key="job.identity || job.id" class="entry-row" :to="destination(job)">
            <Poster v-if="job.image" :src="job.image" />
            <span v-else class="pending-file issue"><CircleAlert /></span>
            <span class="copy">
              <strong class="name filename" :title="job.name">{{ jobTitle(job) }}</strong>
              <span class="event">{{ job.failure || job.client }}</span>
            </span>
            <small>查看下载</small><ChevronRight class="next" />
          </RouterLink>
        </section>
        <section v-if="gallery && !ticketOpen" class="ticket-grid" aria-label="观影票根">
          <MovieTicket v-for="item in rows.filter(row=>row.ticket)" :key="item.id" :item="item" card
            @open="openTicket(item,$event)" />
        </section>
        <template v-if="!gallery && !ticketOpen">
        <section v-for="([date, items], groupIndex) in groups" :key="date" class="group">
          <h3>{{ date }}</h3>
          <div v-if="batchAvailable && eligible.length && groupIndex === 0" class="batch-bar">
            <button class="link" :disabled="query.trim()!==search" @click="openBatch"><ListChecks/>批量核对未识别记录{{marked.length?' · '+marked.length:''}}</button>
            <button class="link" @click="checked=marked.length?[]:eligible.slice(0,80)">{{marked.length?'取消选择':eligible.length>80?'选前 80 条':'全选本页'}}</button>
          </div>
          <div v-for="item in items" :key="item.id" class="batch-row">
          <label v-if="batchAvailable&&item.review==='identify'" class="batch-check">
            <input type="checkbox" :aria-label="'选择 '+item.title" v-model="checked" :value="reviewRef(item)" :disabled="marked.length>=80&&!marked.includes(reviewRef(item))"/>
          </label>
          <button
            :data-entry="item.id"
            class="entry-row"
            :class="{ unread: item.unread, chosen: !finished && current?.id === item.id }"
            :aria-pressed="!finished && current?.id === item.id"
            @pointerenter="current?.id !== item.id && intent(item)"
            @pointerleave="cancelIntent"
            @click="select(item)"
            @keydown.up.prevent="move($event, item)"
            @keydown.down.prevent="move($event, item)"
          >
            <span class="dot" :aria-hidden="!item.unread" role="img" aria-label="未读"></span>
            <span v-if="item.review === 'identify' && !item.image" class="pending-file"><FileVideo /></span>
            <Poster v-else :src="item.image" />
            <span class="copy">
              <span class="name"
                ><strong :title="item.title" :class="{ filename: item.review === 'identify' && item.directory }">{{
                  item.title
                }}</strong
                ><small>{{ item.episode || item.year }}</small>
                <BookmarkCheck
                  v-if="
                    item.subscription && ['submitted', 'paused', 'queued', 'running'].includes(item.state)
                  "
                  class="by-subscription"
                  role="img"
                  aria-label="订阅命中"
              /></span>
              <span class="event" :class="status[item.state][2]">
                <DownloadRing v-if="item.state === 'running' && item.live" :task="task(item)" />
                <component v-else :is="status[item.state][1]" />
                <span>{{ activityLabel(item) }}</span>
                <small v-if="item.ticket">· {{ time(item.events[0].time) }}</small>
                <small v-if="item.state === 'awaiting'">· 等待开始</small>
                <ActivityFormats :item="item" />
              </span>
            </span>
            <span v-if="item.ticket" class="view-ticket">查看票根</span>
            <time v-else>{{ time(item.events[0].time) }}</time
            ><ChevronRight class="next" />
          </button>
          </div>
        </section>
        </template>
        <button
          v-if="results.hasNextPage.value && !ticketOpen && !wrapping"
          class="link"
          :disabled="results.isFetching.value"
          @click="results.fetchNextPage()"
        >
          <LoadingStatus v-if="results.isFetchingNextPage.value" in-button label="正在加载更多" />
          <span v-else-if="results.isFetchNextPageError.value" aria-live="polite">加载失败，重试</span>
          <template v-else>{{ ticketTab && oldest ? '更晚的动态':'更早的动态' }}</template>
        </button>
        <section v-if="shownFiles.length" class="group">
          <h3>待确认文件</h3>
          <RouterLink
            v-for="file in shownFiles"
            :key="file.id"
            class="entry-row"
            :to="{ path: '/files', query: { from: 'unknown', ids: file.id, filter: context.filter, via: 'issues' } }"
          >
            <span class="pending-file"><FileVideo /></span>
            <span v-if="file.detail" class="file-lines" :title="file.path" :aria-label="file.name">
              <strong class="name">{{ file.title }}</strong>
              <span class="event">{{ file.detail }}</span>
            </span>
            <strong v-else class="name filename" :title="file.path">{{ file.name }}</strong>
            <small>核对</small><ChevronRight class="next" />
          </RouterLink>
        </section>
        <Notice v-if="!wrapping && !finished && !ticketOpen && (waiting || loadError)"
          :class="{ compact: !empty }" loading-label="正在加载动态"
          :busy="waiting || retrying" :error="loadError" @retry="retryInbox" />
        <p v-else-if="partialSearch && !results.isFetchingNextPage.value && !results.isFetchNextPageError.value"
          class="notice compact" role="status">{{ partialSearch }}</p>
      </section>
      <aside v-if="wrapping" class="detail"><LoadingStatus label="正在核对下一条" /></aside>
      <aside v-else-if="finished" class="detail review-done" aria-live="polite">
        <Clock3 v-if="hasOutstanding" /><CircleCheck v-else />
        <h2>
          {{
            remaining
              ? '还有入库异常待处理'
              : laterItems.length
                ? '还有 ' + laterItems.length + ' 条稍后处理'
                : hasOutstanding
                  ? '已处理本轮入库异常'
                  : '待处理已清空'
          }}
        </h2>
        <p v-if="message" class="error" role="alert">{{ message }}</p>
        <button v-for="r in reviewed" :key="r.id" @click="openRecord(r.id)">
          <Poster :src="r.image" /><span
            >{{ r.title
            }}<small>{{ reviewLabel(r) }}{{ r.state === 'sorted' ? ' · 等待媒体库同步' : '' }}</small></span
          ><ChevronRight />
        </button>
        <button
          v-if="remaining || laterItems.length"
          class="more"
          @click="select(remaining || laterItems[0])"
        >
          继续处理<ChevronRight />
        </button>
        <button class="link" @click="changeFilter(hasOutstanding ? 'issues' : 'all')">
          {{ hasOutstanding ? '返回待处理' : '查看全部动态' }}
        </button>
      </aside>
      <div v-else-if="current?.review && (!mobile || phoneDetail)" class="detail review-holder">
        <div class="result" v-if="last && reviewed.some((r) => r.id === last?.id)" role="status">
          <CircleCheck />{{ last.title }} {{ reviewLabel(last)
          }}<button @click="openRecord(last.id)">查看记录</button>
        </div>
        <FileReview
          :key="[current.id, current.revision, reviewKey].join('-')"
          :item="current"
          :context="context"
          :marking="marking"
          :auto-search="filter === 'issues' || phoneDetail || selected?.id === current.id"
          :label="filter === 'issues' ? '待处理' : '动态'"
          @mark="mark($event, current)"
          @back="phoneDetail && back()"
          @later="advance(current)"
          @finished="advance(current, $event)"
          @reload="reloadReview(current)"
        />
      </div>
      <section v-else-if="current?.ticket && (ticketOpen || (!mobile && !ticketTab))" class="detail ticket-detail"
        @focusin="selected = current">
        <div v-if="ticketOpen" class="ticket-nav">
          <button class="link" @click="back"><ChevronLeft />返回{{ ticketTab ? '观影票根' : '动态' }}</button>
          <template v-if="ticketTab && ticketIndex>=0">
            <span>{{ ticketIndex+1 }} / {{ summary?.ticketCount ?? rows.length }}</span>
            <button :disabled="!ticketIndex" aria-label="上一张票根" @click="openTicket(rows[ticketIndex-1],undefined,true)"><ChevronLeft/></button>
            <button :disabled="results.isFetchingNextPage.value || (ticketIndex+1>=rows.length && !results.hasNextPage.value)"
              @click="nextTicket">
              <LoadingStatus v-if="results.isFetchingNextPage.value" in-button label="正在加载更多" />
              <span v-else-if="results.isFetchNextPageError.value && ticketIndex+1>=rows.length" aria-live="polite">加载失败，重试</span>
              <template v-else><ChevronRight/><span class="sr-only">下一张票根</span></template>
            </button>
          </template>
        </div>
        <MovieTicket :key="current.id" :item="current" :marking="marking" :opened="!!ticketOpen"
          :initial="initialRating?.id===current.id?initialRating.stars:undefined"
          @details="openDetails" @saved="ticketSaved" @mark="mark(current.unread?'read':'unread',current)" />
      </section>
      <ActivityDetail
        v-else-if="!ticketTab && current && !current.review && (!mobile || phoneDetail)"
        :item="current"
        :marking="marking"
        :refresh="acted"
        @details="openDetails"
        @back="back"
        @mark="mark($event, current)"
      />
      <p v-if="message && !finished" class="error" role="alert">{{ message }}</p>
    </div>
  </div>
</template>
<style scoped>
.batch-bar,.batch-row{display:flex;align-items:center}
.batch-bar{justify-content:space-between;gap:8px;flex-wrap:wrap;padding:8px 0;font-size:13px}
.batch-bar button{min-height:36px}
.batch-row .entry-row{min-width:0;flex:1}
.batch-check{display:grid;place-items:center;min-height:44px;width:32px;padding-right:6px}
.batch-check input{accent-color:var(--signal);width:17px;height:17px;cursor:pointer}
.activity-page {
  min-height: 68vh;
  font-variant-numeric: tabular-nums;
  overflow-wrap: anywhere;
  --muted: color-mix(in srgb, var(--ink) 72%, var(--paper));
  --green: var(--success);
  --issue: var(--danger);
}
.feed {
  display: grid;
  grid-template-columns: minmax(0, 43fr) minmax(0, 57fr);
  align-items: start;
  gap: clamp(32px, 5vw, 85px);
}
.feed.list-only {
  grid-template-columns: minmax(0, 720px);
}
.feed.ticket-tab{grid-template-columns:minmax(0,1fr);gap:16px}
.ticket-tab.on-detail .entries{display:none}
.ticket-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,395px),1fr));gap:24px clamp(20px,2vw,35px)}
.ticket-grid:has(> :only-child){grid-template-columns:minmax(0,760px)}
.ticket-tools,.ticket-nav,.views{display:flex;align-items:center;gap:15px}
.ticket-tools{margin:25px 0 18px}
.ticket-tools h2{font:700 clamp(21px,2.1vw,32px)/1.3 var(--serif)}
.ticket-tools small,.ticket-nav span,.order,.views button{font-size:14px;color:var(--quiet)}
.ticket-tools .dash{flex:1;border-bottom:1px dashed var(--line)}
.views{background:var(--wash);border-radius:12px;gap:4px;padding:3px}
.views button{border-radius:9px;padding:8px 12px;gap:6px}
.views button[aria-pressed=true]{background:var(--panel);color:var(--ink)}
.ticket-tools svg,.ticket-nav svg{width:17px;height:17px}
.ticket-nav{margin:0 0 16px;gap:8px}
.ticket-nav button{min-height:44px;min-width:38px}
.ticket-nav .link{margin-right:auto}
.view-ticket{font-size:13px;white-space:nowrap;color:var(--signal)}
@media(min-width:1260px){.ticket-grid{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media(max-width:650px){
  .ticket-tools{gap:8px;margin:18px 0 14px}
  .views span{display:none}
  .views button{padding:8px}
  .order,.ticket-tools small,.view-ticket{font-size:12px}
}
.heading,
.name,
.event {
  display: flex;
  align-items: center;
}
.heading {
  gap: 0 4px;
  flex-wrap: wrap;
}
.heading h1 {
  font: var(--page-heading);
  margin-right: auto;
}
.heading .mark-all,
.tool {
  font-size: var(--text-secondary);
  min-height: 44px;
  color: var(--quiet);
  gap: 5px;
  white-space: nowrap;
}
.by-subscription {
  color: var(--quiet);
  width: 15px;
  height: 15px;
}
.tool {
  width: 44px;
  border-radius: 50%;
}
.tool[aria-expanded='true'] {
  color: var(--signal);
}
.tool:hover,
.mark-all.undo,
.mark-all:hover {
  color: var(--signal);
}
.filters {
  flex-wrap: wrap;
  row-gap: 0;
}
.entries {
  container: activity-list / inline-size;
}
@container activity-list (max-width: 400px) {
  .extended .filters {
    justify-content: space-between;
    column-gap: 8px;
  }
  .filters > button { gap: 3px; }
}
@container activity-list (max-width: 20rem) {
  .heading { column-gap: 0; }
  .heading .mark-all { font-size: var(--text-meta); }
  .extended .filters { column-gap: 6px; }
  .filters > button { gap: 2px; font-size: var(--text-meta); }
}
@container activity-list (max-width: 17.5rem) {
  .mark-all svg { display: none; }
  .extended .filters {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    justify-items: start;
  }
  .extended .filters button { white-space: normal; }
}
.filters > button:hover {
  color: var(--ink);
}
.group h3 {
  font: 500 var(--text-secondary)/1.5 'Helvetica Neue', Arial, sans-serif;
  letter-spacing: normal;
  color: var(--quiet);
  margin: var(--section-gap) 0 4px;
}
.group + .group {
  border-top: 1px solid var(--line);
  margin-top: 13px;
}
.release-row { display: flex; align-items: center; gap: 10px; }
.release-row .entry-row {
  grid-template-columns: clamp(36px, 3vw, 46px) minmax(0, 1fr);
  flex: 1;
  min-width: 0;
  margin-inline: 0;
  padding-left: 12px;
}
.release-row .subscribe, .release-more { color: var(--signal); font-size: 14px; min-width: 44px; min-height: 44px; }
.entry-row {
  display: grid;
  grid-template-columns: 42px minmax(0, 1fr) auto;
  align-items: center;
  position: relative;
  gap: 12px;
  text-align: left;
  padding: 8px 14px;
  margin: 1px -14px;
  width: calc(100% + 28px);
  border-radius: 11px;
}
.entry-row:deep(img),
.entry-row:deep(.placeholder) {
  width: 100%;
  height: auto;
  aspect-ratio: 2/3;
  border-radius: 5px;
}
.entry-row:hover {
  background: var(--wash);
}
.entry-row.chosen {
  background: var(--selected);
}
@media (min-width: 801px) {
  .entry-row.chosen .name strong { font-weight: 700; }
}
.dot {
  position: absolute;
  left: 1px;
  width: 6px;
  height: 6px;
  background: var(--red);
  border-radius: 50%;
  transition: opacity var(--switch-motion);
}
.dot[aria-hidden='true'] {
  opacity: 0;
}
.name,
.event {
  flex-wrap: wrap;
  gap: 0 7px;
  line-height: 1.5;
}
.name {
  font-size: var(--text-title);
}
.name strong {
  font-weight: 600;
}
.entry-row .name:has(strong:not(.filename)) {
  flex-wrap: wrap;
  align-items: baseline;
  gap: 0 6px;
}
.entry-row .name strong:not(.filename) {
  min-width: 0;
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
.name small:not(:empty) {
  white-space: nowrap;
}
.name .by-subscription {
  vertical-align: -2px;
}
.filename {
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow-wrap: anywhere;
  overflow: hidden;
}
.file-lines {
  min-width: 0;
}
.file-lines > * {
  display: block;
  white-space: nowrap;
  text-overflow: ellipsis;
  overflow: hidden;
}
.event {
  font-size: var(--text-secondary);
  color: var(--muted);
  margin-top: 4px;
  gap: 0 6px;
}
.event svg {
  width: 15px;
  height: 15px;
}
.issue {
  color: var(--issue);
}
.next {
  display: none;
}
.entry-row time,
.entry-row small {
  font-size: var(--text-meta);
  color: var(--quiet);
}
.entry-row time {
  white-space: nowrap;
}
.error {
  grid-column: 1/-1;
}
.review-holder,
.review-done {
  min-width: 0;
}
.review {
  color: var(--signal);
}
.pending-file {
  color: var(--quiet);
  display: grid;
  place-items: center;
  aspect-ratio: 2/3;
  border-radius: 6px;
  background: var(--wash);
}
.pending-file.issue { color: var(--issue); }
.pending-file svg {
  width: 21px;
  height: 21px;
}
.result {
  display: flex;
  align-items: center;
  gap: 7px;
  color: var(--green);
  font-size: 13px;
  margin-bottom: 11px;
}
.result button {
  color: var(--quiet);
  margin-left: auto;
  flex: none;
  font-size: 13px;
  min-height: 36px;
}
.review-done > svg {
  color: var(--green);
  width: 30px;
  height: 30px;
  margin-top: 16px;
}
.review-done h2 {
  font-size: 25px;
  margin: 10px 0 16px;
}
.review-done button {
  width: 100%;
  padding: 12px 0;
  justify-content: flex-start;
  text-align: left;
  font-size: 14px;
  gap: 14px;
}
.review-done button span:not(.placeholder) {
  flex: 1;
}
.review-done button :deep(img),
.review-done button :deep(.placeholder) {
  width: 36px;
  height: 54px;
  border-radius: 6px;
  object-fit: cover;
}
.review-done small {
  display: block;
  color: var(--quiet);
}
.review-done button.more,
.review-done button.link {
  color: var(--signal);
  min-height: 44px;
}
.review-done button:hover {
  color: var(--signal);
}
@media (max-width: 800px) {
  .activity-page {
    min-height: calc(100svh - 83px);
  }
  .feed {
    display: block;
    padding-inline: 14px;
    margin-inline: -14px;
  }
  .on-detail .entries,
  .feed:not(.on-detail) :deep(.detail) {
    display: none;
  }
  .entry-row.chosen {
    background: transparent;
  }
  .entry-row {
    grid-template-columns: 36px minmax(0, 1fr) auto 14px;
    gap: 10px;
    padding-right: 9px;
  }
  .next {
    display: block;
    color: var(--quiet);
    width: 14px;
  }
}
@media (max-width: 355px) {
  .entry-row {
    gap: 7px;
  }
  .name { font-size: var(--text-body); }
  .event { font-size: var(--text-meta); }
}
</style>
