<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { RefreshCw } from '@lucide/vue'
import { request } from './api'
import LoadingStatus from './LoadingStatus.vue'
import Notice from './Notice.vue'
import ManagementConfirm from './ManagementConfirm.vue'

const scopes = { all: '全部片库', movies: '仅电影', episodes: '仅剧集' }
const stages = {
  scanning: '正在扫描片库',
  running: '正在校准字幕',
  stopping: '正在停止',
  stopped: '已停止',
  done: '已完成',
  failed: '任务中断，请核对媒体服务器后重试',
}
type Batch = {
  state: keyof typeof stages
  scope: keyof typeof scopes
  scanned: number
  total: number
  candidates: number
  synced: number
  aligned: number
  review: number
  skipped: number
  failed: number
  unavailable: number
}
type Status = { available: boolean; enabled: boolean; pending: number; batch?: Batch }
const status = ref<Status>()
const scope = ref<keyof typeof scopes>('all')
const batch = computed(() => status.value?.batch)
const active = computed(() => ['scanning', 'running', 'stopping'].includes(batch.value?.state || ''))
const progress = computed(() => {
  const run = batch.value
  if (!run) return
  if (run.state === 'scanning') return { count: run.scanned, total: run.total, unit: '个条目' }
  const count = run.synced + run.aligned + run.review + run.skipped + run.failed
  return { count, total: run.candidates, unit: '份字幕' }
})
const confirm = ref(false)
const pending = ref(false)
const error = ref<Error>()
let timer: number | undefined
let controller: AbortController | undefined
async function update(body?: Record<string, unknown>) {
  if (pending.value) return
  clearTimeout(timer)
  controller?.abort()
  const call = (controller = new AbortController())
  pending.value = !!body
  error.value = undefined
  confirm.value = false
  try {
    const state = await request<Status>('library/subtitle-automation', call.signal, body)
    if (call.signal.aborted) return
    status.value = state
    if (active.value || state.pending) timer = window.setTimeout(() => update(), active.value ? 3000 : 15000)
  } catch (e) {
    if (!call.signal.aborted) error.value = e as Error
  } finally {
    if (!call.signal.aborted) pending.value = false
  }
}
onMounted(() => update())
onBeforeUnmount(() => {
  clearTimeout(timer)
  controller?.abort()
})
</script>

<template>
  <section class="mg-body timing" aria-label="中文字幕校准">
    <div class="mg-tools">
      <h2 class="mg-grow">中文字幕校准</h2>
      <button v-if="status && !error" class="link" :disabled="pending" @click="update()">
        <RefreshCw />刷新状态
      </button>
    </div>
    <Notice v-if="!status || error" :busy="!error" loading-label="正在读取校准状态" :error="error" @retry="update()" />
    <template v-if="status">
      <label class="mg-line">
        <span class="mg-grow">
          <strong>入库后自动校准</strong>
          <small>适用于所有账号。整理入库或收到新增通知后，检查中文 SRT、ASS、SSA 外挂。</small>
        </span>
        <input
          role="switch"
          type="checkbox"
          :checked="status.enabled"
          :disabled="pending || !!error"
          @change="($event.target as HTMLInputElement).checked = status.enabled; update({ enabled: !status.enabled })"
        />
      </label>
      <p v-if="!status.available" class="mg-note">请检查 Jellyfin 或 Emby 的连接配置，以及 LAPSE 是否可用。</p>
      <p v-else-if="status.pending" class="mg-note">待核对的入库记录 · {{ status.pending }}</p>
      <div class="mg-tools">
        <strong class="mg-grow">已有字幕批量校准</strong>
        <template v-if="!active">
          <select v-model="scope" aria-label="校准范围" :disabled="pending">
            <option v-for="(name, key) in scopes" :key="key" :value="key">{{ name }}</option>
          </select>
          <button class="primary" :disabled="!status.available || pending || !!error" @click="confirm = true">
            开始校准
          </button>
        </template>
        <button v-else class="alternate" :disabled="pending || batch?.state === 'stopping'" @click="update({ action: 'stop' })">
          停止批量校准
        </button>
      </div>
      <p class="mg-note">仅调整时间轴。保留原件，结果可靠时另存「校时版」。停止后会处理完当前字幕。</p>
      <LoadingStatus v-if="pending" label="正在提交" />
      <div v-else-if="batch && progress && !error" class="summary" role="status">
        <strong>{{ scopes[batch.scope] }} · {{ stages[batch.state] }}</strong>
        <span v-if="progress.total">{{ progress.count }} / {{ progress.total }} {{ progress.unit }}</span>
        <progress v-if="active && progress.total" :value="progress.count" :max="progress.total" :aria-label="stages[batch.state]" />
        <small v-if="batch.state === 'scanning'">已找到 {{ batch.candidates }} 份中文字幕</small>
        <small v-else-if="batch.candidates">
          已另存 {{ batch.synced }} · 已对齐 {{ batch.aligned }} · 待核对 {{ batch.review }} ·
          已跳过 {{ batch.skipped }} · 失败 {{ batch.failed }}
        </small>
        <small v-else-if="batch.state === 'done'">未找到可校准的中文外挂。</small>
        <small v-if="batch.unavailable">{{ batch.unavailable }} 个条目无法定位本地视频，请检查目录映射。</small>
      </div>
    </template>
    <ManagementConfirm
      v-if="confirm"
      :task="{
        title: '批量校准',
        description: scopes[scope] + ' · 在服务器后台逐条检查已有外挂。可能需要较长时间，关闭页面后仍会继续。',
        action: 'start',
      }"
      @cancel="confirm = false"
      @accept="update({ action: 'start', scope, confirmed: true })"
    />
  </section>
</template>

<style scoped>
.timing {
  padding-bottom: 22px;
  border-bottom: 1px solid var(--line);
}
.timing select {
  max-width: 100%;
  width: auto;
}
.timing p {
  line-height: 1.6;
}
.summary {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  font-size: 14px;
  font-variant-numeric: tabular-nums;
}
.summary small, .summary progress {
  width: 100%;
  accent-color: var(--signal);
}
</style>
