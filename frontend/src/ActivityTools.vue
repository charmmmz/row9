<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { ref, computed, watch, nextTick } from 'vue'
import { useInfiniteQuery, useQuery } from '@tanstack/vue-query'
import { useRoute, useRouter } from 'vue-router'
import {
  Plus,
  Search,
  X,
  ListFilter,
  ArrowDownWideNarrow,
  ArrowUpNarrowWide,
  ChevronLeft,
  ArrowUpRight,
  ArrowDown,
  ArrowUp,
  Inbox,
  ListChecks,
  Folder,
} from '@lucide/vue'
import { allowed, request, type Film } from './api'
import { activityFilm } from './filmCommands'
import { task, type Inbox as Records } from './activity'
import { searchNotice } from './filmLookup'
import {
  description,
  jobTitle,
  queueFormats,
  useQueue,
  speed,
  type Job,
} from './queue'
import {
  matchesQueueJob,
  selectedRow,
  revealRow,
  queuePage,
  ratePaths,
  windowMs,
  sortJobs,
  type QueueOrder,
  type ScheduleAction,
  type SortKey,
  type TransferSample,
} from './queueModel'
import ActivityTimeline from './ActivityTimeline.vue'
import InlineReveal from './InlineReveal.vue'
import DeliveryInfo from './DeliveryInfo.vue'
import QueueRow from './QueueRow.vue'
import QueueTransfer from './QueueTransfer.vue'
import QueueDialog from './QueueDialog.vue'
import Notice from './Notice.vue'
import Art from './Art.vue'
import CoverSwap from './CoverSwap.vue'
import { coverIdentity } from './coverImages'
import { useCoverPreload } from './useCoverPreload'
import TaskHeading from './TaskHeading.vue'
import FilmListFormats from './FilmListFormats.vue'
defineProps<{ extraIssues: number }>()
const emit = defineEmits<{ details: [film: Film] }>()
const route = useRoute(),
  router = useRouter()
const {
  rows,
  running,
  totals,
  client,
  query: { data, error, isPending, dataUpdatedAt, errorUpdatedAt },
  control,
  refresh,
  message,
} = useQueue()
const can = allowed('下载管理'),
  files = allowed('媒体整理')
const tab = ref('queue'),
  picked = ref(''),
  limit = ref(queuePage)
const list = ref<HTMLElement>()
const find = ref(false),
  word = ref(''),
  filters = ref(false),
  state = ref(''),
  search = ref<HTMLInputElement>(),
  searchTrigger = ref<HTMLButtonElement>()
const adding = ref(false),
  remove = ref<Job>()
const labels = { queue: '队列', seed: '做种', history: '历史' }
const submissions = computed(() => route.query.history === 'submitted')
const history = useInfiniteQuery({
  queryKey: computed(() => ['download-history', submissions.value] as const),
  initialPageParam: 0,
  enabled: computed(() => can && tab.value === 'history'),
  queryFn: ({ pageParam, queryKey, signal }) => {
    const params = queryKey[1]
      ? 'page=' + (pageParam + 1)
      : 'scope=tasks' + (pageParam ? '&before=' + pageParam : '')
    return request<{ items: Job[]; more: boolean }>('downloads/history?' + params, signal)
  },
  getNextPageParam: (page, all) =>
    page.more ? (submissions.value ? all.length : page.items.at(-1)?.activity) : undefined,
  staleTime: 0,
})
function showHistory(legacy: boolean) {
  change('history')
  router.replace({
    path: '/downloads',
    query: { view: 'history', history: legacy ? 'submitted' : undefined },
  })
}
const term = computed(() => word.value.trim())
const canMatch = can && allowed('我的媒体库') && allowed('资源搜索')
const searchPrompt = canMatch ? '搜索片名、别名或发布名' : '搜索片名或发布名'
const settled = ref('')
watch(term, (value, _, cleanup) => {
  if (!canMatch || !value) {
    settled.value = ''
    return
  }
  const timer = window.setTimeout(() => { settled.value = value }, 230)
  cleanup(() => clearTimeout(timer))
})
const problems = useQuery({
  queryKey: ['queue-issues', settled] as const,
  enabled: can,
  queryFn: ({ signal, queryKey: [, q] }) => {
    const params = new URLSearchParams({ tab: 'issues' })
    if (q) {
      params.set('queue', '1')
      params.set('q', q)
    }
    return request<Records>('activity?' + params, signal)
  },
  gcTime: 30000,
  refetchInterval: 15000,
  staleTime: 0,
})
const queueSearch = computed(() => term.value && term.value === settled.value ? problems.data.value : undefined)
const queueKeys = computed(() => new Set(queueSearch.value?.queueKeys))
const searchingAliases = computed(() => canMatch && !!term.value &&
  (term.value !== settled.value || problems.isLoading.value))
