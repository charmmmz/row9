<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from 'vue'
import { QrCode, Check } from '@lucide/vue'
import { request } from './api'
import ResourceModal from './ResourceModal.vue'
import LoadingStatus from './LoadingStatus.vue'

type LinkState = {
  state: 'starting' | 'scan' | 'confirm' | 'checking' | 'connected' | 'disconnected' | 'disabled'
  attempt?: string
  connection?: string
  screen?: string
}
const props = defineProps<{ settings?: boolean }>()
const emit = defineEmits<{ change: [value: string] }>()
const endpoint = 'activity/watched/douban'
const link = ref<LinkState>()
const message = ref('')
const dialog = ref<'login' | 'disconnect'>()
const busy = ref(false)
let attempt = ''
let generation = 0
let timer: number | undefined

function close() {
  generation++
  window.clearTimeout(timer)
  dialog.value = undefined
  if (attempt) void request(endpoint, undefined, { action: 'cancel', attempt }).catch(() => {})
  attempt = ''
  busy.value = false
  if (link.value?.state !== 'connected') link.value = { state: 'disconnected' }
}
onBeforeUnmount(close)
onMounted(() => void load())
async function load(action?: 'start' | 'poll' | 'disconnect') {
  if (busy.value) return
  const stamp = generation
  busy.value = true
  message.value = ''
  if (action === 'start') dialog.value = 'login'
  try {
    const body = action === 'poll' ? { action, attempt } :
      action === 'disconnect' ? { action, connection: link.value?.connection } : action ? { action } : undefined
    const status = await request<LinkState>(endpoint, undefined, body)
    if (stamp !== generation) {
      if (status.attempt) void request(endpoint, undefined, { action:'cancel', attempt:status.attempt }).catch(() => {})
      return
    }
    attempt = status.attempt || attempt
    link.value = status
    if (attempt && ['starting','scan','confirm','checking'].includes(status.state)) {
      timer = window.setTimeout(() => void load('poll'), 1800)
    } else {
      attempt = ''
      dialog.value = undefined
      emit('change', status.connection || '')
    }
  } catch (e) {
    if (stamp !== generation) return
    close()
    message.value = (e as Error).message
    link.value = undefined
    emit('change', '')
  } finally {
    if (stamp === generation) busy.value = false
  }
}
</script>
<template>
  <div class="connection">
    <template v-if="message">
      <span role="alert">{{ message }}</span>
      <button class="link" @click="load()">重新检查</button>
    </template>
    <LoadingStatus v-else-if="!link" label="正在检查豆瓣连接" />
    <span v-else-if="link.state === 'disabled'">服务端未启用豆瓣扫码连接</span>
    <template v-else-if="link.connection">
      <span v-if="props.settings" class="connected"><Check />已连接</span>
      <button v-if="props.settings" class="link" @click="dialog = 'disconnect'">断开连接</button>
    </template>
    <button v-else class="link" @click="load('start')"><QrCode />连接豆瓣</button>
    <ResourceModal v-if="dialog === 'login'" title="连接豆瓣" @close="close">
      <section class="login">
        <template v-if="link?.state === 'scan' && link.screen">
          <p>请用豆瓣 App 扫码，确认登录你的 Row 9 服务器。请勿转发此页面。</p>
          <div class="viewport"><img :src="'data:image/png;base64,' + link.screen" alt="豆瓣官方扫码登录页" /></div>
          <small>accounts.douban.com · 只连接当前观看账号</small>
        </template>
        <LoadingStatus v-else :label="link?.state === 'confirm' ? '请在手机上确认登录' :
          link?.state === 'checking' ? '正在验证登录状态' : '正在打开豆瓣登录页'" />
      </section>
    </ResourceModal>
    <ResourceModal v-if="dialog === 'disconnect'" title="断开豆瓣连接" :busy="busy" @close="close">
      <p>将清除服务器上的豆瓣登录状态，保留票根和已同步的评分。</p>
      <button class="pill" :disabled="busy" @click="load('disconnect')">{{ busy ? '正在断开…' : '确认断开' }}</button>
    </ResourceModal>
  </div>
</template>
<style scoped>
.connection { display:flex;align-items:center;flex-wrap:wrap;gap:10px;font-size:14px;color:var(--quiet) }
.connected {display:flex;align-items:center;gap:6px}
button {min-height:40px;gap:6px}
.pill {background:var(--ink);color:var(--paper);padding:0 18px;border-radius:99px;font-weight:600}
.connection svg {width:17px;height:17px}
.login {width:min(420px,calc(100vw - 70px));text-align:center}
p {max-width:420px;margin:8px 0 18px;line-height:1.65;color:var(--ink)}
.viewport {width:100%;overflow:hidden;border-radius:12px;background:white;margin-bottom:12px}
img {display:block;width:100%;height:auto}
</style>
