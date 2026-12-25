<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useInfiniteQuery } from '@tanstack/vue-query'
import { ChevronRight, Search, X } from '@lucide/vue'
import { request, type Film } from './api'
import LoadingStatus from './LoadingStatus.vue'
import MovieReleaseHint from './MovieReleaseHint.vue'
import Poster from './Poster.vue'

const query = defineModel<string>({ required: true })
const emit = defineEmits<{ details: [film: Film] }>()
const term = ref('')
const limit = ref(5)
const field = ref<HTMLInputElement>()
watch(() => query.value.trim(), (value, _, cleanup) => {
  term.value = ''
  limit.value = 5
  if (!value) return
  const timer = setTimeout(() => { term.value = value }, 450)
  cleanup(() => clearTimeout(timer))
}, { immediate: true })
const { data, isFetching, error, refetch, hasNextPage, fetchNextPage } = useInfiniteQuery({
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
function more() {
  if (limit.value >= items.value.length) fetchNextPage()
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
      <input ref="field" v-model="query" type="search" placeholder="搜索电影，查看发行日期"
        aria-label="搜索电影，查看发行日期" maxlength="120" @keydown.esc.stop="clear" />
      <button v-if="query" aria-label="清除搜索" @click="clear"><X /></button>
    </div>
    <section v-if="query.trim()" aria-label="电影发行日期">
      <p>数字发行日仅供参考，资源可能更晚出现。</p>
      <button v-for="film in items.slice(0, limit)" :key="film.key" class="cal-item lookup-film" @click="emit('details', film)">
        <Poster :src="film.image" />
        <span class="grow">
          <strong>{{ film.title }} <small>{{ film.year }}</small></strong>
          <MovieReleaseHint :mid="String(film.tmdbid)" />
        </span>
        <ChevronRight />
      </button>
      <LoadingStatus v-if="term && isFetching" label="正在搜索电影" />
      <p v-else-if="error" role="alert">暂时无法搜索电影 <button class="f-soft" @click="items.length ? fetchNextPage() : refetch()">重试</button></p>
      <button v-else-if="items.length > limit || hasNextPage" class="f-soft" @click="more">更多电影</button>
      <p v-else-if="term && !items.length">没有找到相关电影，试试原名或在片名后加上（年份）。</p>
    </section>
  </div>
</template>
