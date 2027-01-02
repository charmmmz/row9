<script setup lang="ts">
import LoadingStatus from './LoadingStatus.vue'
import InlineReveal from './InlineReveal.vue'
import ActivityFormats from './ActivityFormats.vue'
import { computed, ref } from 'vue'
import { BellRing, ChevronDown, ChevronRight, ArrowUpRight, ArrowLeft, Play, Pause } from '@lucide/vue'
import type { Download } from './api'
import { activityLabel, status, day, time, task } from './activity'
import { seasonNumber, type useFilmRecords } from './filmDetail'
import { taskLabel, type FilmSubscription } from './filmStatus'
import { labels, states } from './following'
import DownloadRing from './DownloadRing.vue'
import ActivityTimeline from './ActivityTimeline.vue'
import DeliveryInfo from './DeliveryInfo.vue'
const props = defineProps<{
  activity: ReturnType<typeof useFilmRecords>
  subscriptions: FilmSubscription[]
  tv: boolean
  originTaskId?: number
  tasks: Download[]
  submitted: ReadonlyMap<string, unknown>
  offline: boolean
  busy: boolean
}>()
const emit = defineEmits<{ control: [t: Download]; close: []; manage: [season: number] }>()
const { records, error, isFetching, isFetchingNextPage, isFetchNextPageError, hasNextPage, fetchNextPage, refetch } = props.activity
const subscriptionRows = computed(() => props.subscriptions.map(sub => {
  const season = seasonNumber(sub.season)
  const state = states[sub.state || ''] || '已订阅'
  const resolution = labels[sub.resolution || ''] || sub.resolution
  return {
    id: sub.id,
    season,
    title: !props.tv ? '电影订阅' : season ? '第 ' + season + ' 季订阅' : '剧集订阅',
    detail: [state, resolution, sub.upgrade && '洗版'].filter(Boolean).join(' · '),
    manageable: !props.tv || !!season,
  }
}))
const selected = ref<number>()
function selectRecord(id: number) {
  if (id === props.originTaskId) {
    emit('close')
    return
  }
  selected.value = selected.value === id ? undefined : id
}
const historyLimit = ref(30)
</script>
<template>
  <section aria-label="关联任务">
    <component v-for="sub in subscriptionRows" :key="'sub-' + sub.id" class="fd-row"
      :is="sub.manageable ? 'button' : 'div'" @click="sub.manageable && emit('manage', sub.season)">
      <BellRing class="fd-saved" />
      <span><strong>{{ sub.title }}</strong><small>{{ sub.detail }}</small></span>
      <ChevronRight v-if="sub.manageable" />
    </component>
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
    <p v-if="offline && !error" class="fd-muted" role="status">下载进度暂时无法更新</p>
    <p v-else-if="!error && !subscriptions.length && !records.tasks.length && !records.history.length && !tasks.length && !isFetchingNextPage" class="fd-muted">
      <LoadingStatus v-if="busy || isFetching" label="正在核对任务" />
      <template v-else>暂无可确认的关联任务</template>
    </p>
    <div v-if="records.tasks.length && (subscriptions.length || tasks.length || records.history.length)" class="fd-section-name">我的动态</div>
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
    <p v-if="error && !isFetchNextPageError" role="alert">
      {{ error.message }} <button class="fd-link" :disabled="isFetching" @click="refetch()">重试</button>
    </p>
    <button v-else-if="hasNextPage" :disabled="isFetching" class="fd-link" @click="fetchNextPage()">
      <LoadingStatus v-if="isFetchingNextPage" in-button label="正在加载更多" />
      <span v-else-if="isFetchNextPageError" aria-live="polite">加载失败，重试</span>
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
