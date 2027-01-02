<script setup lang="ts">
import { computed, watch } from 'vue'
import { Heart, RefreshCw } from '@lucide/vue'
import type { Film } from './api'
import { bookmarkKey } from './discoverModel'
import { useDiscoverySettings } from './discoverySettings'

const props = defineProps<{ film: Film }>()
const { settings, busy, message, saved, toggle, retry, refreshing, error } = useDiscoverySettings()
watch(() => props.film.key, () => {
  message.value = ''
  if (!busy.value) void retry({ cancelRefetch: false })
}, { immediate: true })
const saveable = computed(() =>
  /^(?:local:[\w-]{1,100}|(?:MOV|TV):(?:BG:|DB:)?\d{1,16})$/.test(bookmarkKey(props.film)),
)
const favorite = computed(() => saved(props.film))
const unavailable = computed(() => settings.value?.favorites_error || error.value?.message)
const label = computed(() => unavailable.value ? '刷新收藏' : favorite.value ? '取消收藏' : '收藏')

async function activate() {
  if (busy.value || refreshing.value) return
  if (unavailable.value) {
    message.value = ''
    await retry()
    return
  }
  await toggle(props.film)
}
</script>

<template>
  <button v-if="saveable" type="button" class="fd-favorite"
    :aria-label="label" :title="label" :aria-pressed="unavailable ? undefined : favorite"
    :aria-busy="busy || refreshing || undefined" :disabled="busy || refreshing" @click="activate">
    <span aria-hidden="true">
      <RefreshCw v-if="unavailable" />
      <Heart v-else :fill="favorite ? 'currentColor' : 'transparent'" />
    </span>
    {{ unavailable ? '刷新收藏' : favorite ? '已收藏' : '收藏' }}
  </button>
  <span v-if="message || unavailable" class="fd-warning" role="alert">{{ message || unavailable }}</span>
</template>

<style scoped>
.fd-favorite[aria-busy=true]:disabled { cursor: progress; opacity: .8 }
@media (prefers-reduced-motion: no-preference) {
  html:not(.row9-reduce) .fd-favorite svg { transition: fill 130ms ease-out, color 130ms ease-out }
}
</style>
