<script setup lang="ts">
import { region } from './tmdbPreferences'
import { useMovieReleases } from './filmDetail'
import { digitalReleaseHint } from './following'
import LoadingStatus from './LoadingStatus.vue'

const props = defineProps<{ mid: string }>()
const { data, error, isFetching } = useMovieReleases(props.mid)
</script>

<template>
  <span v-if="data" class="digital-hint" :class="{ upcoming: data.dates[region]?.['数字发行'] >= data.today }">
    {{ digitalReleaseHint(data.dates, data.today, region) }}
  </span>
  <LoadingStatus v-else-if="isFetching" label="正在查询发行日" />
  <span v-else-if="error" class="digital-hint">发行日程暂不可用</span>
</template>

<style scoped>
.digital-hint {
  display: block;
  color: var(--quiet);
  font-size: 14px;
  font-variant-numeric: tabular-nums;
  text-wrap: balance;
  word-break: keep-all;
}
.digital-hint.upcoming { color: var(--ink); font-weight: 500; }
</style>
