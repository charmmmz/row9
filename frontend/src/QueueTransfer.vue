<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import {
  Activity as Pulse, ArrowDown, ArrowDownToLine, ArrowUp, ArrowUpDown, ArrowUpToLine,
  ChevronRight, FileText, Folder, History, Inbox, Pause, Play, RotateCw, Trash2, Zap, ZapOff,
} from '@lucide/vue'
import { status, type Activity } from './activity'
import { act, bytes, description, digits, eta, payload, speed, useQueue, type Job, type JobFile } from './queue'
import { scheduleActions, scheduleLabels, type ScheduleAction } from './queueModel'
import QueueDisclosure from './QueueDisclosure.vue'
import DeliveryInfo from './DeliveryInfo.vue'
import InlineReveal from './InlineReveal.vue'
import LoadingStatus from './LoadingStatus.vue'
import Notice from './Notice.vue'

const props = defineProps<{
  job: Job
  record?: Activity
  chart?: { down: string; up: string }
}>()
const emit = defineEmits<{ remove: []; schedule: [op: ScheduleAction] }>()
const { query: { data, error }, busy, refresh, control } = useQueue()
const manageable = computed(() => !props.job.nomenu && !!props.job.identity)
const pending = computed(() => busy.has(props.job.id))
const disabled = computed(() => pending.value || !!error.value)
const clientLabel = computed(() => data.value?.clients.find(c => c.id === props.job.client)?.label || props.job.client)
const percent = computed(() => {
  const { complete, noprogress, progress } = props.job
  if (!complete && !noprogress && progress != null && Number.isFinite(progress))
    return Math.max(0, Math.min(100, progress))
})
const active = computed(() => !error.value && props.job.state === 'Downloading' && manageable.value)
const state = computed(() => {
  const job = props.job
  if (error.value) return '上次状态'
  if (job.state === 'Error') return '下载异常'
  if (job.forced && active.value) return '强制下载中'
  return description(job)
})
const addedAt = computed(() => {
  const date = new Date(props.job.added * 1000)
  const day = date.toDateString() === new Date().toDateString() ? '今天' : date.toLocaleDateString('zh-CN')
  return day + ' ' + date.toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit', hour12: false })
})
const actions = computed(() => scheduleActions(props.job))
const icons = {
  'force-start': Zap, 'cancel-force': ZapOff, 'start-now': Zap,
  'priority-top': ArrowUpToLine, 'priority-up': ArrowUp, 'priority-down': ArrowDown, 'priority-bottom': ArrowDownToLine,
}
const scheduling = ref(false)
const trigger = ref<HTMLButtonElement>()
function closeSchedule(event?: KeyboardEvent) {
  if (!scheduling.value) return
  event?.stopPropagation()
  scheduling.value = false
  trigger.value?.focus()
}
watch([disabled, actions], ([blocked, available]) => {
  if (blocked || !available.length) scheduling.value = false
})
const filesOpen = ref(false)
const files = useQuery({
  queryKey: computed(() => ['download-files', props.job.identity] as const),
  queryFn: ({ signal }) => act<{ items: JobFile[] }>('files', payload(props.job), signal),
  enabled: computed(() => filesOpen.value && manageable.value && !error.value),
  staleTime: 0,
})
</script>

