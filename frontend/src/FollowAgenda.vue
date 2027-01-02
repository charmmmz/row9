<script setup lang="ts">
import { region } from './tmdbPreferences'
import { computed, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import {
  ArrowUpRight, Bell, CalendarSync as SyncIcon, ChevronDown, ChevronLeft, ChevronRight,
  CircleCheck, Clock, Info, SlidersHorizontal,
} from '@lucide/vue'
import CalendarMovieSearch from './CalendarMovieSearch.vue'
import CalendarReminder from './CalendarReminder.vue'
import CalendarSync from './CalendarSync.vue'
import LoadingStatus from './LoadingStatus.vue'
import { useCalendarSync } from './useCalendarSync'
import type { createCalendarPreferences } from './calendarPreferences'
import { allowed, session, type Film } from './api'
import { calendarEvent } from './discoverModel'
import {
  calendarEvents, calendarFeature, dayName, shortDay, moveDay, code, releaseDetailStatus, releaseLabel, releaseStatus, releaseFormats, releaseRanges,
  type CalendarFeed, type CalendarEvent, type Episode, type Sub,
} from './following'
import FollowCalendar from './FollowCalendar.vue'
import Poster from './Poster.vue'
import CoverSwap from './CoverSwap.vue'
import { useCoverHints } from './useCoverPreload'
import Notice from './Notice.vue'
import InlineReveal from './InlineReveal.vue'
import ResourceModal from './ResourceModal.vue'

const props = defineProps<{
  filters: ReturnType<typeof createCalendarPreferences>
  day: string
  today: string
  narrow: boolean
  scheduled: { work: Sub; ep: Episode }[]
  items: Sub[]
  catalog?: CalendarFeed
  loading: boolean
  failed: boolean
  subscriptionFailed?: boolean
}>()
const { kind, format, only, days, list, setKind, canFilter, reset: resetFilters } = props.filters
const emit = defineEmits<{ select: [day: string]; details: [film: Film]; retry: [] }>()
const route = useRoute()
const movieQuery = ref('')
const expanded = ref(false)
const modal = ref<'update' | 'reminder'>()
const reminder = ref<CalendarEvent>()
const downloaded = ref(new Set<string>())
const supportsSync = computed(() => props.catalog?.calendarSync === true)
const sync = useCalendarSync(supportsSync, computed(() => props.catalog?.updated))
const controls = computed(() => supportsSync.value ? sync : undefined)
const { showing, busy: saving, problem } = sync
watch([() => route.query.view, () => route.query.days], ([view, range]) => {
  props.filters.openView(view, range)
  if (view === 'upcoming') emit('select', props.today)
}, { immediate: true })
watch([kind, region, format, only, days, list], () => { expanded.value = false })
const filtered = computed(() => only.value || kind.value !== 'all')
function select(day: string) {
  cancel()
  list.value = false
  emit('select', day)
}
const events = computed(() => calendarEvents(
  props.catalog, props.scheduled, props.items, kind.value, only.value, region.value, format.value,
))
const marks = computed(() => {
  const days = new Map<string, Set<string>>()
  for (const { work, ep } of events.value) {
    const types = days.get(ep.date) || new Set()
    types.add(work.type)
    days.set(ep.date, types)
  }
  return days
})
const current = computed(() => events.value.filter(e => e.ep.date === props.day))
const later = computed(() => events.value.filter(e => e.ep.date > props.day).slice(0, 2))
const future = computed(() => {
  const until = moveDay(props.today, days.value)
  return events.value.filter(e => e.ep.date >= props.today && e.ep.date < until)
})
const featured = computed(() => list.value ? undefined : calendarFeature(current.value))
const { root: calendarDay, intent, cancel } = useCoverHints<string>(date =>
  calendarFeature(events.value.filter(e => e.ep.date === date))?.work.backdrop)
function preview(date?: string) {
  if (date && date !== props.day && !list.value) intent(date)
  else cancel()
}
const rows = computed(() => list.value ? future.value.slice(0, 6) : current.value.filter(e => e !== featured.value))
const failure = computed(() => props.failed ? '读取日程失败' : props.subscriptionFailed ? '订阅读取失败' : '')
const busy = computed(() => props.loading || (!failure.value && !!props.catalog?.pending))
const stale = computed(() => props.catalog?.stale || props.catalog?.partial)
const empty = computed(() => {
  const c = props.catalog
  if (c?.partial && !c.updated) return '排期暂不可用'
  if (!list.value && ((c?.start && props.day < c.start) || (c?.end && props.day > c.end))) return '当天超出已保存的公开排期范围'
  return only.value ? '暂无已订阅的日程' : filtered.value ? '暂无符合条件的日程' : '暂无日程'
})
const label = ({ work, ep }: CalendarEvent) => work.type === 'MOV'
  ? ep.name || '数字发行'
  : '第 ' + work.season + ' 季 · 第 ' + ep.n + ' 集'
function status(e: CalendarEvent) {
  if (e.state === 'have') return '已入库'
  if (e.state === 'job') return '下载中'
  if (e.sub?.state === 'P') return '订阅已暂停'
  if (e.status) return releaseStatus[e.status]
  return e.sub ? '已订阅' : ''
}
function open(e: CalendarEvent) {
  const tv = e.work.type === 'TV'
  const detail = status(e)
  const dates = !tv && props.catalog?.releases?.[e.work.tmdbid]
  emit('details', {
    ...e.work,
    key: e.work.type + ':' + e.work.tmdbid,
    episode: tv ? code(e.work, e.ep.n) : undefined,
    spec_episode: tv ? e.ep.n : undefined,
    releaseSchedule: dates ? { dates, region: region.value, today: props.today, status: detail } : undefined,
    calendarNote: dates ? undefined : [label(e), e.ep.date, releaseDetailStatus(detail)].filter(Boolean).join(' · '),
  })
}
function remind(e: CalendarEvent) {
  problem.value = ''
  reminder.value = e
  modal.value = 'reminder'
}
async function toggleSeason(e: CalendarEvent) {
  if (await sync.toggle(e, true)) modal.value = undefined
}
function download(e: CalendarEvent) {
  const event = calendarEvent({ ...e.work, event_id: e.id, event_date: e.ep.date, event_type_name: label(e) })
  if (!event) return
  const href = URL.createObjectURL(new Blob([event], { type: 'text/calendar;charset=utf-8' }))
  const link = document.createElement('a')
  link.href = href
  link.download = 'Row9-' + e.ep.date + '-' + e.work.tmdbid + '.ics'
  link.click()
  downloaded.value.add(e.id)
  setTimeout(() => URL.revokeObjectURL(href), 60000)
  modal.value = undefined
}
</script>
<template>
  <div class="agenda-toolbar">
    <CalendarMovieSearch v-if="session.movieReleases && allowed('资源搜索')" v-model="movieQuery" @details="emit('details', $event)" />
    <div v-show="!movieQuery.trim()" class="calendar-tools">
      <div class="calendar-types" role="group" aria-label="日程类型">
        <button v-for="k in ['all', 'MOV', 'TV'] as const" :key="k" :aria-pressed="kind === k" @click="setKind(k)">
          <i v-if="k !== 'all'" class="cal-dot" :class="{ tv: k === 'TV' }"></i>
          {{ { all: '全部', MOV: '电影', TV: '剧集' }[k] }}
        </button>
      </div>
      <div class="cal-options cal-fields">
        <label v-if="kind !== 'TV'" :class="{ 'cal-format-icon': narrow, filtered: format }">
          <SlidersHorizontal v-if="narrow" aria-hidden="true" />
          <select v-model="format" aria-label="电影发行类型">
            <option value="">全部发行</option>
            <option v-for="value in releaseFormats" :key="value">{{ value }}</option>
          </select>
          <ChevronDown v-if="!narrow" aria-hidden="true" />
        </label>
        <button v-if="canFilter" class="cal-link" aria-label="只看已订阅" :aria-pressed="only" @click="only = !only">
          <Bell /><template v-if="!narrow">只看已订阅</template>
        </button>
      </div>
    </div>
  </div>
  <div v-show="!movieQuery.trim()" class="release-agenda">
    <section class="cal-picker">
      <FollowCalendar :day="day" :today="today" :narrow="narrow" :counts="marks" @select="select" @preview="preview" />
      <button v-if="!narrow && catalog?.updated" class="cal-sync" :class="{ stale }" @click="modal = 'update'">
        <Clock v-if="stale" /><CircleCheck v-else />
        {{ stale ? '使用上次保存的排期' : (catalog.updated.startsWith(today) ? '今日' : catalog.updated.slice(0, 10)) + ' ' + catalog.updated.slice(11, 16) + ' 已更新' }}
        <ChevronRight />
      </button>
    </section>
    <section ref="calendarDay" class="cal-day">
      <div class="cal-heading">
        <template v-if="list">
          <button class="cal-link" @click="list = false"><ChevronLeft />单日</button><span></span>
          <label class="cal-range"><select v-model.number="days" aria-label="未来天数">
            <option v-for="n in releaseRanges" :key="n" :value="n">未来 {{ n }} 天</option>
          </select><ChevronDown /></label>
        </template>
        <div v-else class="cal-date" aria-live="polite">
          <h2>{{ day === today ? '今天' : shortDay(day) }}</h2>
          <small>{{ day === today ? shortDay(day) + ' · ' : '' }}周{{ dayName(day) }}</small>
          <small v-if="current.length">{{ current.length }} 项日程</small>
        </div>
        <button v-if="narrow || !catalog?.updated" class="cal-info" :class="{ stale }" aria-label="查看排期更新" @click="modal = 'update'">
          <Clock v-if="stale" /><Info v-else />
        </button>
        <button v-if="supportsSync" class="cal-link cal-share" aria-label="同步到日历" title="同步到日历" @click="sync.open">
          <SyncIcon /><template v-if="!narrow">同步到日历</template>
        </button>
      </div>
      <LoadingStatus v-if="saving && !showing && !modal" label="正在保存提醒" />
      <div v-else-if="supportsSync && !showing && !modal && (problem || sync.error.value)" class="cal-error" role="alert">
        {{ problem || '个人提醒读取失败' }}<button class="cal-link" @click="sync.open">查看个人日历</button>
      </div>
      <CoverSwap v-if="featured" class="cal-features" :key="featured.id + ':' + featured.work.backdrop"
        :card="featured" wait-image v-slot="{ card, stalled, imageReady }">
        <button @click="open(card)">
          <Poster v-if="stalled && card.work.image" :src="card.work.image" />
          <Poster :src="card.work.backdrop" :fallback="card.work.image" wide priority @load="imageReady" @error="imageReady" />
          <span class="cal-copy">
            <span class="cal-label"><i class="cal-dot" :class="{ tv: card.work.type === 'TV' }"></i>{{ label(card) }}</span>
            <strong>{{ card.work.title }}</strong>
            <span class="cal-state">{{ card.ep.date >= today ? releaseLabel(card.ep.date, today, card.ep.name) : shortDay(card.ep.date) }}
              <CircleCheck v-if="card.state === 'have'" /><Bell v-else-if="card.sub" />
              {{ status(card) }}<ArrowUpRight />
            </span>
          </span>
        </button>
        <CalendarReminder v-if="card.ep.date > today" :event="card" hero :sync="controls"
          :exported="downloaded.has(card.id)" @more="remind" />
      </CoverSwap>
      <Notice v-if="!rows.length && !featured && (busy || failure)" :busy="busy" loading-label="正在读取日程"
        :error="failure" @retry="emit('retry')" />
      <div v-else-if="!rows.length && !featured" class="notice" role="status">
        {{ empty }}<button v-if="filtered" class="link" @click="resetFilters">重置筛选</button>
      </div>
      <template v-for="(group, index) in [rows, list ? future.slice(6) : later]" :key="index">
        <div v-if="index && !list && (group.length || (!busy && !failure))" class="cal-heading cal-later">
          <h2 v-if="group.length">接下来</h2><span></span>
          <button class="cal-link" @click="list = true; emit('select', today)">未来 {{ days }} 天<ChevronRight /></button>
        </div>
        <button v-if="index && list && group.length" class="cal-link inline-toggle" :aria-expanded="expanded" @click="expanded = !expanded">
          {{ expanded ? '收起' : '查看其余 ' + group.length + ' 项' }}<ChevronDown />
        </button>
        <InlineReveal :open="!index || !list || expanded">
          <div v-for="e in group" :key="e.id" class="cal-row">
            <button class="cal-item" @click="open(e)">
              <span v-if="list || index" class="cal-stamp"><b>{{ Number(e.ep.date.slice(5, 7)) }}/{{ Number(e.ep.date.slice(8)) }}</b>周{{ dayName(e.ep.date) }}</span>
              <Poster :src="e.work.image" :fallback="e.work.backdrop" />
              <span class="grow"><strong>{{ e.work.title }}</strong>
                <small class="cal-label"><i class="cal-dot" :class="{ tv: e.work.type === 'TV' }"></i>{{ label(e) }}</small>
              </span>
              <span v-if="status(e) && (!narrow || e.ep.date <= today)" class="cal-state">{{ status(e) }}</span>
            </button>
            <CalendarReminder v-if="e.ep.date > today" :event="e" :compact="narrow" :sync="controls"
              :exported="downloaded.has(e.id)" @more="remind" />
          </div>
        </InlineReveal>
      </template>
      <button v-if="failure && (featured || rows.length)" class="cal-link" :disabled="busy" @click="emit('retry')">
        <LoadingStatus v-if="busy" in-button label="正在读取日程" />
        <template v-else>{{ failed ? '日程刷新失败，重试' : '订阅刷新失败，重试' }}</template>
      </button>
    </section>
  </div>
  <ResourceModal v-if="modal === 'update'" title="排期更新" class="cal-fields" @close="modal = undefined">
    <p>上次保存　{{ catalog?.updated?.slice(0, 16).replace('T', ' ') || '尚未生成' }}</p>
    <p v-if="catalog?.nextUpdate">下次更新　{{ catalog.nextUpdate.replace('T', ' ') }}</p>
    <p v-if="stale" role="status">{{ catalog?.partial ? '部分排期未更新' : '排期尚未更新' }}</p>
    <button class="f-primary" @click="modal = undefined">知道了</button>
  </ResourceModal>
  <CalendarSync v-if="showing" :sync="sync" />
  <ResourceModal v-if="modal === 'reminder' && reminder" :title="supportsSync ? '提醒选项' : '提醒我'"
    :busy="saving" class="cal-fields" @close="modal = undefined">
    <strong>{{ reminder.work.title }}</strong>
    <p>{{ reminder.ep.date }} · {{ label(reminder) }}</p>
    <template v-if="supportsSync">
      <button v-if="reminder.work.type === 'TV'" class="f-primary" :disabled="!sync.data.value || saving"
        @click="toggleSeason(reminder)">{{ sync.hasSeason(reminder) ? '取消整季提醒' : '提醒我整季' }}</button>
      <button class="cal-link" :disabled="saving" @click="modal = undefined; sync.open()"><SyncIcon />同步到日历</button>
      <LoadingStatus v-if="saving" label="正在保存提醒" />
      <p v-else-if="problem" role="alert">{{ problem }}</p>
    </template>
    <p>单条导出包含前一天 18:00 的提醒，导入后不会随改档更新。</p>
    <button :class="supportsSync ? 'f-soft' : 'f-primary'" :disabled="saving" @click="download(reminder)">
      {{ supportsSync ? '导出单条 ICS' : '导出日历提醒' }}
    </button>
  </ResourceModal>
</template>