const seeds = computed(() => rows.value.filter((t) => t.complete))
const source = computed(() =>
  tab.value === 'history'
    ? history.data.value?.pages.flatMap((p) => p.items) || []
    : tab.value === 'seed'
      ? seeds.value
      : running.value,
)
const states = computed(() => [...new Set(source.value.map(description))])
const sorting = ref(false)
const orders = ref<Record<'queue' | 'seed', QueueOrder>>({
  queue: { key: '', ascending: false },
  seed: { key: '', ascending: false },
})
const order = computed(() => orders.value[tab.value === 'seed' ? 'seed' : 'queue'])
const sortLabels = { progress: '下载进度', down: '下载速度', up: '上传速度', size: '任务大小', added: '添加时间', queuePosition: '队列位置' }
const shortLabels = { progress: '进度', down: '速度', up: '速度', size: '大小', added: '添加时间', queuePosition: '位置' }
const sortKeys = computed<SortKey[]>(() =>
  tab.value === 'seed' ? ['up', 'size', 'added']
    : running.value.some(job => job.queuePosition) || order.value.key === 'queuePosition'
      ? ['progress', 'down', 'size', 'added', 'queuePosition'] : ['progress', 'down', 'size', 'added'],
)
function nextAscending(key: SortKey | '') {
  return order.value.key === key ? !order.value.ascending : key === 'queuePosition'
}
function sortBy(key: SortKey | '') {
  order.value.ascending = !!key && nextAscending(key)
  order.value.key = key
}
const matches = computed(() =>
  source.value.filter(
    (t) =>
      (!state.value || description(t) === state.value) &&
      matchesQueueJob(t, jobTitle(t), term.value, queueKeys.value),
  ),
)
const archived = computed(() => tab.value === 'history')
const readOnly = computed(() => data.value && 'read_only' in data.value && data.value.read_only === true)
const sortable = computed(() => !archived.value && !readOnly.value)
const filtered = computed(() => (sortable.value ? sortJobs(matches.value, order.value) : matches.value))
const { root: queuePageRoot, intent, cancel: cancelIntent } = useCoverPreload(() => filtered.value, true)
const linkedAt = computed(() =>
  !archived.value && route.query.id === picked.value ? String(route.query.added || '') : '',
)
const current = computed(() => selectedRow(filtered.value, picked.value, linkedAt.value))
const linked = computed(() =>
  can && picked.value && !archived.value
    ? selectedRow(rows.value, picked.value, linkedAt.value)
    : undefined,
)
const missing = computed(
  () =>
    picked.value &&
    !current.value &&
    !linked.value &&
    !(archived.value ? history.isPending.value : isPending.value),
)
watch(
  [() => linked.value && (linked.value.complete ? 'seed' : 'queue'), tab, error],
  ([view, selected, failure]) => {
    if (!view || view === selected || failure) return
    tab.value = view
    state.value = ''
    router.replace({ path: '/downloads', query: { ...route.query, view } })
  },
)
watch(
  [() => (picked.value && current.value ? filtered.value.indexOf(current.value) : -1), picked],
  async ([index, id], [previous, previousId]) => {
    if (index < 0) return
    limit.value = revealRow(index, limit.value)
    // Reordering the same selection during a refresh must not pull the page away from the toolbar.
    if (previous >= 0 && previousId === id) return
    await nextTick()
    if (!matchMedia('(max-width:800px)').matches)
      list.value?.querySelector('.dq-row.current')?.scrollIntoView({ block: 'nearest' })
  },
  { flush: 'post' },
)
const onPhone = computed(() => !!picked.value && current.value?.id === picked.value)
const formats = computed(() => current.value && queueFormats(current.value))
const film = computed(() => current.value && allowed('资源搜索') ? activityFilm(current.value) : undefined)
const cover = computed(() => current.value && ({
  work: { ...current.value, key: current.value.id, title: jobTitle(current.value) },
  film: film.value, formats: formats.value,
}))
const log = useQuery({
  queryKey: computed(() => ['activity', 'queue-events', current.value?.activity] as const),
  queryFn: ({ signal, queryKey }) => request<Records>('activity?item=' + queryKey[2], signal),
  enabled: computed(() => !!current.value?.activity),
  refetchInterval: 12000,
  staleTime: 0,
})
const record = computed(() => log.data.value?.items.find((item) => item.id === current.value?.activity))
const samples = ref<TransferSample[]>([])
const focusKey = computed(() => {
  const job = current.value
  return job && !archived.value ? job.identity || job.client + ':' + job.id : ''
})
const detail = ref<HTMLElement>()
watch(() => focusKey.value || current.value?.id, () => { if (detail.value) detail.value.scrollTop = 0 })
let interrupted = false
watch(
  [focusKey, dataUpdatedAt, errorUpdatedAt],
  ([key, at], [previous]) => {
    if (key !== previous) {
      samples.value = []
      interrupted = false
    }
    if (error.value) interrupted = true
    const job = current.value
    if (!key || !job || job.nomenu || error.value || !at || at <= (samples.value.at(-1)?.at || 0)) return
    const sample = { at, down: job.down || 0, up: job.up || 0, breakBefore: interrupted }
    samples.value = [...samples.value.filter((v) => v.at > at - windowMs), sample]
    interrupted = false
  },
  { immediate: true },
)
const chart = computed(() => samples.value.length > 1 ? ratePaths(samples.value, dataUpdatedAt.value) : undefined)
function change(key: string, id = '') {
  tab.value = key
  picked.value = id
  limit.value = queuePage
  find.value = false
  filters.value = false
  sorting.value = false
  word.value = ''
  state.value = ''
  message.value = ''
}
watch(
  () => route.fullPath,
  () => {
    const v = String(route.query.view || 'queue')
    if (v === tab.value && (route.query.id || '') === picked.value) return
    change(v === 'history' || v === 'seed' ? v : 'queue', String(route.query.id || ''))
  },
  { immediate: true },
)
function listTab(key: string) {
  router.replace({ path: '/downloads', query: { view: key === 'queue' ? undefined : key, client: client.value || undefined } })
  change(key)
}
function backToList() {
  if (!picked.value) return
  picked.value = ''
  router.replace({ path: '/downloads', query: { ...route.query, id: undefined, added: undefined } })
}
function schedule(job: Job, op: ScheduleAction) {
  // Pin the implicit first row before changing its queue position.
  if (!picked.value) select(job)
  void control(job, op)
}
function select(job: Job) {
  cancelIntent()
  picked.value = job.id
  router.replace({
    path: '/downloads',
    query: {
      ...route.query,
      id: job.id,
      added: job.added || undefined,
      view: tab.value === 'queue' ? undefined : tab.value,
      client: client.value || undefined,
    },
  })
}
function move(event: KeyboardEvent, index: number) {
  const jobs = filtered.value
  const n = index + (event.key === 'ArrowDown' ? 1 : -1)
  if (!jobs[n]) return
  limit.value = revealRow(n, limit.value)
  if (!window.matchMedia('(max-width:800px)').matches) select(jobs[n])
  nextTick(() => list.value?.querySelectorAll<HTMLButtonElement>('.dq-pick')[n]?.focus())
}
function searching() {
  find.value = !find.value
  word.value = ''
  filters.value = false
  if (find.value) nextTick(() => search.value?.focus())
  else searchTrigger.value?.focus()
}
async function added(id: string, name: string) {
  adding.value = false
  client.value = name
  await router.replace({ path: '/downloads', query: { client: name, id } })
  message.value = '已提交任务，等待下载器确认'
  await refresh()
}
async function removed() {
  remove.value = undefined
  backToList()
  message.value = '已提交移除请求'
  await refresh()
}
</script>
<template>
  <div ref="queuePageRoot" class="dq-page" :class="{ detail: onPhone }" @keydown.esc="backToList">
    <section class="dq-left">
      <div class="dq-line">
        <h1>下载管理</h1>
        <button v-if="!readOnly" class="primary" @click="adding = true" :disabled="isPending || !!error"><Plus />添加任务</button>
        <button v-else class="link" @click="refresh">刷新任务</button>
      </div>
      <div v-if="error" class="dq-line error" role="alert">
        下载器断线，显示上次记录<button class="link" @click="refresh">重试</button>
      </div>
      <div v-else class="dq-rates">
        <select
          v-if="data && data.clients.length > 1"
          aria-label="切换下载器"
          :value="data.client"
          @change="
            ($event) => {
              client = ($event.target as HTMLSelectElement).value
              listTab('queue')
            }
          "
        >
          <option v-for="c of data.clients" :key="c.id" :value="c.id">{{ c.label }}</option></select
        ><span v-else>{{ readOnly ? data?.client : '共享队列' }}</span>
        <span v-if="readOnly">仅查看</span>
        <template v-else><b><ArrowDown />{{ speed(totals.down) }}</b
        ><b><ArrowUp />{{ speed(totals.up) }}</b>
        </template>
      </div>
      <div class="r9-section-tabs r9-list-tabs" role="group" aria-label="下载视图">
        <button v-for="(name, key) of labels" :key="key" :aria-pressed="tab === key" @click="listTab(key)">
          {{ name
          }}<small v-if="key !== 'history'">{{ key === 'queue' ? running.length : seeds.length }}</small>
        </button>
        <div class="r9-tab-tools">
          <button
            ref="searchTrigger"
            class="inline-toggle"
            aria-label="搜索任务"
            title="搜索任务"
            :aria-expanded="find"
            @click="searching"
          >
            <Search />
          </button>
          <button
            v-if="!archived"
            aria-label="筛选状态"
            :aria-pressed="!!state || filters"
            @click="filters = !filters"
          >
            <ListFilter />
          </button>
          <button
            v-if="sortable"
            aria-label="任务排序"
            :aria-expanded="sorting"
            :title="order.key ? sortLabels[order.key] + (order.ascending ? '升序' : '降序') : '任务排序'"
            :class="{ 'dq-sorted': order.key }"
            @click="sorting = !sorting"
          >
            <ArrowUpNarrowWide v-if="order.ascending" /><ArrowDownWideNarrow v-else />
          </button>
        </div>
      </div>
      <InlineReveal :open="find">
        <div class="r9-search r9-list-search">
          <Search /><input
            ref="search"
            v-model="word"
            type="search"
            :placeholder="searchPrompt"
            :aria-label="searchPrompt"
            @keydown.esc.stop="!$event.isComposing && searching()"
          />
          <button @click="searching" aria-label="关闭搜索"><X /></button>
        </div>
      </InlineReveal>
      <div v-if="archived" class="dq-filters" role="group" aria-label="历史来源">
        <button :aria-pressed="!submissions" @click="showHistory(false)">任务记录</button>
        <button :aria-pressed="submissions" @click="showHistory(true)">提交记录</button>
      </div>
      <div class="dq-filters" v-if="filters || state">
        <button
          v-for="f in ['', ...states]"
          :key="f"
          :aria-pressed="state === f"
          @click="
            () => {
              state = f
              filters = false
            }
          "
        >
          {{ f || '全部' }}
        </button>
      </div>
      <div v-if="sortable && sorting" class="dq-filters dq-sorts" role="group" aria-label="排序方式">
        <button :aria-pressed="!order.key" @click="sortBy('')">默认</button>
        <button
          v-for="key in sortKeys"
          :key="key"
          :aria-pressed="order.key === key"
          :title="sortLabels[key] + (nextAscending(key) ? '按升序排列' : '按降序排列')"
          @click="sortBy(key)"
        >
          <span class="dq-sort-full">{{ sortLabels[key] }}</span>
          <span class="dq-sort-short">{{ shortLabels[key] }}</span>
          <template v-if="order.key === key">
            <ArrowUp v-if="order.ascending" role="img" aria-label="升序" />
            <ArrowDown v-else role="img" aria-label="降序" />
          </template>
        </button>
      </div>
      <p v-if="message" role="status">{{ message }}</p>
      <p v-if="searchNotice(queueSearch)" role="status">{{ searchNotice(queueSearch) }}</p>
      <div v-if="missing || (linked && !current)" class="dq-unavailable" role="status">
        <span v-if="linked">选中的任务不在当前筛选结果中。</span>
        <span v-else>{{
          error ? '无法确认任务，请稍后刷新。' : '未找到指定任务，可能已移除或链接已失效。'
        }}</span>
        <button v-if="linked" class="link" @click="word = state = ''">清除筛选</button>
        <button v-else class="link" @click="backToList">返回列表</button>
      </div>
      <div v-if="filtered.length" ref="list">
        <QueueRow
          v-for="(t, n) in filtered.slice(0, limit)"
          :key="t.id"
          :item="t"
          :selected="current?.id === t.id"
          :data-entry="t.id"
          @pointerenter="current?.id !== t.id && intent(t)"
          @pointerleave="cancelIntent"
          @pick="select(t)"
          @keydown.up.prevent="move($event, n)"
          @keydown.down.prevent="move($event, n)"
        />
      </div>
      <Notice
        loading-label="正在读取下载任务"
        v-else-if="!archived || !history.isFetchingNextPage.value"
        :busy="searchingAliases || (archived ? history.isFetching.value : isPending)"
        :error="archived ? history.error.value : error"
        :empty="word || state ? '没有匹配的任务' : archived ? '还没有下载记录' : '列表为空'"
        @retry="archived ? history.refetch() : refresh()"
      />
      <button v-if="filtered.length > limit" class="link" @click="limit += queuePage">显示更多</button>
      <button
        v-else-if="archived && history.hasNextPage.value"
        class="link"
        :disabled="history.isFetchingNextPage.value"
        @click="
          () => {
            history.fetchNextPage()
            limit += queuePage
          }
        "
      >
        <LoadingStatus v-if="history.isFetchingNextPage.value" label="正在加载更多" />
        <template v-else>更早的记录</template>
      </button>
      <div class="dq-line dq-links">
        <RouterLink to="/activity" class="link"><Inbox />我的动态</RouterLink>
        <RouterLink v-if="files" class="link" to="/files?tab=history&from=downloads"><Folder />整理记录</RouterLink>
        <RouterLink to="/activity/issues" class="link"
          ><ListChecks />待处理 {{ (problems.data.value?.issues ?? 0) + extraIssues || '' }}</RouterLink
        >
      </div>
    </section>
    <section class="dq-detail" v-if="current" ref="detail">
      <button class="dq-back link" @click="backToList"><ChevronLeft />返回列表</button>
      <p v-if="message" class="dq-mobile-message" role="status">{{ message }}</p>
      <CoverSwap v-if="cover" :identity="coverIdentity(current)" :card="cover" :wait-image="!!current.backdrop"
        :wait-title="!!film" v-slot="{ card, switching, stalled, imageReady, titleReady }">
        <div class="dq-hero">
          <Art :item="card.work" :standby="stalled" @settled="imageReady" />
          <div>
            <h2>
              <button v-if="card.film" type="button" aria-haspopup="dialog"
                :aria-label="card.film.title + ' 影片详情'" @click="emit('details', card.film)">
                <TaskHeading :film="card.film" :switching="switching" @ready="titleReady" />
                <ArrowUpRight aria-hidden="true" />
              </button>
              <template v-else>{{ card.work.title }}</template>
            </h2>
            <div v-if="card.work.type || card.work.year || card.work.episode || card.formats" class="dq-marks">
              <em v-if="card.work.type">{{ card.work.type === 'TV' ? '剧集' : '电影' }}</em>
              <span v-if="card.work.year || card.work.episode">{{ [card.work.year, card.work.episode].filter(Boolean).join(' · ') }}</span>
              <FilmListFormats :formats="card.formats" />
            </div>
          </div>
        </div>
      </CoverSwap>
      <template v-if="archived">
        <div class="dq-line">
          <h2>{{ current.activity ? '任务记录' : '提交记录' }}</h2>
          <small>{{ current.date }}</small>
        </div>
        <template v-if="current.activity">
          <p v-if="current.removal" class="dq-removal">
            {{ new Date(current.removal.time * 1000).toLocaleString('zh-CN') }} · 已提交移除{{
              current.removal.erase ? '并删除下载文件' : '，保留下载文件'
            }}
          </p>
          <DeliveryInfo v-if="record?.plan" :plan="record.plan" />
          <ActivityTimeline
            v-if="record?.events.length"
            :events="record.events"
            :live="record.live ? task(record) : undefined"
          />
          <Notice
            loading-label="正在读取任务进展"
            v-else
            :busy="log.isFetching.value"
            :error="log.error.value"
            empty="暂无可核实的进展"
            @retry="log.refetch()"
          />
          <RouterLink class="link" :to="{ path: '/activity', query: { task: current.activity } }"
            ><Inbox />查看动态</RouterLink
          >
        </template>
        <template v-else>
          <p>{{ current.name }}</p>
          <small>{{ current.site ? current.site + ' · ' : '' }}仅表示已提交下载，无法确认完成或入库。</small>
        </template>
      </template>
      <QueueTransfer
        v-else
        :key="focusKey || current.id"
        :job="current"
        :record="record"
        :chart="chart"
        @remove="remove = current"
        @schedule="schedule(current, $event)"
      >
        <ActivityTimeline
          v-if="record?.events.length"
          :events="record.events"
          :live="!error && !current.complete ? current : undefined"
        />
        <Notice
          v-else
          loading-label="正在读取任务记录"
          :busy="log.isFetching.value"
          :error="log.error.value"
          empty="暂无记录"
          @retry="log.refetch()"
        />
      </QueueTransfer>
    </section>
    <QueueDialog
      v-if="adding || remove"
      :remove="remove"
      @close="
        () => {
          adding = false
          remove = undefined
        }
      "
      @added="added"
      @removed="removed"
    />
  </div>
</template>
