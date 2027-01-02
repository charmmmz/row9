<script setup lang="ts">
import { computed, ref } from 'vue'
import { ChevronDown } from '@lucide/vue'
import InlineReveal from './InlineReveal.vue'
import { type Activity, timelineSteps } from './activity'
import { type Download, progress } from './api'
import DownloadRing from './DownloadRing.vue'

const props = defineProps<{ events: Activity['events']; live?: Download; preview?: boolean }>()
const steps = computed(() => timelineSteps(props.events, props.live))
const expanded = ref(false)
// Format the whole sequence first so the split never restarts a day or a live download.
const parts = computed(() => props.preview && steps.value.length > 3
  ? [steps.value.slice(0, 2), steps.value.slice(2)]
  : [steps.value])
</script>

<template>
  <template v-for="(part, group) in parts" :key="group">
    <button v-if="group" type="button" class="inline-toggle earlier" :aria-expanded="expanded"
      @click="expanded = !expanded">
      {{ expanded ? '收起' : '更早的 ' + part.length + ' 条记录' }}<ChevronDown aria-hidden="true" />
    </button>
    <InlineReveal :open="!group || expanded">
      <ol class="event-track" :aria-label="group ? '更早的任务记录' : '任务时间轴'" :start="group ? 3 : 1">
        <li v-for="(step, i) in part" :key="part.length - i" :aria-current="!group && i === 0 ? 'step' : undefined">
          <span class="event-node" :class="!group && i === 0 ? step.tone : ''">
            <DownloadRing v-if="step.running" :task="step.running" />
            <component v-else :is="step.icon" aria-hidden="true" />
          </span>
          <span class="event-copy">
            <strong>{{ step.title }}</strong>
            <small v-if="step.detail || step.running">
              {{ step.detail
              }}<span v-if="step.running" class="live-value"
                >{{ step.detail ? ' · ' : '' }}{{ progress(step.running.progress) }}%</span
              >
            </small>
          </span>
          <time :datetime="step.date.toISOString()" :title="step.date.toLocaleString('zh-CN')">
            <span v-if="step.dateLabel">{{ step.dateLabel }}</span
            >{{ step.time }}
          </time>
        </li>
      </ol>
    </InlineReveal>
  </template>
</template>

<style scoped>
.earlier {
  min-height: 44px;
  gap: 7px;
  color: var(--quiet);
  font-size: var(--text-meta);
}
.earlier:hover { color: var(--signal) }
.earlier svg { width: 15px; height: 15px }
.event-track {
  margin: 4px 0 0;
  padding: 0;
  list-style: none;
  --ring-size: 18px;
  container-type: inline-size;
}
.event-track li {
  display: grid;
  grid-template-columns: 22px minmax(0, 1fr) auto;
  gap: 12px;
  align-items: start;
  position: relative;
  padding: 9px 0 14px;
  line-height: 22px;
  min-height: 52px;
  color: var(--muted, color-mix(in srgb, var(--ink) 78%, var(--paper)));
  font-size: var(--text-body);
  font-variant-numeric: tabular-nums;
}
.event-track li:not(:last-child)::before {
  content: '';
  position: absolute;
  left: 10.5px;
  top: 34px;
  bottom: -6px;
  border-left: 1px solid var(--line);
}
.event-track li[aria-current='step'] {
  color: var(--ink);
}
.event-node {
  display: grid;
  place-items: center;
  height: 22px;
  color: var(--quiet);
}
.event-node svg {
  width: 17px;
  height: 17px;
}
.live-value { color: var(--ink); }
.event-node.issue {
  color: var(--danger);
}
.event-copy {
  overflow-wrap: anywhere;
}
.event-copy strong {
  font-weight: 500;
}
li[aria-current='step'] strong {
  font-weight: 600;
}
.event-copy small,
.event-track time {
  font-size: var(--text-meta);
  color: var(--quiet);
}
.event-copy small {
  display: block;
  margin-top: 2px;
  line-height: 18px;
}
.event-track time {
  text-align: right;
  white-space: nowrap;
}
time span {
  margin-right: 8px;
}
@container (max-width: 425px) {
  .event-track li {
    gap: 9px;
  }
  time span {
    display: block;
    margin: 0;
  }
}
</style>
