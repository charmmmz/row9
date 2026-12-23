<script setup lang="ts">
import { computed } from 'vue'
import { useQuery, useQueries } from '@tanstack/vue-query'
import { ChevronRight } from '@lucide/vue'
import { request, type Film } from './api'
import { key, code, shortDay, moveDay, type Board, type Air } from './following'
import Poster from './Poster.vue'

const props = defineProps<{ days: number }>()
const emit = defineEmits<{ details: [film: Film] }>()
const { data: board, error } = useQuery({
  queryKey: ['following', 'board'],
  queryFn: ({ signal }) => request<Board>('following/board', signal),
  staleTime: 60000,
})
// Reuse the same cached season data as 追更. Keep this preview limited to the last three active series.
const recent = computed(() => {
  const unique = new Map(
    (board.value?.items || [])
      .filter((s) => s.type === 'TV' && s.state !== 'P' && s.season > 0 && /^\d+$/.test(s.tmdbid))
      .map((s) => [key(s), s]),
  )
  return Array.from(unique.values()).slice(0, 3)
})
const seasons = useQueries({
  queries: computed(() =>
    recent.value.map((work) => ({
      queryKey: ['schedule', key(work)],
      queryFn: ({ signal }: { signal: AbortSignal }) =>
        request<{ episodes: Air[] }>('following/schedule/TV/' + work.tmdbid + '/' + work.season, signal),
      staleTime: 600000,
    })),
  ),
})
const rows = computed(() => {
  const today = board.value?.today
  if (!today) return []
  const end = moveDay(today, props.days)
  return recent.value
    .flatMap((work, index) => {
      const next = seasons.value[index]?.data?.episodes.find(
        (ep) => ep.date >= today && ep.date <= end && ep.n >= (work.start || 1),
      )
      return next ? [{ work, date: next.date, episode: code(work, next.n), name: next.name }] : []
    })
    .sort((a, b) => a.date.localeCompare(b.date))
})
const failed = computed(() => error.value || seasons.value.some((s) => s.error))
</script>
<template>
  <section v-if="rows.length || failed" class="next-episodes">
    <div class="block-title">
      <h2>下一集</h2>
      <RouterLink class="link" to="/following">查看日历 <ChevronRight /></RouterLink>
    </div>
    <small>最近订阅的剧集 · TMDB 播出日程</small>
    <button
      v-for="row of rows"
      :key="key(row.work)"
      @click="emit('details', { ...row.work, episode: row.episode })"
    >
      <Poster :src="row.work.image" />
      <span
        >{{ row.work.title }}<small>{{ [row.episode, row.name].filter(Boolean).join(' · ') }}</small></span
      >
      <time :datetime="row.date">{{ shortDay(row.date) }}</time>
      <ChevronRight />
    </button>
    <p v-if="failed" role="status">部分剧集日程暂不可用</p>
  </section>
</template>
<style scoped>
.next-episodes {
  margin: 38px 0 0;
}
.next-episodes .block-title {
  margin: 0;
}
.next-episodes h2 {
  font-size: 25px;
}
.next-episodes button {
  display: flex;
  width: 100%;
  text-align: left;
  border-bottom: 1px solid var(--line);
  gap: 14px;
  padding: 13px 0;
}
.next-episodes :is(img, .placeholder) {
  width: 44px;
  height: 66px;
  flex: none;
  border-radius: 6px;
}
.next-episodes button span:not(.placeholder) {
  flex: 1;
  overflow-wrap: anywhere;
}
.next-episodes small {
  display: block;
}
.next-episodes p,
.next-episodes time {
  font-size: 13px;
  color: var(--quiet);
}
.next-episodes button:hover {
  color: var(--signal);
}
</style>
