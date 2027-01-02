<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, nextTick, onMounted, onUnmounted, ref, shallowRef, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import {
  ArrowLeft,
  BookmarkCheck,
  ChevronRight,
  Pause,
  Plus,
  History,
  RefreshCw,
  X,
} from '@lucide/vue'
import { allowed, request, session, type Film } from './api'
import { region } from './tmdbPreferences'
import DownloadConfirm from './DownloadConfirm.vue'
import FollowBadge from './FollowBadge.vue'
import FollowAgenda from './FollowAgenda.vue'
import { createCalendarPreferences } from './calendarPreferences'
import FollowDetail from './FollowDetail.vue'
import FollowPicker from './FollowPicker.vue'
import Notice from './Notice.vue'
import Poster from './Poster.vue'
import { useComparisonLibrary } from './resourceData'
import type { Candidate } from './resourceScore'
import { useSeasonData } from './followData'
import {
  calendarRefreshMessage,
  code,
  dayName,
  key,
  logLabel,
  ruleLabel,
  seasonLabel,
  shortDay,
  type Board,
  type CalendarFeed,
  type Part,
  type RecordItem,
  type Rules,
  type Sub,
  type Work,
} from './following'
import './following.css'
import './agenda.css'

const emit=defineEmits<{ details: [film: Film];select:[film?:Film] }>()
const cache = useQueryClient()
const router = useRouter(),
  route = useRoute()
const canFollow = allowed('订阅管理')
const refreshing = ref(false)
const refreshNote = ref('')
const refreshController = new AbortController()
const { data: calendar, isFetching: fetchingCalendar, error: calendarError, refetch: reloadCalendar } = useQuery({
  queryKey: ['following', 'agenda'],
  queryFn: ({ signal }) => request<CalendarFeed>('following/agenda', signal),
  staleTime: 60000,
  refetchOnWindowFocus: true,
  refetchInterval: query => refreshing.value ? false : query.state.data?.pending ? 10000 : 60000,
})

async function refreshAgenda() {
  if (!calendar.value?.canRefresh || refreshing.value) return
  const previous = calendar.value.updated
  const path = 'following/agenda/refresh'
  const { signal } = refreshController
  refreshing.value = true
  refreshNote.value = ''
  notice.value = ''
  try {
    let status = await request<{ refreshing: boolean }>(path, signal, {})
    while (status.refreshing) {
      await new Promise(resolve => setTimeout(resolve, 3000))
      if (signal.aborted) return
      status = await request(path, signal)
    }
    await cache.invalidateQueries({ queryKey: ['movie-releases'] })
    const result = await reloadCalendar()
    if (!result.error && result.data) {
      refreshNote.value = calendarRefreshMessage(result.data, previous)
      if (!refreshNote.value) notice.value = '日历已刷新'
    }
  } catch (error) {
    if (!signal.aborted) refreshNote.value = (error as Error).message
  } finally {
    refreshing.value = false
  }
}
const {
  data: subscriptions,
  error,
  isFetching,
  refetch,
} = useQuery({
  queryKey: ['following', 'board'],
  enabled: canFollow,
  queryFn: ({ signal }) => request<Board>('following/board', signal),
  staleTime: 15000,
  refetchOnWindowFocus: true,
  refetchInterval: 60000,
})
const board = computed<Board | undefined>(() => subscriptions.value || (calendar.value
  ? { items: [], history: [], today: calendar.value.today } : undefined))
// Either source can provide usable events. Only declare the day empty when both have settled.
const agendaWaiting = computed(() => !!(
  (fetchingCalendar.value && (!calendar.value || calendarError.value)) ||
  (isFetching.value && (!subscriptions.value || error.value))
))
function retryAgenda() {
  if (calendarError.value) void reloadCalendar()
  if (error.value) void refetch()
}
const tabs = ['日程', '缺集', '订阅']
const calendarFilters = createCalendarPreferences(session.scope, canFollow && allowed('探索'))
const { subKind } = calendarFilters
const tab = ref(0),
  date = ref(''),
  keyword = ref('')
