<script setup lang="ts">
import { useQuery } from '@tanstack/vue-query'
import { request } from './api'
import { detailScores, type Score } from './providerMarks'
import FilmRatings from './FilmRatings.vue'
import LoadingStatus from './LoadingStatus.vue'

const props = defineProps<{ id: number }>()
const { data, isPending, refetch } = useQuery({
  queryKey: ['watched-ratings', props.id] as const,
  queryFn: ({ queryKey: [, id], signal }) =>
    request<{ ratings: Score[] }>('activity/watched/' + id + '/ratings', signal),
  select: ({ ratings }) => detailScores({ extra: ratings, id: '', tv: false }).primary.filter(score => score.href),
  staleTime: 600000,
  retry: false,
})
</script>

<template>
  <FilmRatings v-if="data?.length" :ratings="data" />
  <LoadingStatus v-else-if="isPending" label="正在读取平台评分" />
  <button v-else class="link" @click="refetch()">
    {{ data ? '暂无匹配的评分页面，重新查找' : '评分读取失败，重试' }}
  </button>
</template>
