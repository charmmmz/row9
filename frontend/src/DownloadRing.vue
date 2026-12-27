<script setup lang="ts">
import { Clock3, Pause, ArrowDownToLine } from '@lucide/vue'
import { progress, type Download } from './api'
import { taskLabel } from './filmStatus'

defineProps<{ task: Download }>()
</script>

<template>
  <span class="task-icon" :title="taskLabel(task)">
    <Pause v-if="task.state === 'Stoped'" role="img" :aria-label="taskLabel(task)" />
    <Clock3 v-else-if="task.state === 'Queued'" role="img" :aria-label="taskLabel(task)" />
    <ArrowDownToLine v-else-if="task.noprogress" role="img" :aria-label="taskLabel(task)" />
    <span
      v-else
      class="ring"
      role="progressbar"
      aria-label="下载进度"
      :aria-valuenow="progress(task.progress)"
      :style="{ '--done': progress(task.progress) + '%' }"
    ></span>
  </span>
</template>

<style scoped>
.task-icon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  flex: none;
  color: var(--quiet);
}
.task-icon svg,
.ring {
  width: var(--ring-size, 15px);
  height: var(--ring-size, 15px);
}
.ring {
  border-radius: 50%;
  transition: --done var(--switch-motion);
  color: var(--ring-color, light-dark(#2c669b, #99c4f1));
  background: conic-gradient(currentColor var(--done), color-mix(in srgb, currentColor 23%, transparent) 0);
  -webkit-mask: radial-gradient(closest-side, transparent 62%, #000 69%);
  mask: radial-gradient(closest-side, transparent 62%, #000 69%);
}
</style>
