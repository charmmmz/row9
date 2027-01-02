<script setup lang="ts">
import { Info, Star } from '@lucide/vue'
import type { Candidate } from './resourceScore'
defineProps<{ item: Candidate; best?: number }>()
</script>

<template>
  <button
    class="grade"
    :aria-label="
      item.title + ' 推荐分 ' + item.grade +
      (item.issues.length ? '，播放方式待确认' : best === item.id ? '，推荐' : '') + '，查看依据'
    "
  >
    <Info v-if="item.issues.length" /><Star v-else-if="best === item.id" fill="currentColor" />{{
      item.grade
    }}
  </button>
</template>
<style scoped>
.grade {
  min-height: 44px;
  min-width: 44px;
  padding-inline: 4px;
  font-weight: 600;
  font-size: var(--text-title);
  white-space: nowrap;
  gap: 5px;
  font-variant-numeric: tabular-nums;
}
.grade svg {
  width: 15px;
  height: 15px;
  color: var(--signal);
}
.grade:hover {
  text-decoration: underline;
  text-underline-offset: .22em;
}
</style>
