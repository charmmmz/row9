<script setup lang="ts">
import { computed } from 'vue'
import { CalendarCheck, CalendarPlus, Ellipsis } from '@lucide/vue'
import type { CalendarEvent } from './following'
import type { useCalendarSync } from './useCalendarSync'

const props = defineProps<{
  event: CalendarEvent
  hero?: boolean
  compact?: boolean
  sync?: ReturnType<typeof useCalendarSync>
  exported: boolean
}>()
const emit = defineEmits<{ more: [event: CalendarEvent] }>()
const checked = computed(() => props.sync ? props.sync.has(props.event) : props.exported)
const action = computed(() => !checked.value ? '提醒我' : props.sync ? '取消提醒' : '已导出')
</script>

<template>
  <button :class="hero ? 'hero-reminder' : 'cal-link'" :aria-label="action + ' · ' + event.work.title"
    :aria-pressed="sync ? checked : undefined" :disabled="sync && (!sync.data.value || sync.busy.value)"
    :title="action" @click="sync ? sync.toggle(event) : emit('more', event)">
    <CalendarCheck v-if="checked" /><CalendarPlus v-else />
    <template v-if="!compact && !hero">{{ checked && sync ? '已设提醒' : action }}</template>
  </button>
  <button v-if="sync" :class="hero ? 'hero-reminder cal-more' : 'cal-link cal-more'"
    :aria-label="'更多提醒选项 · ' + event.work.title" title="更多提醒选项" @click="emit('more', event)">
    <Ellipsis />
  </button>
</template>
