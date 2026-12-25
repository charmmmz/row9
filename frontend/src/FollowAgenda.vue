<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import {
  ArrowUpRight, Bell, CalendarCheck, CalendarPlus, ChevronDown, ChevronLeft, ChevronRight,
  CircleCheck, Clock, Info, SlidersHorizontal,
} from '@lucide/vue'
import CalendarMovieSearch from './CalendarMovieSearch.vue'
import { allowed, session, type Film } from './api'
import { calendarEvent } from './discoverModel'
import {
  calendarEvents, calendarFeature, dayName, shortDay, moveDay, code, releaseLabel, releaseStatus, releaseMarkets, releaseFormats, releaseRanges,
  type CalendarFeed, type CalendarType, type CalendarEvent, type Episode, type Sub,
} from './following'
import FollowCalendar from './FollowCalendar.vue'
import Poster from './Poster.vue'
import Notice from './Notice.vue'
import InlineReveal from './InlineReveal.vue'
import ResourceModal from './ResourceModal.vue'

const props = defineProps<{
  day: string
  today: string
  narrow: boolean
  scheduled: { work: Sub; ep: Episode }[]
  items: Sub[]
  catalog?: CalendarFeed
  loading: boolean
  failed: boolean
}>()
const kind = defineModel<CalendarType>('kind', { required: true })
const only = defineModel<boolean>('only', { required: true })
const emit = defineEmits<{ select: [day: string]; details: [film: Film]; retry: [] }>()
const route = useRoute()
const region = ref('US')
const movieQuery = ref('')
const format = ref('')
const days = ref(45)
const list = ref(false)
const expanded = ref(false)
const modal = ref<'filters' | 'update' | 'reminder'>()
const reminder = ref<CalendarEvent>()
const downloaded = ref(new Set<string>())
const canFilter = allowed('探索') && allowed('订阅管理')
watch(() => route.query.view, view => {
  if (view !== 'upcoming') {
    list.value = false
    return
  }
  const query = route.query
  if (typeof query.region === 'string' && Object.hasOwn(releaseMarkets, query.region)) region.value = query.region
  days.value = releaseRanges.includes(Number(query.days)) ? Number(query.days) : 45
  kind.value = 'MOV'
  list.value = true
  emit('select', props.today)
}, { immediate: true })
watch([kind, region, format, only, days, list], () => { expanded.value = false })
function setKind(value: CalendarType) {
  kind.value = value
  if (value !== 'MOV') format.value = ''
}
const filtered = computed(() => only.value || kind.value !== 'all' || region.value !== 'US')
function resetFilters() {
  setKind('all')
  only.value = false
  region.value = 'US'
}
function select(day: string) {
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
const rows = computed(() => list.value ? future.value.slice(0, 6) : current.value.filter(e => e !== featured.value))
const busy = computed(() => props.loading || !!props.catalog?.pending)
const stale = computed(() => props.catalog?.stale || props.catalog?.partial)
const empty = computed(() => {
  const c = props.catalog
  if (c?.partial && !c.updated) return '排期暂不可用，服务器将自动重试'
  if (!list.value && ((c?.start && props.day < c.start) || (c?.end && props.day > c.end))) return '当天超出已保存的公开排期范围'
  return only.value ? '暂无已订阅的日程' : '暂无符合条件的日程'
})
const label = ({ work, ep }: CalendarEvent) => work.type === 'MOV'
  ? [ep.name || '数字发行', releaseMarkets[ep.region || 'GLOBAL']].join(' · ')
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
  const digital = e.ep.digital_date
  const search = digital && e.sub && e.sub.state !== 'P' && digital > props.today
  const detail = e.status === 'unmatched' ? '已自动搜索 1 次，暂无匹配资源' : status(e)
  const dates = !tv && props.catalog?.releases?.[e.work.tmdbid]
  emit('details', {
    ...e.work,
    key: e.work.type + ':' + e.work.tmdbid,
    episode: tv ? code(e.work, e.ep.n) : undefined,
    spec_episode: tv ? e.ep.n : undefined,
    releaseSchedule: dates ? { dates, region: region.value, today: props.today,
      status: detail, subscribed: !!e.sub && e.sub.state !== 'P' } : undefined,
    calendarNote: dates ? undefined : [label(e), e.ep.date, detail,
      digital && (digital !== e.ep.date || e.ep.name !== '数字发行') && '全球最早数字发行 ' + digital,
      search && '届时自动搜索 1 次'].filter(Boolean).join(' · '),
  })
}
function remind(e: CalendarEvent) {
  reminder.value = e
  modal.value = 'reminder'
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
  <CalendarMovieSearch v-if="session.movieReleases && allowed('资源搜索')" v-model="movieQuery" @details="emit('details', $event)" />
  <div v-show="!movieQuery.trim()" class="calendar-tools">
    <div class="calendar-types" role="group" aria-label="日程类型">
      <button v-for="k in ['all', 'MOV', 'TV'] as const" :key="k" :aria-pressed="kind === k" @click="setKind(k)">
        <i v-if="k !== 'all'" class="cal-dot" :class="{ tv: k === 'TV' }"></i>
        {{ { all: '全部', MOV: '电影', TV: '剧集' }[k] }}
      </button>
    </div>
    <div class="cal-options">
      <button v-if="canFilter && narrow" class="cal-link" aria-label="只看已订阅" :aria-pressed="only" @click="only = !only"><Bell /></button>
      <button v-if="narrow && kind !== 'TV'" class="cal-link" aria-label="筛选日程" :aria-pressed="!!format" @click="modal = 'filters'">
        {{ releaseMarkets[region] }}<SlidersHorizontal />
      </button>
      <component :is="narrow ? ResourceModal : 'div'" v-if="!narrow || modal === 'filters'"
        :title="narrow ? '筛选日程' : undefined" class="cal-fields" @close="modal = undefined">
        <template v-if="kind !== 'TV'">
          <label><span v-if="narrow">电影发行地区</span>
            <select v-model="region" aria-label="电影发行地区">
              <option v-for="(value, key) in releaseMarkets" :key="key" :value="key">{{ value }}</option>
            </select><ChevronDown />
          </label>
          <label><span v-if="narrow">发行类型</span>
            <select v-model="format" aria-label="电影发行类型" @change="kind = format ? 'MOV' : 'all'">
              <option value="">全部发行</option>
              <option v-for="value in releaseFormats" :key="value">{{ value }}</option>
            </select><ChevronDown />
          </label>
        </template>
        <button v-if="canFilter" class="cal-link" :aria-pressed="only" @click="only = !only"><Bell />只看已订阅</button>
        <template v-if="narrow">
          <p>地区仅筛选电影。已订阅电影仍按全球最早数字发行日自动搜索。</p>
          <button class="f-primary" @click="modal = undefined">完成</button>
        </template>
      </component>
    </div>
  </div>
  <div v-show="!movieQuery.trim()" class="release-agenda">
    <section class="cal-picker">
      <FollowCalendar :day="day" :today="today" :narrow="narrow" :counts="marks" @select="select" />
      <button v-if="!narrow && catalog?.updated" class="cal-sync" :class="{ stale }" @click="modal = 'update'">
        <Clock v-if="stale" /><CircleCheck v-else />
        {{ stale ? '使用上次保存的排期' : (catalog.updated.startsWith(today) ? '今日' : catalog.updated.slice(0, 10)) + ' ' + catalog.updated.slice(11, 16) + ' 已更新' }}
        <ChevronRight />
      </button>
    </section>
    <section class="cal-day" aria-live="polite">
      <div class="cal-heading">
        <template v-if="list">
          <button class="cal-link" @click="list = false"><ChevronLeft />单日</button><span></span>
          <label class="cal-range"><select v-model.number="days" aria-label="未来天数">
            <option v-for="n in releaseRanges" :key="n" :value="n">未来 {{ n }} 天</option>
          </select><ChevronDown /></label>
        </template>
        <template v-else>
          <h2>{{ day === today ? '今天' : shortDay(day) }}</h2>
          <small>{{ day === today ? shortDay(day) + ' · ' : '' }}周{{ dayName(day) }}</small>
          <span></span><small v-if="current.length">{{ current.length }} 项日程</small>
        </template>
        <button class="cal-info" :class="{ stale }" aria-label="查看排期更新" @click="modal = 'update'">
          <Clock v-if="stale" /><Info v-else />
        </button>
      </div>
      <div v-if="featured" class="cal-features">
        <button @click="open(featured)">
          <Poster :src="featured.work.backdrop" :fallback="featured.work.image" />
          <span class="cal-copy">
            <span class="cal-label"><i class="cal-dot" :class="{ tv: featured.work.type === 'TV' }"></i>{{ label(featured) }}</span>
            <strong>{{ featured.work.title }}</strong>
            <span class="cal-state">{{ featured.ep.date >= today ? releaseLabel(featured.ep.date, today, featured.ep.name) : shortDay(featured.ep.date) }}
              <CircleCheck v-if="featured.state === 'have'" /><Bell v-else-if="featured.sub" />
              {{ status(featured) }}<ArrowUpRight />
            </span>
          </span>
        </button>
        <button v-if="featured.ep.date > today" class="hero-reminder" :aria-label="'提醒我 · ' + featured.work.title" @click="remind(featured)">
          <CalendarCheck v-if="downloaded.has(featured.id)" /><CalendarPlus v-else />
        </button>
      </div>
      <Notice v-if="!rows.length && !featured && (busy || failed)" :busy="busy" loading-label="正在读取日程"
        empty="读取日程失败" @retry="emit('retry')" />
      <div v-else-if="!rows.length && !featured" class="notice" role="status">
        {{ empty }}<button v-if="filtered" class="link" @click="resetFilters">重置筛选</button>
      </div>
      <button v-else-if="failed" class="cal-link" @click="emit('retry')">日程刷新失败，重试</button>
      <template v-for="(group, index) in [rows, list ? future.slice(6) : later]" :key="index">
        <div v-if="index && !list" class="cal-heading cal-later">
          <h2>接下来</h2><span></span>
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
            <button v-if="e.ep.date > today" class="cal-link" :aria-label="'提醒我 · ' + e.work.title" @click="remind(e)">
              <CalendarCheck v-if="downloaded.has(e.id)" /><CalendarPlus v-else />
              <template v-if="!narrow">{{ downloaded.has(e.id) ? '已导出' : '提醒我' }}</template>
            </button>
          </div>
        </InlineReveal>
      </template>
    </section>
  </div>
  <ResourceModal v-if="modal === 'update'" title="排期更新" class="cal-fields" @close="modal = undefined">
    <p>上次保存　{{ catalog?.updated?.slice(0, 16).replace('T', ' ') || '尚未生成' }}</p>
    <p v-if="catalog?.nextUpdate">下次更新　{{ catalog.nextUpdate.replace('T', ' ') }}</p>
    <p>每天凌晨 3 点按服务器时间更新，失败时保留上次排期。</p>
    <p v-if="catalog?.partial" role="status">部分排期未能更新。</p>
    <p v-if="canFilter">地区筛选不影响全球最早数字发行日的订阅搜索。</p>
    <button class="f-primary" @click="modal = undefined">知道了</button>
  </ResourceModal>
  <ResourceModal v-if="modal === 'reminder' && reminder" title="提醒我" class="cal-fields" @close="modal = undefined">
    <strong>{{ reminder.work.title }}</strong>
    <p>{{ reminder.ep.date }} · {{ label(reminder) }}</p>
    <p>导入系统日历后，将于前一天 18:00 提醒。不会添加订阅。</p>
    <button class="f-primary" @click="download(reminder)">导出日历提醒</button>
  </ResourceModal>
</template>
