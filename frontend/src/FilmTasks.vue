<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import InlineReveal from './InlineReveal.vue'
import ActivityFormats from './ActivityFormats.vue'
import { computed, ref } from 'vue'
import { useInfiniteQuery } from '@tanstack/vue-query'
import { ChevronDown, ArrowUpRight, ArrowLeft, Play, Pause } from '@lucide/vue'
import { allowed, request, type Download } from './api'
import { activityLabel, filmRecords, status, day, time, task, type Inbox } from './activity'
import { taskLabel } from './filmStatus'
import DownloadRing from './DownloadRing.vue'
import ActivityTimeline from './ActivityTimeline.vue'
import DeliveryInfo from './DeliveryInfo.vue'
const props = defineProps<{
  filmKey: string
  originTaskId?: number
  tasks: Download[]
  submitted: ReadonlyMap<string, unknown>
  offline: boolean
  busy: boolean
}>()
const emit = defineEmits<{ control: [t: Download]; close: [] }>()
const canRead = allowed('订阅管理') || allowed('下载管理') || allowed('媒体整理')
const selected = ref<number>()
function selectRecord(id: number) {
  if (id === props.originTaskId) {
    emit('close')
    return
  }
  selected.value = selected.value === id ? undefined : id
}
const { data, error, isFetching, isFetchingNextPage, hasNextPage, fetchNextPage, refetch } = useInfiniteQuery({
  queryKey: computed(() => ['activity', 'film', props.filmKey]),
  enabled: canRead && /^(TV|MOV):[1-9]\d*$/.test(props.filmKey),
  initialPageParam: 0,
  queryFn: ({ pageParam, signal }) => {
    const params = new URLSearchParams({ film: props.filmKey })
    if (pageParam) params.set('before', String(pageParam))
    else params.set('history', '1')
    return request<Inbox>('activity?' + params, signal)
  },
  getNextPageParam: (p) => (p.more ? p.items.at(-1)?.revision : undefined),
  staleTime: 0,
  refetchInterval: 12000,
  refetchOnWindowFocus: true,
})
const records = computed(() => filmRecords(data.value?.pages))
const historyLimit = ref(30)
</script>
<template>
  <section aria-label="关联任务">
    <div v-for="task of tasks" :key="task.id" class="fd-row" style="--ring-size: 23px">
      <DownloadRing :task="task" />
      <span
        ><strong>{{ taskLabel(task) }}</strong>
        <small v-if="submitted.has(task.id)">等待下载器确认</small>
        <small v-else>{{ [task.download_speed, task.eta_text].filter(Boolean).join(' · ') }}</small>
        <small class="fd-path">{{ task.name }}</small>
      </span>
      <button
        v-if="!task.nomenu"
        class="fd-icon"
        :disabled="offline || submitted.has(task.id)"
        :aria-label="task.state === 'Stoped' ? '继续下载' : '暂停下载'"
        @click="$emit('control', task)"
      >
        <Play v-if="task.state === 'Stoped'" /><Pause v-else />
      </button>
    </div>
    <p v-if="offline" class="fd-muted" role="status">下载进度暂时无法更新</p>
    <p v-if="error" role="alert">
      {{ error.message }} <button class="fd-link" @click="refetch()">重试</button>
    </p>
    <p v-else-if="!records.tasks.length && !records.history.length && !tasks.length && !isFetchingNextPage" class="fd-muted">
      <LoadingStatus v-if="busy || isFetching" label="正在核对任务" />
      <template v-else>暂无可确认的关联任务</template>
    </p>
    <div v-if="records.tasks.length && (tasks.length || records.history.length)" class="fd-section-name">我的动态</div>
    <article v-for="record of records.tasks" :key="record.id">
      <button
        class="fd-row inline-toggle"
        :aria-expanded="originTaskId === record.id ? undefined : selected === record.id"
        @click="selectRecord(record.id)"
      >
        <component :is="status[record.state][1]" :class="{ 'fd-green': record.state === 'ready' }" />
        <span
          ><strong>{{
            [record.episode, activityLabel(record)].filter(Boolean).join(' · ')
          }}</strong>
          <ActivityFormats :item="record" />
          <small>{{
            [record.client, day(record.events[0].time), time(record.events[0].time)]
              .filter(Boolean)
              .join(' · ')
          }}</small></span>
        <template v-if="originTaskId === record.id"><ArrowLeft />返回任务</template>
        <ChevronDown v-else />
      </button>
      <InlineReveal :open="selected === record.id">
        <DeliveryInfo v-if="record.plan" :plan="record.plan" />
        <ActivityTimeline :events="record.events" :live="record.live ? task(record) : undefined" />
        <dl v-if="record.files?.length" class="fd-data">
          <dt>文件</dt>
          <dd class="fd-path">{{ record.files.join(' · ') }}</dd>
        </dl>
        <RouterLink
          class="fd-link"
          :to="{ path: '/activity', query: { task: record.id } }"
          @click="$emit('close')"
          >在动态中查看 <ArrowUpRight
        /></RouterLink>
      </InlineReveal>
    </article>
    <button v-if="hasNextPage" :disabled="isFetching" class="fd-link" @click="fetchNextPage()">
      <LoadingStatus v-if="isFetchingNextPage" label="正在加载更多" />
      <template v-else>更早的记录</template>
    </button>
    <section v-if="records.history.length" aria-label="历史记录">
      <div class="fd-section-name">历史记录</div>
      <ActivityTimeline :events="records.history.slice(0, historyLimit)" />
      <button v-if="records.history.length > historyLimit" class="fd-link" @click="historyLimit += 30">
        更早的历史记录
      </button>
    </section>
  </section>
</template>
