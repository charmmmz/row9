<script setup lang="ts">
import { computed } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { ArrowUpRight, Bell, ChevronRight, CircleCheck, RefreshCw } from '@lucide/vue'
import { request, allowed, type Film } from './api'
import {
  calendarEvents,
  dayName,
  shortDay,
  code,
  releaseStatus,
  type CalendarFeed,
  type CalendarType,
  type CalendarEvent,
  type Episode,
  type Sub,
} from './following'
import FollowCalendar from './FollowCalendar.vue'
import Poster from './Poster.vue'
import Notice from './Notice.vue'

const props = defineProps<{
  day: string
  today: string
  narrow: boolean
  scheduled: { work: Sub; ep: Episode }[]
  items: Sub[]
  loading: boolean
  failed: boolean
}>()
const kind = defineModel<CalendarType>('kind', { required: true })
const only = defineModel<boolean>('only', { required: true })
const emit = defineEmits<{ select: [day: string]; details: [film: Film]; retry: [] }>()
const month = computed(() => props.day.slice(0, 7))
const { data, error, refetch, isFetching } = useQuery({
  queryKey: computed(() => ['following', 'calendar', month.value] as const),
  queryFn: ({ signal, queryKey }) => request<CalendarFeed>('following/calendar?month=' + queryKey[2], signal),
  staleTime: 30000,
  refetchInterval: (query) => (query.state.data?.pending ? 3000 : 60000),
})
const events = computed(() =>
  calendarEvents(data.value, props.scheduled, props.items, kind.value, only.value),
)
const marks = computed(() => {
  const days = new Map<string, Set<string>>()
  for (const { work, ep } of events.value) {
    const types = days.get(ep.date) || new Set()
    types.add(work.type)
    days.set(ep.date, types)
  }
  return days
})
const current = computed(() => events.value.filter((e) => e.ep.date === props.day))
const later = computed(() => events.value.filter((e) => e.ep.date > props.day).slice(0, props.narrow ? 6 : 3))
const featured = computed(() => {
  const [first, ...rest] = current.value
  if (!first) return []
  const other = rest.find((e) => e.work.type !== first.work.type) || rest[0]
  return other ? [first, other] : [first]
})
const rest = computed(() => current.value.filter((e) => !featured.value.includes(e)))
const counts = computed(() => {
  const films = current.value.filter((e) => e.work.type === 'MOV').length,
    tv = current.value.length - films
  return [films && films + ' 部电影', tv && tv + ' 集更新'].filter(Boolean).join(' · ')
})
const busy = computed(
  () => props.loading || (!only.value && ((!data.value && isFetching.value) || data.value?.pending)),
)
const incomplete = computed(() => props.failed || !!error.value || (!only.value && data.value?.partial))
const label = ({ work, ep }: CalendarEvent) =>
  work.type === 'MOV' ? '数字发行' : '第 ' + work.season + ' 季 · 第 ' + ep.n + ' 集'
