<script setup lang="ts" generic="T">
import { ref, watchEffect } from 'vue'

// The parent keys this component by artwork identity. A new selection owns the
// title and actions immediately. Only the fallback image waits for a slow load.
const props = defineProps<{ card: T; waitImage: boolean }>()
const loaded = ref(false)
const stalled = ref(false)
function imageReady() {
  loaded.value = true
  stalled.value = false
}
watchEffect(cleanup => {
  if (!props.waitImage || loaded.value) return
  const timer = window.setTimeout(() => { stalled.value = true }, 450)
  cleanup(() => clearTimeout(timer))
})
</script>

<template>
  <div class="cover-stage">
    <slot :card="card" :stalled="stalled" :imageReady="imageReady" />
  </div>
</template>

<style scoped>
.cover-stage { position: relative; isolation: isolate }
.cover-stage :deep(.fd-logo.arriving) { animation: none }
</style>