<template>
  <div class="dq-transfer">
    <div class="dq-summary">
      <div class="dq-headline">
        <strong v-if="job.complete">{{ job.ratio }}<small>分享率</small></strong>
        <strong v-else-if="percent != null">{{ digits(percent) }}<span>%</span></strong>
        <b :class="{ live: active || job.state === 'Error' }">{{ state }}</b>
        <span v-if="active && eta(job.eta)">剩余{{ eta(job.eta) }}</span>
      </div>
      <progress v-if="percent != null" :value="percent" max="100" aria-label="下载进度"
        :class="{ muted: error || job.state === 'Stoped' || job.state === 'Error' }" />
      <div class="dq-amount">
        <span v-if="job.complete">已上传 {{ bytes(job.uploaded) }}</span>
        <span v-else-if="job.size > 0">
          <template v-if="percent != null">{{ bytes(job.size * percent / 100) }} / </template>{{ bytes(job.size) }}
        </span>
        <b v-if="active && job.down >= 0"><ArrowDown aria-label="下载速度" />{{ speed(job.down) }}</b>
        <b v-if="job.complete && !error && job.up >= 0"><ArrowUp aria-label="上传速度" />{{ speed(job.up) }}</b>
      </div>
    </div>
    <div v-if="error" class="dq-unavailable dq-mobile-message" role="alert">
      下载器断线，显示上次记录<button class="link" @click="refresh">重试</button>
    </div>
    <div v-else-if="job.failure" class="dq-unavailable" role="alert">{{ job.failure }}</div>
    <RouterLink v-if="job.issue" :to="{ path: '/activity/issues', query: { task: job.activity } }" class="dq-line dq-call">
      {{ job.stage && status[job.stage]?.[0] }} <span>去处理 <ChevronRight /></span>
    </RouterLink>

    <div v-if="manageable" class="dq-operations" @keydown.esc="closeSchedule">
      <div class="dq-actions" role="group" aria-label="任务操作">
        <button v-if="job.state !== 'Checking' && (job.state !== 'Error' || job.retry)"
          :disabled="disabled" @click="control(job)">
          <template v-if="job.state === 'Error'"><RotateCw />重试</template>
          <template v-else-if="job.state === 'Stoped'"><Play />继续{{ job.complete ? '做种' : '' }}</template>
          <template v-else><Pause />暂停{{ job.complete ? '做种' : '' }}</template>
        </button>
        <button v-if="actions.length" ref="trigger" class="inline-toggle" :disabled="disabled"
          :class="{ forced: job.forced }" :aria-expanded="scheduling" @click="scheduling = !scheduling">
          <ArrowUpDown />下载调度
        </button>
        <button :disabled="disabled" @click="emit('remove')"><Trash2 />移除</button>
      </div>
      <InlineReveal :open="scheduling">
        <div role="group" class="dq-schedule" aria-label="调整队列">
          <button v-for="op of actions" :key="op" :disabled="disabled" :class="{ immediate: !op.startsWith('priority-') }"
            @click="closeSchedule(); emit('schedule', op)">
            <component :is="icons[op]" />{{ scheduleLabels[op] }}
          </button>
        </div>
      </InlineReveal>
      <LoadingStatus v-if="pending" label="正在更新任务" />
    </div>
    <p v-else>仅可查看任务。请在 {{ clientLabel }} 客户端管理。</p>

    <dl class="dq-facts">
      <dt>{{ job.complete || !manageable ? '下载器' : '下载队列' }}</dt>
      <dd>{{ clientLabel }}<template v-if="job.queuePosition"> · 第 {{ job.queuePosition }} 位</template></dd>
      <template v-if="job.added"><dt>添加时间</dt><dd>{{ addedAt }}</dd></template>
      <template v-if="job.stage && !job.issue && status[job.stage]?.[0] !== state">
        <dt>个人动态</dt><dd>{{ status[job.stage]?.[0] }}</dd>
      </template>
    </dl>
    <QueueDisclosure v-if="job.name && job.name !== job.title && job.name !== job.id" title="发布名" :icon="FileText">
      <div class="dq-release">{{ job.name }}</div>
    </QueueDisclosure>
    <QueueDisclosure v-if="job.activity" title="任务记录" :icon="History"
      :note="record?.events.length ? record.events.length + ' 条' : ''">
      <slot />
      <RouterLink class="link more" :to="{ path: '/activity', query: { task: job.activity } }"><Inbox />查看动态</RouterLink>
    </QueueDisclosure>
    <QueueDisclosure v-if="manageable" v-model="filesOpen" title="文件与位置" :icon="Folder">
      <DeliveryInfo v-if="record?.plan || job.plan" :plan="(record?.plan || job.plan)!" />
      <small v-else class="dq-hint">保存位置与入库方式待核对</small>
      <div v-for="f of files.data.value?.items" :key="f.name" class="spec">
        {{ f.name }} <small>{{ bytes(f.size) }}</small>
      </div>
      <Notice loading-label="正在读取文件" v-if="!files.data.value?.items.length && !error"
        :busy="files.isFetching.value" :error="files.error.value" empty="暂无文件信息" @retry="files.refetch()" />
    </QueueDisclosure>
    <QueueDisclosure v-if="manageable && !error" title="传输速率" :icon="Pulse" note="最近 60 秒">
      <div class="dq-rates">
        <b><ArrowDown />{{ speed(job.down) }}</b><b><ArrowUp />{{ speed(job.up) }}</b>
        <span v-if="job.seeds != null">{{ job.seeds }} 个种子 · {{ job.peers ?? '—' }} 个用户</span>
      </div>
      <svg v-if="chart" class="dq-wave" viewBox="0 0 360 58" preserveAspectRatio="none"
        role="img" aria-label="最近 60 秒下载与上传速度">
        <path :d="chart.down" class="dq-incoming" /><path :d="chart.up" class="dq-outgoing" />
      </svg>
    </QueueDisclosure>
    <small v-if="!job.activity" class="dq-hint">共享任务 · 无个人动态</small>
  </div>
