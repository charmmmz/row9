<script setup lang="ts">
import { computed, ref } from 'vue'
import { Bell, ChevronDown, Globe } from '@lucide/vue'
import type { Film } from './api'
import { releaseMarkets, releaseTimeline, shortDay } from './following'
import InlineReveal from './InlineReveal.vue'

const props = defineProps<{
  schedule: NonNullable<Film['releaseSchedule']>
  subscribed?: boolean
  paused?: boolean
}>()
const region = ref(props.schedule.region)
const expanded = ref(true)
const timeline = computed(() => releaseTimeline(props.schedule.dates, region.value, props.schedule.today))
const summary = computed(() => timeline.value.points[1])
const search = computed(() => (props.subscribed ?? props.schedule.subscribed) && !props.paused &&
  !!timeline.value.digital && timeline.value.digital > props.schedule.today)
const status = computed(() => {
  const text = props.schedule.status
  if (text && !['已订阅', '订阅已暂停'].includes(text)) return text
  if (props.paused) return '订阅已暂停'
  return props.subscribed === undefined ? text : props.subscribed ? '已订阅' : ''
})
function date(day: string) {
  return (day.slice(0, 4) !== props.schedule.today.slice(0, 4) ? day.slice(0, 4) + ' 年 ' : '') + shortDay(day)
}
</script>

<template>
  <section class="release-dates" aria-label="发行日程">
    <div class="fd-section-head">
      <h3 class="fd-heading">
        <button type="button" class="inline-toggle" :aria-expanded="expanded" @click="expanded = !expanded">
          发行日程<ChevronDown />
        </button>
      </h3>
      <label><Globe />{{ releaseMarkets[region] }}<ChevronDown />
        <select v-model="region" aria-label="电影发行地区">
          <option v-for="(name, key) in releaseMarkets" :key="key" :value="key">{{ name }}</option>
        </select>
      </label>
    </div>
    <div aria-live="polite">
      <InlineReveal :open="expanded">
        <ol>
          <li v-for="p in timeline.points" :key="p.name" :class="{ active: p.active, past: p.past, unknown: !p.day }">
            <span>{{ p.name }}</span><i aria-hidden="true"></i>
            <template v-if="p.day">
              <time :datetime="p.day">{{ shortDay(p.day) }}</time>
              <small>{{ p.day.slice(0, 4) === schedule.today.slice(0, 4) ? p.status : p.day.slice(0, 4) + ' 年' }}</small>
            </template>
            <span v-else>待定</span>
          </li>
        </ol>
        <p v-if="timeline.global || search || status">
          <Bell v-if="search" /><Globe v-else-if="timeline.global" />
          {{ [status, timeline.global && '全球最早数字发行 ' + date(timeline.global),
            search && (timeline.global ? '当天' : '数字发行当天') + '自动搜索 1 次'].filter(Boolean).join(' · ') }}
        </p>
      </InlineReveal>
      <div v-if="!expanded" class="compact">
        <span>{{ summary.day ? date(summary.day) + ' · 数字发行' : '数字发行日期待定' }}</span>
        <b v-if="!summary.day && timeline.global">全球最早 {{ date(timeline.global) }}</b>
        <b v-else>{{ summary.status }}</b>
      </div>
    </div>
  </section>
</template>

<style scoped>
.release-dates { padding-bottom: 15px; border-bottom: 1px solid var(--line); }
.release-dates .fd-section-head { margin: 10px 0 6px; }
.release-dates .fd-heading button { font: inherit; color: var(--ink); min-height: 44px; }
.release-dates label, .release-dates p, .compact { display: flex; align-items: center; gap: 6px; }
label { position: relative; min-height: 44px; font-size: 13px; color: var(--quiet); }
label:focus-within { outline: 2px solid var(--signal); }
select { position: absolute; inset: 0; opacity: 0; width: 100%; cursor: pointer; }
ol { display: grid; grid-template-columns: repeat(3, 1fr); list-style: none; margin: 0; padding: 5px 0; }
li { display: flex; flex-direction: column; align-items: center; color: var(--quiet); font-size: 14px; gap: 3px; }
li i { position: relative; width: 100%; height: 26px; display: grid; place-items: center; }
li:not(:last-child) i::before { content: ''; position: absolute; left: 50%; width: 100%; border-top: 1px solid var(--line); }
li.unknown i::before, li:has(+ .unknown) i::before { border-top-style: dashed; }
li i::after {
  content: ''; position: relative; width: 9px; height: 9px; border: 1.5px solid var(--quiet);
  border-radius: 50%; background: var(--paper); box-shadow: 0 0 0 3px var(--paper);
}
li.past i::after { background: var(--quiet); }
li.active i::after { background: var(--signal); border: 0; box-shadow: 0 0 0 3px var(--paper), 0 0 0 4.5px var(--signal); }
time { color: var(--ink); font-weight: 620; font-size: clamp(14px, 4.25cqi, 18px); font-variant-numeric: tabular-nums; }
li.active, li.active time, .compact b { color: var(--signal); font-weight: 620; }
li small { font-size: 12px; }
.release-dates p { justify-content: center; font-size: 13px; color: var(--quiet); margin: 9px 0 0; }
.release-dates svg { width: 15px; height: 15px; flex-shrink: 0; }
.compact { justify-content: space-between; flex-wrap: wrap; }
</style>
