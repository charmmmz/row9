<script setup lang="ts">
import { ref } from 'vue'
import { useQuery, useQueryClient } from '@tanstack/vue-query'
import { request, session } from './api'
import DoubanConnection from './DoubanConnection.vue'
import LoadingStatus from './LoadingStatus.vue'

type Preferences = { bound: boolean; enabled: boolean }
const cache = useQueryClient()
const queryKey = ['watched-preferences']
const { data, isPending, refetch } = useQuery({
  queryKey,
  queryFn: ({ signal }) => request<Preferences>('activity/watched', signal),
  staleTime: 0,
  retry: false,
})
const saving = ref(false)
const error = ref('')
async function toggle() {
  if (saving.value || !data.value?.bound) return
  saving.value = true
  error.value = ''
  try {
    const next = await request<Preferences>('activity/watched', undefined, { enabled: !data.value.enabled })
    await cache.cancelQueries({ queryKey })
    cache.setQueryData(queryKey, next)
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <LoadingStatus v-if="isPending" label="正在读取观影设置" />
  <template v-else-if="data">
    <button class="r9-entry" role="switch" :aria-checked="data.enabled"
      :disabled="!data.bound || saving" @click="toggle">
      电影看完后记录动态
      <small v-if="saving">保存中…</small>
      <span class="switch" />
    </button>
    <p v-if="data.bound">仅记录开启后看完的电影。关闭后保留已有动态。</p>
    <p v-else>请先绑定并启用观看账号。</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <RouterLink v-if="data.bound && session.personalDouban" class="link" to="/settings?section=connections">
      豆瓣想看与个人评分
    </RouterLink>
    <template v-else-if="data.bound && session.movieTickets">
      <h3>豆瓣评分</h3>
      <DoubanConnection settings />
    </template>
  </template>
  <button v-else class="link" @click="refetch()">观影设置读取失败，重试</button>
</template>

<style scoped>
.switch { margin-left: auto; }
p { color: var(--quiet); font-size: 14px; line-height: 1.7; margin-top: 12px; }
</style>