const today = computed(() => calendar.value?.today || board.value?.today || '')
const day = computed(() => date.value || today.value)
const items = computed(() => board.value?.items || [])
const picked = shallowRef<Work>()
const draft = shallowRef<Sub>()
const pane = ref('main'),
  previous = ref('main')
const ep = ref<number>(),
  origin = ref<number>(),
  pack = ref(false)
const adding = ref(false),
  busy = ref(false),
  warning = ref(''),
  notice = ref('')
const page = ref<HTMLElement>(),
  sheet = ref<HTMLElement>()
const phone = ref(false)
const focused = computed(() => !!route.query.detail || pane.value !== 'main')
const reviewItem = shallowRef<Candidate>(),
  search = ref('')
const reviewing = computed(() => !!route.query.review && !!reviewItem.value)
const { shelf } = useComparisonLibrary(reviewItem)
const works = computed(() => {
  const all = new Map(items.value.map((s) => [key(s), s as Work]))
  if (picked.value && !all.has(key(picked.value))) all.set(key(picked.value), picked.value)
  return Array.from(all.values())
})
const seasonData = useSeasonData(works, today, w => {
  const dates = calendar.value?.schedules[key(w)]
  // Only explicit subscription/history actions can look up a title outside the saved schedule.
  return dates ?? (tab.value === 0 && !focused.value ? [] : undefined)
})
const { entries, feed } = seasonData
const loading = computed(() => [...entries.value.values()].some((info) => info.loading))
const failed = computed(() => !!feed.failure.value || [...entries.value.values()].some((info) => info.failed))
const episodes = (w: Work) => entries.value.get(key(w))?.list || []
const events = computed(() =>
  items.value
    .flatMap((work) =>
      episodes(work)
        .filter((ep) => ep.date && (work.type === 'MOV' ? ep.name === '数字发行' : ep.n >= (work.start || 1)))
        .map((ep) => ({ work, ep })),
    )
    .sort((a, b) => a.ep.date.localeCompare(b.ep.date)),
)
const gaps = computed(() => events.value.filter(({ work, ep }) => work.type === 'TV' && ep.state === 'miss'))
type Group = { name: string; sub?: string; empty?: string; mode: string; rows: Part[] }
const groups = computed<Group[]>(() => {
  if (tab.value === 1)
    return [
      {
        name: '已播缺集',
        sub: gaps.value.length
          ? new Set(gaps.value.map((row) => key(row.work))).size + ' 部 · ' + gaps.value.length + ' 集'
          : '',
        mode: 'gap',
        rows: gaps.value,
        empty: '暂无已确认的缺集',
      },
    ]
  if (tab.value === 2)
    return ['MOV', 'TV']
      .filter(type => subKind.value === 'all' || type === subKind.value)
      .map((type) => {
        const rows = items.value.filter((s) => s.type === type).map((work) => ({ work }))
        return { name: type === 'TV' ? '剧集' : '电影', sub: rows.length + ' 部', rows, mode: 'all' }
      })
      .filter((group) => group.rows.length)
  if (tab.value === 3) {
    const history = board.value?.history || []
    return [
      {
        name: '执行历史',
        mode: 'log',
        sub: history.length ? '最近 ' + history.length + ' 条' : '',
        rows: history.map((work) => ({ work })),
        empty: '暂无执行记录',
      },
    ]
  }
  return []
})
const rows = computed(() => groups.value.flatMap((g) => g.rows))
const first = computed(() => rows.value[0])
const current = computed(() => picked.value || first.value?.work)
const work = computed(
  () => current.value && (items.value.find((s) => key(s) === key(current.value!)) || current.value),
)
const number = computed(() => (picked.value ? ep.value : first.value?.ep?.n))
watch([work,number,phone,focused,pane],([film,n,mobile,detail,mode])=>{
  if(!film||(mobile&&!detail)||mode==='pick')return emit('select',undefined)
  emit('select',{...film,key:film.type+':'+film.tmdbid,episode:n?'S'+film.season+'E'+n:undefined})
},{immediate:true})
const partial = computed(() => items.value.some((w) => w.type === 'TV' && entries.value.get(key(w))?.partial))
const selected = (r: Part) =>
  !phone.value &&
  pane.value !== 'pick' &&
  current.value?.key === r.work.key &&
  (tab.value >= 2 || (picked.value ? origin.value : first.value?.ep?.n) === r.ep?.n)
