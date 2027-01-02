<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { ChevronLeft, ChevronRight, ChevronDown } from '@lucide/vue'
import { calendarDays, dayName, moveDay, shortDay } from './following'
import { useReducedMotion } from './motion'
const props = defineProps<{ day: string; today: string; narrow: boolean; counts: Map<string, Set<string>> }>()
const emit = defineEmits<{ select: [day: string]; preview: [day?: string] }>()
const month = ref(!props.narrow)
watch(
  () => props.narrow,
  (narrow) => {
    month.value = !narrow
  },
)
const grid = ref<HTMLElement>()
const days = computed(() => calendarDays(props.day, month.value))
const reduced = useReducedMotion()
let animation: Animation | undefined
function stop() {
  animation?.cancel()
  animation = undefined
}
onBeforeUnmount(stop)
watch([month, reduced], async ([, reduce], [, wasReduced], cleanup) => {
  const element = grid.value
  if (!element || reduce || wasReduced) return stop()
  // On reversal, start where this grid is now, then measure the natural new height.
  const from = element.getBoundingClientRect().height
  stop()
  let superseded = false
  cleanup(() => { superseded = true })
  await nextTick()
  if (superseded || element !== grid.value || reduced.value) return
  const to = element.getBoundingClientRect().height
  if (Math.abs(to - from) < 1) return
  animation = element.animate([{ height: from + 'px' }, { height: to + 'px' }], {
    duration: 220,
    easing: 'ease-in-out',
  })
})
function choose(d: string) {
  emit('select', d)
  if (props.narrow) month.value = false
}
function keys(event: KeyboardEvent) {
  const by: Record<string, number> = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 }
  if (!by[event.key]) return
  event.preventDefault()
  emit(
    'select',
    moveDay((event.target as HTMLElement).closest('button')?.dataset.date || props.day, by[event.key]),
  )
  nextTick(() => grid.value?.querySelector<HTMLButtonElement>('[aria-pressed=true]')?.focus())
}
</script>
<template>
  <div class="f-line calhead">
    <button
      class="year inline-toggle"
      :aria-label="month ? '收起月历' : '展开月历'"
      :aria-expanded="month"
      @click="month = !month"
    >
      {{ day.slice(0, 4) }} 年 {{ Number(day.slice(5, 7)) }} 月<ChevronDown />
    </button>
    <span class="grow"></span>
    <button
      class="ico"
      :aria-label="month ? '上个月' : '上一周'"
      @click="emit('select', moveDay(day, month ? -1 : -7, month))"
    >
      <ChevronLeft />
    </button>
    <button class="now" @click="choose(today)">今天</button>
    <button
      class="ico"
      :aria-label="month ? '下个月' : '下一周'"
      @click="emit('select', moveDay(day, month ? 1 : 7, month))"
    >
      <ChevronRight />
    </button>
  </div>
  <div
    ref="grid"
    class="days"
    :class="{ month }"
    role="group"
    aria-label="日程日期"
    @keydown="keys"
    @keydown.esc.stop="month = false"
  >
    <template v-if="month"
      ><span class="dow" v-for="c in '一二三四五六日'" :key="c">{{ c }}</span></template
    >
    <button
      v-for="d in days"
      :key="d"
      :data-date="d"
      :tabindex="day === d ? 0 : -1"
      class="day"
      :class="{ today: d === today, other: d.slice(0, 7) !== day.slice(0, 7) }"
      :aria-pressed="d === day"
      :aria-label="
        shortDay(d) +
        ' 星期' +
        dayName(d) +
        '，' +
        ([counts.get(d)?.has('MOV') ? '电影' : '', counts.get(d)?.has('TV') ? '剧集' : '']
          .filter(Boolean)
          .join('、') || '暂无日程')
      "
      @pointerenter="emit('preview', d)"
      @pointerleave="emit('preview')"
      @click="choose(d)"
    >
      <span v-if="!month">{{ dayName(d) }}</span
      ><strong>{{ Number(d.slice(8)) }}</strong
      ><span class="f-dots"
        ><i v-if="counts.get(d)?.has('MOV')"></i><i v-if="counts.get(d)?.has('TV')" class="tv"></i
      ></span>
    </button>
  </div>
</template>
