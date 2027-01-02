<script setup lang="ts">
import { ArrowDown, ArrowUp, ChevronRight, CircleAlert, Pause, Play } from '@lucide/vue'
import { bytes, description, eta, jobTitle, speed, useQueue, type Job } from './queue'
import { progress } from './api'
import Poster from './Poster.vue'
import { status } from './activity'
defineProps<{ item: Job; selected?: boolean }>()
defineEmits<{ pick: [] }>()
const {
  busy,
  awaiting,
  control,
  query: { error },
} = useQueue()
</script>
<template>
  <article class="dq-row" :class="{ current: selected }">
    <button class="dq-pick" :aria-pressed="!!selected" @click="$emit('pick')">
      <Poster :src="item.image" />
      <span class="dq-info">
        <span class="dq-title"
          ><strong :title="item.name">{{ jobTitle(item) }}</strong
          ><small>{{ item.episode || item.year }}</small></span
        >
        <small v-if="item.date"
          >{{ item.date }} ·
          {{
            item.removal ? '已提交移除' : item.stage ? status[item.stage][0] : item.site || '已提交'
          }}</small
        >
        <small v-else-if="error">{{
          item.noprogress ? '等待下载器更新' : '上次进度 ' + progress(item.progress) + '%'
        }}</small>
        <small v-else-if="awaiting.has(item.identity)" class="dq-awaiting" role="status">等待下载器更新</small>
        <small v-else-if="item.nomenu">{{ item.client }} · 仅查看</small>
        <small v-else-if="item.state === 'Metadata'">等待元数据</small>
        <small v-else-if="item.state === 'Downloading'"
          ><span v-if="item.queuePosition">第 {{ item.queuePosition }} 位</span>
          <span v-if="item.forced">强制下载中</span>
          <b><ArrowDown />{{ item.download_speed || speed(item.down) }}</b
          >{{ item.eta_text || eta(item.eta) }}</small
        >
        <small v-else-if="item.state === 'Seeding'"
          ><b class="dq-up"><ArrowUp />{{ speed(item.up) }}</b
          >分享率 {{ item.ratio }}</small
        >
        <small v-else
          ><span v-if="item.queuePosition">第 {{ item.queuePosition }} 位</span>
          {{ description(item) }} ·
          {{ item.size > 0 ? bytes(item.size) : '大小未知' }}</small
        >
      </span>
      <small v-if="!error && !item.complete && !item.date && !item.noprogress"
        >{{ progress(item.progress) }}%</small
      >
      <CircleAlert class="dq-issue" v-if="item.issue || item.state === 'Error'" />
    </button>
    <button
      v-if="item.identity && !item.nomenu && !item.date && !['Error', 'Checking'].includes(item.state)"
      class="dq-toggle"
      :aria-label="
        (item.state === 'Stoped' ? '继续' : '暂停') +
        (item.complete ? '做种' : '下载') +
        ' · ' +
        jobTitle(item)
      "
      :disabled="busy.has(item.id) || !!error"
      @click="control(item)"
    >
      <Play v-if="item.state === 'Stoped'" /><Pause v-else />
    </button>
    <ChevronRight v-else aria-hidden="true" class="dq-right" />
  </article>
</template>
