<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import { computed, ref } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { allowed, request, title } from './api'
import FollowEditor from './FollowEditor.vue'
import type { ShelfItem } from './library'
import type { Board, Work, Rules } from './following'
import './following.css'

const props = defineProps<{ film: ShelfItem; season: number }>()
const emit = defineEmits<{ close: []; done: [message: string] }>()
const cache = useQueryClient()
const busy = ref(false),
  error = ref('')
const work: Work = {
  ...props.film,
  title: title(props.film),
  tmdbid: String(props.film.tmdbid),
  season: props.season,
}
const { data, isError, refetch, isLoading } = useQuery({
  queryKey: ['following', 'board'],
  queryFn: ({ signal }) => request<Board>('following/board', signal),
  staleTime: 0,
  refetchOnWindowFocus: false,
})
const existing = computed(() =>
  data.value?.items.find(
    (row) => row.type === work.type && row.tmdbid === work.tmdbid && row.season === work.season,
  ),
)
async function save(rules: Rules) {
  if (busy.value) return
  const sub = existing.value
  if (!sub && !allowed('资源搜索')) return
  const body = sub
    ? { operation: 'edit', rid: sub.rid, revision: sub.revision }
    : { operation: 'add', title: work.title, tmdbid: work.tmdbid, season: work.season }
  busy.value = true
  error.value = ''
  try {
    await request('following/change', undefined, { type: work.type, ...body, rules })
    emit('done', sub ? '订阅条件已保存' : '已添加共享订阅')
    for (const name of ['following', 'film-subscriptions', 'films', 'subscriptions'])
      cache.invalidateQueries({ queryKey: [name] })
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    busy.value = false
  }
}
</script>
<template>
  <div class="follow-page">
    <div class="follow-body lib-editor">
      <h3 class="lib-work-title">
        {{ work.title }}
        <span>{{ [work.year, season && '第 ' + season + ' 季'].filter(Boolean).join(' · ') }}</span>
      </h3>
      <p v-if="isLoading"><LoadingStatus label="正在核对订阅" /></p>
      <button v-else-if="isError" class="f-soft" @click="refetch()">读取订阅失败，重试</button>
      <p v-else-if="!existing && !allowed('资源搜索')">没有可编辑的订阅</p>
      <FollowEditor
        v-else
        :key="existing?.revision || 'new'"
        :work="work"
        :sub="existing"
        :adding="false"
        :seasons="[]"
        :busy="busy"
        @back="emit('close')"
        @save="save"
      />
      <p v-if="error" role="alert">{{ error }}</p>
    </div>
  </div>
</template>
