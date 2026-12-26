<script setup lang="ts">
import { computed } from 'vue'
import { ChevronDown } from '@lucide/vue'
import type { Film } from './api'
import { releaseDetailStatus, releasePhase, releaseTimeline, shortDay } from './following'
import InlineReveal from './InlineReveal.vue'

const props = defineProps<{
  schedule: NonNullable<Film['releaseSchedule']>
  phase: NonNullable<ReturnType<typeof releasePhase>>
  subscribed?: boolean
  paused?: boolean
}>()
const expanded = defineModel<boolean>({ default: false })
const timeline = computed(() => releaseTimeline(props.schedule.dates, props.schedule.region, props.schedule.today))
const status = computed(() => releaseDetailStatus(props.schedule.status, props.subscribed === undefined ? undefined : props.paused))
function date(day: string) {
  return (day.slice(0, 4) !== props.schedule.today.slice(0, 4) ? day.slice(0, 4) + ' 年 ' : '') + shortDay(day)
}
</script>

<template>
  <section class="release-dates" aria-label="发行日程">
    <button type="button" class="inline-toggle" :aria-expanded="expanded" @click="expanded = !expanded">
      {{ expanded ? '发行日程' : phase.name }}
      <span class="summary">
        <template v-if="!expanded">
          <time v-if="phase.day" :datetime="phase.day">{{ phase.day.slice(0, 4) }} 年 {{ shortDay(phase.day) }}</time>
          <span v-else>待定</span>
          <span v-if="phase.countdown" class="countdown">{{ phase.countdown }}</span>
        </template>
      </span>
      <ChevronDown />
    </button>
    <InlineReveal :open="expanded">
      <ol aria-live="polite">
        <li v-for="p in timeline.points" :class="{ upcoming: p.name === phase.name && phase.countdown }" :key="p.name" :aria-current="p.name === phase.name ? 'step' : undefined">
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
      <p v-if="status">{{ status }}</p>
    </InlineReveal>
  </section>
</template>

<style scoped>
.release-dates {
  container: releases / inline-size;
  border-bottom: 1px solid var(--line);
  color: var(--ink);
}
.inline-toggle, .summary, .release-dates p {
  display: flex;
  align-items: center;
  gap: 6px;
}
.inline-toggle {
  width: 100%;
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
.summary .countdown { color: var(--signal); font-size: 14px; }
.summary .countdown::before { content: '·'; margin-right: 6px; color: var(--quiet); }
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
li[aria-current="step"].upcoming { color: var(--signal); }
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
