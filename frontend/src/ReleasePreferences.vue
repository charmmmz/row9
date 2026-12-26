<script setup lang="ts">
import { ref } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { request } from './api'
import LoadingStatus from './LoadingStatus.vue'

const labels = { MOV: '电影数字发行', TV: '剧集新季开播' }
type Kind = keyof typeof labels
type Preferences = Record<Kind, boolean>
const cache = useQueryClient()
const queryKey = ['release-preferences']
const { data, isPending, refetch } = useQuery({
  queryKey,
  queryFn: ({ signal }) => request<Preferences>('activity/releases', signal),
  retry: false,
})
const saving = ref<Kind>()
const failure = ref('')
async function toggle(kind: Kind) {
  if (saving.value || !data.value) return
  saving.value = kind
  failure.value = ''
  try {
    const next = await request<Preferences>('activity/releases', undefined, { [kind]: !data.value[kind] })
    await cache.cancelQueries({ queryKey })
    cache.setQueryData(queryKey, next)
    void cache.invalidateQueries({ queryKey: ['activity'] })
    void cache.invalidateQueries({ queryKey: ['activityCount'] })
  } catch (error) {
    failure.value = (error as Error).message
  } finally {
    saving.value = undefined
  }
}
</script>

<template>
  <h3>热门上线提醒</h3>
  <LoadingStatus v-if="isPending" label="正在读取提醒设置" />
  <template v-else-if="data">
    <button v-for="(label, kind) in labels" :key="kind" class="r9-entry" role="switch"
      :aria-checked="data[kind]" :disabled="!!saving" @click="toggle(kind)">
      {{ label }}<small v-if="saving === kind">保存中…</small><span class="switch" />
    </button>
    <p>仅在「动态」显示，每天最多 3 部，保留 7 天。</p>
    <p v-if="failure" role="alert">{{ failure }}</p>
  </template>
  <button v-else class="link" @click="refetch()">提醒设置读取失败，重试</button>
</template>

<style scoped>
.switch { margin-left: auto; }
p { color: var(--quiet); font-size: 14px; line-height: 1.7; margin-top: 12px; }
</style>
