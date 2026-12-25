<script setup lang="ts">
import { ChevronRight } from '@lucide/vue'
import type { Section } from './api'

defineProps<{ section: Section }>()
</script>

<template>
  <RouterLink
    class="section-link"
    :to="{ path: '/discover', query: { list: section.id } }"
    :aria-label="section.title + (section.id === 'top_picks' ? '，查看全部 ' + section.items.length + ' 部电影' : '，查看完整片单')"
  >
    {{ section.title }}<ChevronRight aria-hidden="true" />
    <slot />
  </RouterLink>
</template>

<style scoped>
.section-link {
  position: relative;
  gap: 4px;
  white-space: nowrap;
  vertical-align: middle;
}
.section-link::after {
  content: '';
  position: absolute;
  inset: -6px 0;
}
@media (hover: hover) {
  .section-link:hover { color: var(--coral, var(--signal)) }
}
</style>