function retry() {
  void refetch()
  emit('retry')
}
function status(e: CalendarEvent) {
  if (e.state === 'have') return '已入库'
  if (e.state === 'job') return '下载中'
  if (e.sub?.state === 'P') return '订阅已暂停'
  if (e.status) return releaseStatus[e.status]
  if (e.sub && e.work.type === 'MOV' && e.ep.date > props.today) return '发行当天自动搜索 1 次'
  return e.sub ? '已订阅' : allowed('资源搜索') ? '订阅' : '查看详情'
}
function open(e: CalendarEvent) {
  const tv = e.work.type === 'TV'
  const note = tv ? label(e) : '全球最早数字发行日'
  const detail = e.status === 'unmatched' ? '已自动搜索 1 次，暂无匹配资源' : status(e)
  emit('details', {
    ...e.work,
    key: e.work.type + ':' + e.work.tmdbid,
    episode: tv ? code(e.work, e.ep.n) : undefined,
    spec_episode: tv ? e.ep.n : undefined,
    calendarNote: [note, e.ep.date, e.status || e.sub ? detail : ''].filter(Boolean).join(' · '),
  })
}
</script>
<template>
  <div class="calendar-tools">
    <div class="calendar-types" role="group" aria-label="日程类型">
      <button
        v-for="k in ['all', 'MOV', 'TV'] as const"
        :key="k"
        :aria-pressed="kind === k"
        @click="kind = k"
      >
        <i v-if="k !== 'all'" class="cal-dot" :class="{ tv: k === 'TV' }"></i
        >{{ { all: '全部', MOV: '电影', TV: '剧集' }[k] }}
      </button>
    </div>
    <button v-if="allowed('探索')" class="cal-link" :aria-pressed="only" @click="only = !only">
      <Bell />只看已订阅
    </button>
  </div>
  <div class="release-agenda">
    <section class="cal-picker">
      <FollowCalendar
        :day="day"
        :today="today"
        :narrow="narrow"
        :counts="marks"
        @select="emit('select', $event)"
      />
    </section>
    <section class="cal-day" aria-live="polite">
      <div class="cal-heading">
        <h2>{{ day === today ? '今天' : shortDay(day) }}</h2>
        <small>{{ day === today ? shortDay(day) + ' · ' : '' }}周{{ dayName(day) }}</small>
        <span></span><small>{{ counts }}</small>
      </div>
      <div class="cal-features" v-if="featured.length">
        <button v-for="e in featured" :key="e.id" :class="{ tv: e.work.type === 'TV' }" @click="open(e)">
          <Poster :src="e.work.backdrop" :fallback="e.work.image" />
          <span class="cal-copy">
            <span class="cal-label"
              ><i class="cal-dot"></i>{{ narrow ? '' : e.work.type === 'TV' ? '剧集 · ' : '电影 · '
              }}{{ label(e) }}</span
            >
            <strong>{{ e.work.title }}</strong>
            <span class="cal-state"
              ><CircleCheck
                v-if="e.state === 'have' || e.status === 'matched' || e.status === 'unmatched'" /><Bell
                v-else />
              {{ status(e) }}<ArrowUpRight
            /></span>
          </span>
        </button>
      </div>
      <Notice
        v-else-if="!incomplete"
        :busy="busy"
        loading-label="正在读取日程"
        :empty="only ? '这天没有已订阅的日程' : '这天暂无日程'"
        @retry="retry"
      />
      <button v-for="e in rest" :key="e.id" class="cal-item" @click="open(e)">
        <Poster :src="e.work.image" :fallback="e.work.backdrop" />
        <span class="grow"
          ><strong>{{ e.work.title }}</strong>
          <small class="cal-label"
            ><i class="cal-dot" :class="{ tv: e.work.type === 'TV' }"></i>{{ label(e) }}</small
          >
        </span>
        <em v-if="!narrow">{{ e.work.original_title }}</em>
        <span class="cal-state" :class="{ ok: e.state === 'have' }">{{ status(e) }}</span
        ><ChevronRight />
      </button>
      <button
        class="cal-link"
        v-if="incomplete"
        @click="retry"
      >
        <RefreshCw />部分日程暂不可用，重试
      </button>
    </section>
    <section v-if="later.length" class="cal-next">
      <div class="cal-heading">
        <h2>接下来</h2>
        <span></span>
      </div>
      <button class="cal-item" v-for="e in later" :key="e.id" @click="emit('select', e.ep.date)">
        <span class="cal-stamp"
          >{{ Number(e.ep.date.slice(5, 7)) }} 月<b>{{ Number(e.ep.date.slice(8)) }}</b></span
        >
        <Poster :src="e.work.image" :fallback="e.work.backdrop" />
        <span class="grow"
          ><strong>{{ e.work.title }}</strong>
          <small class="cal-label"
            ><i class="cal-dot" :class="{ tv: e.work.type === 'TV' }"></i>{{ label(e) }}</small
          > </span
        ><ChevronRight />
      </button>
    </section>
  </div>
</template>
