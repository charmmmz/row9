<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ArrowDown, ArrowUp, ArrowRight, X, CircleAlert } from '@lucide/vue'
import { destination, speed, useQueue, type Job } from './queue'
import QueueRow from './QueueRow.vue'
import QueueRetry from './QueueRetry.vue'
import './queue.css'
const {
  open,
  running,
  overall,
  totals,
  query: { error, isPending },
  message,
} = useQueue()
const trigger = ref<HTMLButtonElement>()
const root = ref<HTMLElement>()
const router = useRouter()
const summary = computed(() => {
  if (error.value || !running.value.length) return
  return overall.value == null ? '队列总进度暂不可用' : `队列总进度 ${overall.value}%（按已知大小计算）`
})
const preview = computed(() => [...running.value].sort((a, b) => (b.down || 0) - (a.down || 0)).slice(0, 3))
function close() {
  open.value = false
  trigger.value?.focus()
}
function locate(t?: Job) {
  open.value = false
  router.push(destination(t))
}
function dismiss(e: KeyboardEvent) {
  if (open.value && e.key === 'Escape') {
    e.preventDefault()
    close()
  }
}
function outside(e: PointerEvent) {
  if (open.value && !(e.target as Element).closest('nav,.brand') && !root.value?.contains(e.target as Node))
    open.value = false
}
onMounted(() => {
  document.addEventListener('keydown', dismiss)
  document.addEventListener('pointerdown', outside)
})
onUnmounted(() => {
  document.removeEventListener('keydown', dismiss)
  document.removeEventListener('pointerdown', outside)
})
</script>
<template>
  <div ref="root" class="dq-anchor">
    <button
      ref="trigger"
      class="small"
      aria-label="下载浮窗"
      :title="summary"
      :aria-expanded="open"
      @click="open = !open"
    >
      <CircleAlert v-if="error" /><span
        v-else
        class="dq-ring"
        :style="{ '--done': (overall ?? 0) + '%' }"
        ><ArrowDown
      /></span>
    </button>
    <aside v-if="open" class="dq-pop" aria-label="下载浮窗">
      <div class="dq-line">
        <h2>下载中</h2>
        <button class="small" aria-label="收起浮窗" @click="close"><X /></button>
      </div>
      <QueueRetry v-if="error" />
      <small v-else-if="preview.length" class="dq-rates"
        ><span :title="summary">共享队列{{ overall == null ? '' : ' · ' + overall + '%' }}</span>
        <b><ArrowDown />{{ speed(totals.down) }}</b
        ><b><ArrowUp />{{ speed(totals.up) }}</b></small
      >
      <p v-if="message" role="status">{{ message }}</p>
      <QueueRow v-for="t of preview" :key="t.id" :item="t" @pick="locate(t)" />
      <p v-if="!error && !preview.length">
        <LoadingStatus v-if="isPending" label="正在读取下载队列" />
        <span v-else role="status">暂无下载任务</span>
      </p>
      <div class="dq-line dq-links">
        <small v-if="running.length > preview.length">{{ running.length }} 个任务</small>
        <button class="link" @click="locate()">打开下载管理<ArrowRight /></button>
      </div>
    </aside>
  </div>
</template>
