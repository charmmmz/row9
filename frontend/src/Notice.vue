<script setup lang="ts">
import { RefreshCw } from '@lucide/vue'
import LoadingStatus from './LoadingStatus.vue'
defineProps<{ busy?: boolean; loadingLabel?: string; error?: Error | string | null; empty?: string; retryEmpty?: boolean }>()
defineEmits<{ retry: [] }>()
</script>
<template>
  <div v-if="busy" class="notice">
    <LoadingStatus :label="loadingLabel || '正在加载'" />
  </div>
  <div v-else class="notice" role="status">
    {{ (typeof error === 'string' ? error : error?.message) || empty || '暂无内容' }}
    <button v-if="error || retryEmpty" type="button" class="link" @click="$emit('retry')"><RefreshCw />刷新</button>
  </div>
</template>
