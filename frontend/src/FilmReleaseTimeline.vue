<script setup lang="ts">
import { computed, ref } from 'vue'
import { Bell, ChevronDown, Globe } from '@lucide/vue'
import type { Film } from './api'
import { releaseMarkets, releasePhase, releaseTimeline, shortDay } from './following'
import InlineReveal from './InlineReveal.vue'

const props = defineProps<{
  schedule: NonNullable<Film['releaseSchedule']>
  phase?: ReturnType<typeof releasePhase>
  subscribed?: boolean
  paused?: boolean
}>()
const selectedRegion = ref<string>()
const expanded = ref(false)
const open = computed(() => !props.phase || expanded.value)
const region = computed(() => selectedRegion.value ?? props.schedule.region)
const summary = computed(() => selectedRegion.value || !props.phase
  ? releasePhase(props.schedule.dates, region.value, props.schedule.today) : props.phase)
function toggle() {
  // Browsing a finished market must not strand the user without a way back.
  if (expanded.value && !summary.value) selectedRegion.value = undefined
  expanded.value = !expanded.value
}
const markets = computed(() => {
  const names = new Intl.DisplayNames('zh-CN', { type: 'region' })
  const extra = Object.keys(props.schedule.dates)
    .filter(key => /^[A-Z]{2}$/.test(key) && !(key in releaseMarkets)).sort()
  return { ...releaseMarkets, ...Object.fromEntries(extra.map(key => [key, names.of(key) || key])) }
})
const timeline = computed(() => releaseTimeline(props.schedule.dates, region.value, props.schedule.today))
const search = computed(() => props.phase && (props.subscribed ?? props.schedule.subscribed) && !props.paused &&
  !!timeline.value.digital && timeline.value.digital > props.schedule.today)
const status = computed(() => {
  if (!props.phase) return ''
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
    <div class="release-header">
      <h4 v-if="!phase">发行日程</h4>
      <button v-else type="button" class="inline-toggle" :aria-expanded="expanded" @click="toggle">
        {{ expanded ? '发行日程' : summary?.name }}<ChevronDown />
        <span v-if="!expanded && summary" class="summary">
          <span v-if="region !== 'GLOBAL'" class="market">{{ markets[region] || region }}</span>
          <time v-if="summary.day" :datetime="summary.day">{{ date(summary.day) }}</time>
          <span v-else>待定</span>
          <span v-if="summary.countdown" class="countdown">{{ summary.countdown }}</span>
        </span>
      </button>
      <label v-if="open">{{ markets[region] || region }}<ChevronDown />
        <select :value="region" aria-label="电影发行地区"
          @change="selectedRegion = ($event.target as HTMLSelectElement).value">
          <option v-for="(name, key) in markets" :key="key" :value="key">{{ name }}</option>
        </select>
      </label>
    </div>
    <InlineReveal :open="open">
      <ol aria-live="polite">
        <li v-for="p in timeline.points" :key="p.name" :aria-current="p.name === summary?.name ? 'step' : undefined">
          <div class="caption">
            <span>{{ p.name }}</span>
            <span v-if="p.year || p.countdown"> · {{ p.year || p.countdown }}</span>
          </div>
          <time v-if="p.day" :datetime="p.day" :aria-label="date(p.day)">
            <span>{{ Number(p.day.slice(5, 7)) }}</span>月<span>{{ Number(p.day.slice(8)) }}</span>日
          </time>
          <span v-else>待定</span>
        </li>
      </ol>
      <p v-if="timeline.global || search || status">
        <Bell v-if="search" /><Globe v-else-if="timeline.global" />
        {{ [status, timeline.global && '全球最早数字发行 ' + date(timeline.global),
          search && (timeline.global ? '当天' : '数字发行当天') + '自动搜索 1 次'].filter(Boolean).join(' · ') }}
      </p>
    </InlineReveal>
  </section>
</template>

<style scoped>
.release-dates {
  container: releases / inline-size;
  border-bottom: 1px solid var(--line);
  color: var(--ink);
}
.release-header, .inline-toggle, .summary, label, .release-dates p {
  display: flex;
  align-items: center;
  gap: 6px;
}
.release-header { min-height: 52px; }
h4 { margin: 0 auto 0 0; font-size: 15px; font-weight: 550; }
.inline-toggle {
  flex: 1;
  min-width: 0;
  min-height: 52px;
  justify-content: flex-start;
  padding: 0;
  color: var(--ink);
  font-size: 15px;
  font-weight: 550;
  white-space: nowrap;
}
.release-dates svg { width: 15px; height: 15px; flex: none; color: var(--quiet); }
.summary {
  margin-left: auto;
  min-width: 0;
  font-weight: 450;
  font-variant-numeric: tabular-nums;
}
.market { overflow: hidden; text-overflow: ellipsis; color: var(--quiet); font-size: 13px; }
.summary .countdown { color: var(--signal); font-size: 14px; }
.summary .countdown::before { content: '·'; margin-right: 6px; color: var(--quiet); }
label {
  position: relative;
  min-height: 44px;
  min-width: 44px;
  max-width: 60%;
  justify-content: flex-end;
  font-size: 13px;
  color: var(--quiet);
}
label:focus-within { outline: 2px solid var(--signal); }
select { position: absolute; inset: 0; opacity: 0; width: 100%; height: 100%; cursor: pointer; }
ol {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 6px;
  margin: 0;
  padding: 5px 0 20px;
  list-style: none;
}
li {
  display: grid;
  grid-template-rows: subgrid;
  grid-row: span 2;
  font-size: 14px;
  color: var(--quiet);
}
li:nth-child(2) { text-align: center; }
li:last-child { text-align: right; }
.caption { font-size: clamp(12px, 3.3cqi, 13px); line-height: 1.5; }
.caption span, li time { white-space: nowrap; }
li time { line-height: 1.2; }
li time span {
  margin-right: 3px;
  font: 500 clamp(21px, 5.8cqi, 29px)/1.1 var(--latin);
  letter-spacing: -.035em;
}
li time span + span { margin-left: 5px; }
li[aria-current="step"] { color: var(--ink); }
li[aria-current="step"] .caption, li[aria-current="step"] time span { font-weight: 600; }
.release-dates p {
  justify-content: center;
  margin: 0;
  padding: 0 0 15px;
  color: var(--quiet);
  font-size: 13px;
}
@container releases (max-width: 340px) {
  .inline-toggle, .summary { gap: 4px; }
  .summary, .summary .countdown { font-size: 13px; }
  .summary time { word-spacing: -2px; }
  .summary .countdown::before { margin-right: 4px; }
  .caption { font-size: 11.5px; }
  li time { font-size: 12px; }
  li time span { font-size: 20px; margin-right: 2px; }
  li time span + span { margin-left: 3px; }
}
</style>
