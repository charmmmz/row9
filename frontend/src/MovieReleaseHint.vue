<script setup lang="ts">
import { useMovieReleases } from './filmDetail'
import { digitalReleaseHint } from './following'
import LoadingStatus from './LoadingStatus.vue'

const props = defineProps<{ mid: string }>()
const { data, error, isFetching } = useMovieReleases(props.mid)
</script>

<template>
  <span v-if="data" class="digital-hint">{{ digitalReleaseHint(data.dates, data.today) }}</span>
  <LoadingStatus v-else-if="isFetching" label="正在查询发行日" />
  <span v-else-if="error" class="digital-hint">发行日程暂不可用</span>
</template>

<style scoped>
.digital-hint { color: var(--quiet); font-size: 14px; font-variant-numeric: tabular-nums; }
</style>
