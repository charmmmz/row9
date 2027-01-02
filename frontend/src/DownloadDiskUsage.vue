<script setup lang="ts">
import { computed } from 'vue'
import StorageBar from './StorageBar.vue'
import { digits, formatBytes } from './fileSize'
import type { diskUsage } from './queueModel'

const props = defineProps<{ name: string; usage: NonNullable<ReturnType<typeof diskUsage>> }>()
const caption = computed(() => {
  const { percent, used, total } = props.usage
  return '已用 ' + digits(percent) + '% · ' + formatBytes(used, 'space') + ' / ' + formatBytes(total, 'space')
})
</script>

<template>
  <StorageBar class="dc-track" :used="usage.used" :total="usage.total"
    :aria-label="name + ' 已用空间'" :aria-valuetext="caption" />
  <small aria-hidden="true">{{ caption }}</small>
</template>

<style scoped>
.dc-track {
  --wash: var(--line);
  --signal: var(--ink);
  display: block;
  width: 100%;
  height: 5px;
  margin-top: 8px;
}
small {
  display: block;
  font-size: var(--text-meta);
  color: var(--sub);
  margin-top: 3px;
}
@media (max-width: 800px) {
  .dc-track { height: 4px }
}
</style>
