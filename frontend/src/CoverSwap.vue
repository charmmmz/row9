<script setup lang="ts" generic="T">
import { computed, ref, shallowRef, watch } from 'vue'

// Keep the last complete card mounted while its successor prepares. Old
// controls are inert. The actual task body stays outside the transition.
const props = defineProps<{ identity: string; card: T; waitImage: boolean; waitTitle: boolean }>()
type Frame = { key: string; card: T }
const target = computed(() => ({ key: props.identity, card: props.card }))
const shown = shallowRef<Frame>(target.value)
const switching = computed(() => shown.value.key !== props.identity)
const layers = computed(() => switching.value ? [shown.value, target.value] : [target.value])
const stalled = ref('')
let image = false
let title = false
function ready(key: string, part: 'image' | 'title') {
  if (key !== props.identity) return
  if (part === 'image') {
    image = true
    stalled.value = ''
  } else title = true
  if (image && title) shown.value = target.value
}
watch(() => props.identity, (key, previous, cleanup) => {
  // Back to the still-visible card before the other one finished loading.
  if (previous !== undefined && !switching.value) return
  image = !props.waitImage
  title = !props.waitTitle
  if (!switching.value || (image && title)) shown.value = target.value
  if (image && title) return
  // Bound the hold time even if neither rendition loads.
  const timer = window.setTimeout(() => {
    if (!image) stalled.value = key
    shown.value = target.value
  }, 450)
  cleanup(() => clearTimeout(timer))
}, { immediate: true })
watch(target, frame => {
  if (shown.value.key === frame.key) shown.value = frame
})
</script>

<template>
  <TransitionGroup name="cover" tag="div" class="cover-stage" @before-leave="el => el.setAttribute('inert', '')">
    <div v-for="frame in layers" :key="frame.key" class="cover-layer"
      :class="{ preparing: switching && frame.key === identity }"
      :inert="switching" :aria-hidden="frame.key !== identity || undefined">
      <slot :card="frame.card" :switching="switching" :stalled="stalled === frame.key"
        :imageReady="() => ready(frame.key, 'image')"
        :titleReady="() => ready(frame.key, 'title')" />
    </div>
  </TransitionGroup>
</template>

<style scoped>
.cover-stage { position: relative; isolation: isolate }
.cover-layer { position: relative }
.preparing, .cover-leave-active { position: absolute; inset: 0 }
.preparing { visibility: hidden; pointer-events: none }
/* Fade an opaque old card off the new one. Fading both would flash the page background. */
.cover-leave-active:not(.preparing) {
  pointer-events: none;
  z-index: 1;
  transition: opacity var(--switch-motion);
}
.cover-leave-to { opacity: 0 }
.cover-layer :deep(.fd-logo.arriving) { animation: none }
</style>
