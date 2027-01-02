<script setup lang="ts">
import { computed } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { ArrowUpRight } from '@lucide/vue'
import { request } from './api'
import type { Activity } from './activity'
import { destination, type Snapshot, useQueue } from './queue'

const props = defineProps<{ item: Activity }>()
const { client, query } = useQueue()
// Reuse the shared snapshot, unless this activity belongs to another downloader.
const name = computed(() => props.item.client || '')
const other = computed(() => name.value !== (query.data.value?.client || client.value))
const remote = useQuery({
  queryKey: computed(() => ['manager', name.value] as const),
  enabled: computed(() => !!name.value && !query.isPending.value && other.value),
  queryFn: ({ signal, queryKey }) =>
    request<Snapshot>('downloads/manager?client=' + encodeURIComponent(queryKey[1]), signal),
  refetchInterval: 12000,
  staleTime: 0,
})
const source = computed(() => (other.value ? remote : query))
const job = computed(() =>
  source.value.data.value?.items.find((t) => t.activity === props.item.id && t.client === name.value),
)
</script>

<template>
  <div v-if="source.error.value || job" class="queue-return">
    <button v-if="source.error.value" class="link" @click="source.refetch()">重新核对下载任务</button>
    <RouterLink v-else-if="job" class="link" :to="destination(job)">
      查看下载 <ArrowUpRight />
    </RouterLink>
  </div>
</template>

<style scoped>
.queue-return {
  display: flex;
  color: var(--quiet);
  font-size: 13px;
  margin-left: auto;
}
.queue-return .link:is(:hover, :focus-visible) {
  color: var(--signal);
}
</style>