</template>

<style scoped>
.dq-transfer {
  container-type: inline-size;
  font-variant-numeric: tabular-nums;
}
.dq-summary {
  padding: 22px 0 12px;
}
.dq-headline, .dq-amount, .dq-amount b {
  display: flex;
  gap: 8px;
  align-items: baseline;
  flex-wrap: wrap;
}
.dq-headline {
  color: var(--quiet);
  font-size: 13px;
}
.dq-headline strong {
  font: bold clamp(38px, 10cqi, 50px)/1 var(--latin);
  color: var(--ink);
}
.dq-headline strong span {
  font-size: .62em;
}
.dq-headline strong small {
  font: 500 13px system-ui;
  margin-left: 6px;
}
.dq-headline > span, .dq-amount b {
  margin-left: auto;
}
.live, .dq-amount svg, .dq-actions button:is([aria-expanded='true'], .forced) {
  color: var(--signal);
}
progress {
  display: block;
  appearance: none;
  width: 100%;
  height: 4px;
  border: 0;
  border-radius: 4px;
  overflow: hidden;
  margin-top: 14px;
  background: var(--line);
  --bar: var(--signal);
}
progress::-webkit-progress-bar { background: transparent }
progress::-webkit-progress-value { background: var(--bar); border-radius: 4px }
progress::-moz-progress-bar { background: var(--bar); border-radius: 4px }
progress.muted { --bar: var(--quiet) }
.dq-amount {
  color: var(--quiet);
  align-items: center;
  font-size: 13px;
  margin-top: 9px;
}
.dq-amount b {
  gap: 2px;
  align-items: center;
  color: var(--ink);
  font-weight: 550;
}
.dq-amount svg { width: 15px }
.dq-operations {
  border-bottom: 1px solid var(--line);
  padding: 0 0 10px;
}
.dq-actions {
  display: flex;
  padding-block: 4px;
}
.dq-actions button {
  flex: 1;
  display: grid;
  justify-items: center;
  align-content: center;
  min-height: 60px;
  gap: 6px;
  font-size: 13px;
  position: relative;
}
.dq-actions svg {
  width: 21px;
  height: 21px;
}
.dq-actions button + button::before {
  content: '';
  position: absolute;
  inset: 25% auto 25% 0;
  width: 1px;
  background: var(--line);
}
.dq-schedule {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  background: var(--wash);
  border-radius: 14px;
  margin: 6px 0;
  padding: 4px;
}
.dq-schedule button {
  display: flex;
  justify-content: center;
  align-items: center;
  min-height: 44px;
  font-size: 13px;
  border-radius: 10px;
  gap: 8px;
}
.dq-schedule button:hover { background: var(--wash) }
.dq-schedule .immediate { grid-column: 1 / -1 }
.dq-schedule .immediate:not(:last-child) { border-bottom: 1px solid var(--line) }
.dq-operations button:enabled:hover { color: var(--signal) }
.dq-facts {
  display: grid;
  grid-template-columns: max-content 1fr;
  gap: 10px 24px;
  font-size: 14px;
  margin: 17px 0;
}
.dq-facts dt, .dq-release { color: var(--quiet) }
.dq-facts dd {
  margin: 0;
  text-align: right;
}
.dq-release {
  font: 13px/1.7 ui-monospace, monospace;
  padding: 0 0 16px 29px;
  user-select: text;
}
.more { margin-block: 12px }
.dq-rates span { margin-left: auto }
</style>
