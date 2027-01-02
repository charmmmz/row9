<script setup lang="ts">
import { ref } from 'vue'
import { useQueue } from './queue'
import LoadingStatus from './LoadingStatus.vue'

const { query } = useQueue()
// Background polling must not make the retry button blink every three seconds.
const retrying = ref(false)
async function retry() {
  if (retrying.value) return
  retrying.value = true
  try {
    await query.refetch({ cancelRefetch: false })
  } finally {
    retrying.value = false
  }
}
</script>

<template>
  <div class="dq-rates">
    <LoadingStatus v-if="retrying" label="正在读取下载队列" />
    <template v-else>
      <span role="alert">{{ query.error.value?.message }}</span>
      <button class="link" @click="retry">重试</button>
    </template>
  </div>
</template>
