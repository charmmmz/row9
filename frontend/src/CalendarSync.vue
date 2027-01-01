<script setup lang="ts">
import { ref } from 'vue'
import { CalendarPlus, Check, Copy, X } from '@lucide/vue'
import ResourceModal from './ResourceModal.vue'
import Notice from './Notice.vue'
import LoadingStatus from './LoadingStatus.vue'
import { allowed } from './api'
import type { useCalendarSync } from './useCalendarSync'

const props = defineProps<{ sync: ReturnType<typeof useCalendarSync> }>()
const { data, busy, error, message, problem, manualURL, showing, change, refetch } = props.sync
const confirm = ref(false)
const scopes = [
  { id: 'movies', label: '已订阅电影的数字发行', permission: '订阅管理' },
  { id: 'shows', label: '已订阅剧集的每集播出', permission: '订阅管理' },
  { id: 'public', label: '全部公开排期', permission: '探索' },
] as const
async function revoke() {
  if (await change({ action: 'revoke' })) {
    confirm.value = false
    message.value = '已撤销链接，保留个人提醒。'
  }
}
</script>

<template>
  <ResourceModal title="同步到日历" class="cal-fields cal-personal" :busy="busy" @close="showing = false">
    <Notice v-if="!data" :busy="!error" loading-label="正在读取个人日历" :error="error" @retry="refetch()" />
    <template v-else-if="confirm">
      <strong>撤销私人订阅链接？</strong>
      <p>使用此链接的所有设备都将停止更新。已保存的提醒会保留，重新开启后需再次订阅。</p>
      <div class="cal-actions">
        <button class="f-soft" :disabled="busy" @click="confirm = false">取消</button>
        <button class="f-soft cal-danger" :disabled="busy" @click="revoke">撤销链接</button>
      </div>
    </template>
    <template v-else>
      <p>订阅一次，之后点「提醒我」即可同步，改档会自动更新。Mac 建议将「自动刷新」设为每小时。</p>
      <div class="cal-actions">
        <button class="f-primary" :disabled="busy" @click="change({ action: 'link' }, 'calendar')">
          <CalendarPlus />订阅到 Apple 日历
        </button>
        <button class="f-soft" :disabled="busy" @click="change({ action: 'link' }, 'clipboard')"><Copy />复制链接</button>
      </div>
      <small>要在前一天 18:00 收到提醒，请在订阅详细信息中关闭「移除提醒」。持有链接的人可查看日程，请勿分享。</small>
      <small v-if="message" role="status">{{ message }}</small>
      <input v-if="manualURL" readonly :value="manualURL" aria-label="私人订阅链接" @focus="($event.target as HTMLInputElement).select()" />
      <h3>自动加入</h3>
      <small v-if="allowed('订阅管理')">影视订阅由多个账号共享。以下选择只影响你的日历。</small>
      <template v-for="scope in scopes" :key="scope.id">
        <button v-if="allowed(scope.permission)" class="cal-setting" role="switch" :aria-checked="data[scope.id]"
          :disabled="busy" @click="change({ action: 'scope', id: scope.id, enabled: !data[scope.id] })">
          {{ scope.label }}<i><Check v-if="data[scope.id]" /></i>
        </button>
      </template>
      <h3 v-if="data.items.length">个人提醒与例外</h3>
      <div class="cal-setting" v-for="item in data.items" :key="item.id">
        <div>{{ item.title }}<small>{{ item.label }}{{ item.excluded ? ' · 已排除' : '' }}</small></div>
        <button class="cal-link" :disabled="busy" :aria-label="(item.excluded ? '恢复' : '移除') + ' · ' + item.title + ' · ' + item.label"
          @click="change({ action: 'remove', id: item.id })">
          <template v-if="item.excluded">恢复</template><X v-else />
        </button>
      </div>
      <button v-if="data.active" class="cal-link cal-danger" :disabled="busy" @click="confirm = true">撤销订阅链接</button>
    </template>
    <LoadingStatus v-if="busy" label="正在更新个人日历" />
    <p v-else-if="problem" role="alert">{{ problem }}</p>
  </ResourceModal>
</template>
