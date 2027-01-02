<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { ref, watch } from 'vue'
import { Search, ChevronRight } from '@lucide/vue'
import { useQuery } from '@tanstack/vue-query'
import { request } from './api'
import type { FilmPage } from './filmStatus'
import type { Work } from './following'
import Poster from './Poster.vue'
defineEmits<{ pick: [work: Work] }>()
const text = defineModel<string>({ required: true })
const word = ref('')
watch(
  text,
  (value, _, cleanup) => {
    const timer = setTimeout(() => (word.value = value.trim()), 300)
    cleanup(() => clearTimeout(timer))
  },
  { immediate: true },
)
const { data, error, refetch } = useQuery({
  queryKey: ['films', 'following', word],
  enabled: () => !!word.value,
  queryFn: ({ signal }) => request<FilmPage>('films?source=tmdb&q=' + encodeURIComponent(word.value), signal),
})
</script>
<template>
  <label class="f-line finder"
    ><Search class="muted" /><input
      v-model="text"
      type="search"
      aria-label="搜索作品"
      maxlength="120"
      placeholder="搜索电影、剧集"
  /></label>
  <template v-if="text.trim()">
    <button v-if="error && text.trim() === word" class="f-soft" @click="refetch()">查找失败，重试</button>
    <p class="blank" v-else-if="text.trim() !== word || !data"><LoadingStatus label="正在搜索影片" /></p>
    <p class="blank" v-else-if="!data.items.length">没有找到相关作品</p>
    <div v-else>
      <button
        v-for="item in data.items"
        :key="item.key"
        class="f-row"
        @click="$emit('pick', { ...item, season: item.type === 'TV' ? item.season || 1 : 0 })"
      >
        <Poster :src="item.image" class="f-art" /><span class="grow"
          ><strong>{{ item.title }}</strong
          ><small>{{
            [item.type === 'TV' ? '剧集 · 选择季' : '电影', item.year].filter(Boolean).join(' · ')
          }}</small></span
        ><ChevronRight class="muted" />
      </button>
    </div>
  </template>
</template>
