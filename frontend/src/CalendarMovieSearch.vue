<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useInfiniteQuery, useQueries } from '@tanstack/vue-query'
import { ChevronRight, Search, X } from '@lucide/vue'
import { request, type Film } from './api'
import LoadingStatus from './LoadingStatus.vue'
import MovieReleaseHint from './MovieReleaseHint.vue'
import { movieReleaseQuery } from './filmDetail'
import Poster from './Poster.vue'

const query = defineModel<string>({ required: true })
const emit = defineEmits<{ details: [film: Film] }>()
const term = ref(query.value.trim())
const limit = ref(5)
const field = ref<HTMLInputElement>()
watch(() => query.value.trim(), (value, _, cleanup) => {
  term.value = ''
  limit.value = 5
  if (!value) return
  const timer = setTimeout(() => { term.value = value }, 450)
  cleanup(() => clearTimeout(timer))
})
const { data, isLoading, isFetchingNextPage, isFetchNextPageError, error, refetch, hasNextPage, fetchNextPage } = useInfiniteQuery({
  queryKey: ['calendar-movies', term] as const,
  enabled: computed(() => !!term.value),
  initialPageParam: 1,
  queryFn: ({ queryKey, signal, pageParam }) =>
    request<{ items: Film[]; more: boolean }>('following/agenda/search?' +
      new URLSearchParams({ q: queryKey[1], page: String(pageParam) }), signal),
  getNextPageParam: (last, pages) => last.more ? pages.length + 1 : undefined,
  staleTime: 600000,
  retry: false,
})
const items = computed(() => {
  const rows = data.value?.pages.flatMap(page => page.items) || []
  return Array.from(new Map(rows.map(film => [film.key, film])).values())
})
const visible = computed(() => items.value.slice(0, limit.value))
const releases = useQueries({
  queries: computed(() => visible.value.map(film => movieReleaseQuery(String(film.tmdbid)))),
})
const checkingDates = computed(() => releases.value.some(q => q.isLoading || (q.error && q.isFetching)))
const missingDates = computed(() => releases.value.filter(q => q.error))
function retryDates() {
  for (const q of missingDates.value) void q.refetch()
}
async function more() {
  if (limit.value >= items.value.length) {
    const word = term.value
    const result = await fetchNextPage()
    if (word !== term.value || !result.isSuccess) return
  }
  limit.value += 5
}
function clear() {
  query.value = ''
  field.value?.focus()
}
</script>

<template>
  <div class="movie-lookup">
    <div class="lookup-input">
      <Search />
      <input ref="field" v-model="query" type="search" placeholder="搜索电影发行日期"
        aria-label="搜索电影，查看发行日期" maxlength="120" @keydown.esc.stop="clear" />
      <button v-if="query" aria-label="清除搜索" @click="clear"><X /></button>
    </div>
    <section v-if="query.trim()" aria-label="电影发行日期">
      <button v-for="(film, index) in visible" :key="film.key" class="cal-item lookup-film" @click="emit('details', film)">
        <Poster :src="film.image" />
        <span class="grow">
          <strong>{{ film.title }} <small>{{ film.year }}</small></strong>
          <MovieReleaseHint :data="releases[index]?.data" />
        </span>
        <ChevronRight />
      </button>
      <LoadingStatus v-if="isFetchingNextPage" label="正在加载更多" />
      <LoadingStatus v-else-if="!term || isLoading" label="正在搜索电影" />
      <button v-else-if="error" class="f-soft" @click="isFetchNextPageError ? more() : refetch()">加载失败，重试</button>
      <p v-else-if="!items.length" role="status">未找到电影</p>
      <template v-else>
        <LoadingStatus v-if="checkingDates" label="正在查询发行日" />
        <button v-else-if="missingDates.length" class="f-soft" @click="retryDates">发行日查询失败，重试</button>
        <button v-if="items.length > limit || hasNextPage" class="f-soft" @click="more">更多电影</button>
      </template>
    </section>
  </div>
</template>
