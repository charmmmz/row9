<script setup lang="ts">
import { region } from './tmdbPreferences'
import type { ReleaseDates } from './api'
import { digitalReleaseHint } from './following'

defineProps<{ data?: { dates: ReleaseDates; today: string } }>()
</script>

<template>
  <span class="digital-hint" :class="{ upcoming: data && data.dates[region]?.['数字发行'] >= data.today }">
    {{ data ? digitalReleaseHint(data.dates, data.today, region) : '' }}
  </span>
</template>

<style scoped>
.digital-hint {
  display: block;
  min-height: 1lh;
  color: var(--quiet);
  font-size: 14px;
  font-variant-numeric: tabular-nums;
  text-wrap: balance;
  word-break: keep-all;
}
.digital-hint.upcoming { color: var(--ink); font-weight: 500; }
</style>