function subtitle({ work: w, ep: e }: Part, mode: string) {
  const prefix = seasonLabel(w)
  if (mode === 'all') {
    const release = session.tmdbPreferences
      ? calendar.value?.releases?.[w.tmdbid]?.[region.value]?.['数字发行']
      : episodes(w).find(entry => entry.name === '数字发行')?.date
    const when = w.type === 'TV' ? prefix : release ? shortDay(release) + '数字发行' : '数字发行日期待定'
    return when + ' · ' + ruleLabel((w as Sub).rules)
  }
  if (mode === 'log') return prefix + ' · ' + logLabel(w as RecordItem)
  if (!e || !w.season) return ['电影', e?.name].filter(Boolean).join(' · ')
  return [
    code(w, e.n),
    mode === 'later' ? '周' + dayName(e.date) : mode === 'gap' ? shortDay(e.date) + '播出' : e.name,
  ]
    .filter(Boolean)
    .join(' · ')
}
function stamp(r: Work) {
  const time = (r as RecordItem).time
  return time.slice(0, 10) === today.value ? time.slice(11, 16) : time.slice(5, 10)
}
function count(w: Work) {
  const list = episodes(w)
  return w.type === 'TV' && list.length && entries.value.get(key(w))?.stock?.complete
    ? list.filter((e) => e.state === 'have').length + ' / ' + list.length + ' 集'
    : ''
}
function reset() {
  picked.value = undefined
  adding.value = false
  ep.value = origin.value = undefined
  pane.value = previous.value = 'main'
  warning.value = ''
}
function switchTab(n: number) {
  if (!busy.value) {
    reset()
    tab.value = n
    if (n === 3 && first.value && !phone.value) choose(first.value, true)
  }
}
watch(() => route.query.calendar, value => {
  if (value === '1') {
    switchTab(0)
    date.value = ''
    router.replace({ query: {} })
  }
}, { immediate: true })
function chooseDate(d: string) {
  if (!busy.value) {
    reset()
    date.value = d
  }
}
function focusPane() {
  nextTick(() => {
    const el = sheet.value
    if (!el) return
    if (phone.value) window.scrollTo(0, 0)
    else if (el.getBoundingClientRect().top < 80) el.scrollIntoView({ block: 'start' })
    const input = el.querySelector<HTMLInputElement>('input[type=search]')
    if (input) input.focus({ preventScroll: true })
    else el.focus({ preventScroll: true })
  })
}
let returnButton: HTMLElement | undefined
async function enter(button?: HTMLElement) {
  if (phone.value && !route.query.detail) {
    returnButton = button
    // The router must save the list offset before the detail pane scrolls to the top.
    await router.push({ query: { ...route.query, detail: '1' } })
    if (!route.query.detail) return
  }
  focusPane()
}
function choose(r: Part, keyboard = false, button?: HTMLElement) {
  if (busy.value) return
  reset()
  picked.value = r.work
  ep.value = origin.value = r.ep?.n
  if (tab.value === 3) pane.value = 'log'
  if (!keyboard) void enter(button)
}
function open(name: string) {
  if (busy.value) return
  warning.value = ''
  if (!picked.value && name !== 'pick') {
    picked.value = first.value?.work
    ep.value = origin.value = first.value?.ep?.n
  }
  if (name === 'pick') {
    reset()
    keyword.value = ''
    adding.value = true
  }
  previous.value = ['pick', 'menu'].includes(pane.value) ? pane.value : 'main'
  pane.value = name
  draft.value = work.value && items.value.find((s) => key(s) === key(work.value!))
  if (name === 'pick') enter()
  else focusPane()
}
function pick(w: Work) {
  picked.value = w
  ep.value = undefined
  open('edit')
}
function season(n: number) {
  if (!work.value || busy.value) return
  const target = {
    ...work.value,
    season: n,
    total: undefined,
    start: 1,
    key: work.value.type + ':' + work.value.tmdbid + ':' + n,
  }
  const sub = items.value.find((s) => key(s) === key(target))
  picked.value = sub || target
  draft.value = sub
  ep.value = origin.value = undefined
  warning.value = ''
}
function find(n: number) {
  open('find')
  pack.value = !n && work.value?.type === 'TV'
  ep.value = n || undefined
}
function selectEpisode(n: number) {
  if (!picked.value) {
    picked.value = first.value?.work
    origin.value = first.value?.ep?.n
  }
  ep.value = n
}
function home() {
  if (busy.value) return
  if (route.query.detail) router.back()
  else reset()
}
function back() {
  if (busy.value) return
  if (reviewing.value) {
    router.back()
    return
  }
  if (pane.value === 'pick' || pane.value === 'main') {
    home()
    return
  }
  if (previous.value === 'pick') {
    picked.value = undefined
    pane.value = 'pick'
  } else pane.value = previous.value
  previous.value = 'main'
  warning.value = ''
  focusPane()
}
function review(id: string, c: Candidate) {
  search.value = id
  reviewItem.value = c
  router.push({ query: { ...route.query, review: '1' } })
}
watch(
  () => route.query.review,
  (value, old) => {
    if (!value && old) {
      reviewItem.value = undefined
      cache.invalidateQueries({ queryKey: ['film-library'] })
      focusPane()
    }
  },
)
watch(
  () => route.query.detail,
  async (value, old) => {
    if (!value && old) {
      reset()
      await nextTick()
      returnButton?.focus({ preventScroll: true })
      returnButton = undefined
    }
  },
)
function subscriptionSaved(operation: string) {
  notice.value = operation === 'cancel' ? '已取消订阅' : operation === 'edit' ? '订阅条件已保存' : '已保存订阅'
  if (operation === 'add') tab.value = 2
  home()
}
async function change(rules?: Rules) {
  if (busy.value || !work.value) return
  const w = work.value
  const operation = pane.value === 'edit' ? (draft.value ? 'edit' : 'add') : pane.value
  const body = draft.value
    ? { rid: draft.value.rid, revision: draft.value.revision }
    : { tmdbid: w.tmdbid, title: w.title, season: w.season }
  busy.value = true
  warning.value = notice.value = ''
  try {
    await request('following/change', undefined, { operation, type: w.type, ...body, rules })
    await Promise.all(
      ['following', 'films', 'film-subscriptions', 'subscriptions'].map((name) =>
        cache.invalidateQueries({ queryKey: [name] }),
      ),
    )
    notice.value = (
      {
        edit: '订阅条件已保存',
        pause: '订阅已暂停',
        resume: '订阅已恢复',
        cancel: '已取消订阅',
        add: '已添加订阅',
      } as Record<string, string>
    )[operation]
    adding.value = false
    if (operation === 'cancel') {
      reset()
      if (route.query.detail) router.back()
    } else {
      picked.value = items.value.find((s) => key(w) === key(s)) || w
      if (operation === 'add') tab.value = 2
      pane.value = 'main'
    }
  } catch (e) {
    warning.value = (e as Error).message
    if ((e as { status?: number }).status === 409) await refetch()
  } finally {
    busy.value = false
  }
}
function keyboard(e: KeyboardEvent) {
  if (
    e.isComposing ||
    e.defaultPrevented ||
    document.querySelector('dialog[open]') ||
    (e.target as HTMLElement).matches('select')
  )
    return
  if (e.key === 'Escape') {
    e.preventDefault()
    back()
    return
  }
  if (
    phone.value ||
    reviewing.value ||
    !['main', 'log'].includes(pane.value) ||
    !['ArrowUp', 'ArrowDown'].includes(e.key) ||
    !rows.value.length
  )
    return
  e.preventDefault()
  const index =
    (rows.value.findIndex(selected) + (e.key === 'ArrowUp' ? -1 : 1) + rows.value.length) % rows.value.length
  choose(rows.value[index], true)
  nextTick(() => page.value?.querySelectorAll<HTMLButtonElement>('.agenda .f-row')[index]?.focus())
}
const resize = new ResizeObserver(([entry]) => (phone.value = entry.contentRect.width <= 700))
onMounted(() => {
  if (route.query.detail || route.query.review) router.replace({ query: {} })
  if (page.value) resize.observe(page.value)
  document.addEventListener('keydown', keyboard)
})
onUnmounted(() => {
  refreshController.abort()
  resize.disconnect()
  document.removeEventListener('keydown', keyboard)
})
</script>
<template>
  <section ref="page" class="follow-page">
    <DownloadConfirm
      v-if="reviewing && reviewItem"
      :item="reviewItem"
      :search="search"
      :shelf="shelf"
      :from-comparison="false"
      :title="work?.title"
      :year="String(work?.year || '')"
      :backdrop="work?.backdrop"
      @back="back"
    />
    <div v-show="!reviewing" class="follow-body" :class="{ focused }">
      <div class="f-page">
        <div class="f-mast">
          <h1>日历</h1>
          <RouterLink to="/subscriptions" class="link" v-show="tab === 2">高级订阅<ChevronRight/></RouterLink>
          <button v-if="tab === 0 && calendar?.canRefresh" class="f-soft f-refresh"
            type="button" :disabled="refreshing" :aria-busy="refreshing" @click="refreshAgenda"
            :aria-label="refreshing ? '正在刷新排期' : '立即刷新'" title="立即刷新日历排期">
            <LoadingStatus v-if="refreshing" in-button label="正在刷新排期" />
            <template v-else><RefreshCw /><span>立即刷新</span></template>
          </button>
          <button class="f-primary" v-if="canFollow && allowed('资源搜索')" :disabled="busy || !board" @click="open('pick')">
            <Plus />添加订阅
          </button>
          <div v-if="canFollow" class="sections r9-section-tabs" role="group" aria-label="日历栏目">
            <button
              v-for="i in [0, 2, 1]"
              :key="i"
              :aria-pressed="tab === i || (i === 2 && tab === 3)"
              :disabled="busy"
              @click="switchTab(i)"
            >
              {{ tabs[i] }}<span v-if="i === 2 && items.length">{{ items.length }}</span><span v-if="i === 1 && gaps.length" class="f-count">{{ gaps.length }}</span>
            </button>
          </div>
        </div>
        <div v-if="tab === 0 && refreshNote" class="f-line alert" role="status">
          {{ refreshNote }}
          <button class="ico" aria-label="关闭刷新提示" @click="refreshNote = ''"><X /></button>
        </div>
        <div class="sr-only" role="status">{{ notice }}</div>
        <div v-if="tab >= 2 && (!phone || !focused)" class="calendar-tools">
          <div class="calendar-types" v-if="tab === 2">
            <button v-for="k in (['all','MOV','TV'] as const)" :key="k" :aria-pressed="subKind === k"
              @click="reset(); subKind = k"><i v-if="k !== 'all'" class="cal-dot" :class="{tv:k==='TV'}"></i>{{ { all:'全部', MOV:'电影', TV:'剧集' }[k] }}</button>
          </div>
          <button class="cal-link" @click="switchTab(tab === 3 ? 2 : 3)">
            <History />{{ tab === 3 ? '返回订阅' : '执行历史' }}
          </button>
        </div>
        <Notice v-if="!board" :loading-label="tab === 0 ? '正在读取日程' : '正在读取订阅'"
          :busy="agendaWaiting" :error="calendarError || error" @retry="retryAgenda" />
        <FollowAgenda v-else-if="tab === 0 && !focused" :filters="calendarFilters"
          :day="day" :today="today" :narrow="phone" :scheduled="events" :items="items"
          :catalog="calendar" :loading="agendaWaiting" :failed="!!calendarError" :subscription-failed="!!error"
          @retry="retryAgenda" @select="chooseDate" @details="emit('details',$event)" />
        <div v-else class="cols">
          <section v-if="tab !== 0" class="agenda" aria-label="订阅列表">
            <LoadingStatus v-if="!subscriptions && isFetching" label="正在读取订阅" />
            <template v-for="group in subscriptions ? groups : []" :key="group.name">
              <div class="f-line f-group" :class="{ start: tab !== 0 && group === groups[0] }">
                <h3>{{ group.name }}</h3>
                <span class="grow"></span><span class="sub">{{ group.sub }}</span>
              </div>
              <button
                v-for="r in group.rows"
                :key="r.work.key + '-' + r.ep?.n"
                class="f-row"
                :aria-pressed="selected(r)"
                :disabled="busy"
                @click="choose(r, false, $event.currentTarget as HTMLElement)"
              >
                <Poster class="f-art" :src="r.work.image" />
                <span class="grow"
                  ><strong>{{ r.work.title }}</strong
                  ><small>{{ subtitle(r, group.mode) }}</small></span
                >
                <span v-if="group.mode === 'later'" class="later">{{ shortDay(r.ep!.date) }}</span>
                <span v-else-if="group.mode === 'gap'" class="f-line trail hot"
                  >补第 {{ r.ep?.n }} 集<ChevronRight
                /></span>
                <span v-else-if="group.mode === 'log'" class="later">{{ stamp(r.work) }}</span>
                <FollowBadge v-else-if="r.ep" :ep="r.ep" />
                <span v-else-if="(r.work as Sub).state === 'P'" class="f-line trail muted"
                  ><Pause />已暂停</span
                >
                <span v-else-if="count(r.work)" class="later">{{ count(r.work) }}</span>
                <BookmarkCheck v-else class="muted" />
              </button>
              <p class="blank" v-if="!error && !group.rows.length && group.empty && (tab !== 1 || !failed)">
                <LoadingStatus v-if="loading && tab < 2" :label="tab === 0 ? '正在读取日程' : '正在核对缺集'" />
                <template v-else>{{ group.empty }}</template>
              </p>
            </template>
            <Notice v-if="error" class="compact" error="订阅读取失败" :busy="isFetching" loading-label="正在读取订阅" @retry="refetch()" />
            <p class="blank" v-else-if="subscriptions && !groups.length">
              {{ subKind === 'MOV' ? '暂无电影订阅' : subKind === 'TV' ? '暂无剧集订阅' : '暂无订阅' }}
            </p>
            <template v-if="tab < 2">
              <button class="list-link" v-if="failed" @click="seasonData.retry">
                <RefreshCw />部分数据读取失败，重试
              </button>
              <p class="footnote" v-else-if="partial && !loading">
                日期、馆藏或下载任务不全的分集，暂不计入缺集。
              </p>
            </template>
          </section>
          <section v-if="pane === 'pick' || work || warning" class="f-sheet"
            :style="tab === 0 ? { gridColumn: '1 / -1' } : undefined" aria-label="订阅详情" ref="sheet" tabindex="-1">
            <p v-if="warning" class="note" role="alert">{{ warning }}</p>
            <div v-if="pane === 'pick'" class="subpage">
              <div class="backbar">
                <button class="ico" aria-label="返回" @click="home"><ArrowLeft /></button>
                <h3>新增订阅</h3>
              </div>
              <FollowPicker v-model="keyword" @pick="pick" />
            </div>
            <FollowDetail
              v-else-if="work"
              :work="work"
              :board="board"
              :data="seasonData"
              :pane="pane"
              :ep="number"
              :pack="pack"
              :adding="adding"
              :busy="busy"
              :draft="draft"
              @home="home"
              @open="open"
              @back="back"
              @select="selectEpisode"
              @season="season"
              @find="find"
              @saving="busy = $event"
              @saved="subscriptionSaved"
              @change="change"
              @review="review"
              @details="$emit('details', $event)"
            />
          </section>
        </div>
      </div>
    </div>
  </section>
</template>
