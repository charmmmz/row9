<script setup lang="ts">
import { onMounted, onUnmounted, ref, useId, watch } from 'vue'
import { ChevronDown } from '@lucide/vue'

const props = defineProps<{ text: string }>()
const id = useId()
const content = ref<HTMLElement>()
const expanded = ref(false)
const fullHeight = ref(0)
let observer: ResizeObserver | undefined

// Measure the unclipped text so resizing or a larger font can remove the control.
function measure() {
  const el = content.value
  if (!el?.clientWidth) return
  const height = el.getBoundingClientRect().height
  fullHeight.value = height > parseFloat(getComputedStyle(el).lineHeight) * 3 + 1 ? Math.ceil(height) : 0
  if (!fullHeight.value) expanded.value = false
}
watch(() => props.text, () => { expanded.value = false }, { flush: 'sync' })
onMounted(() => {
  observer = new ResizeObserver(measure)
  observer.observe(content.value!)
  measure()
})
onUnmounted(() => observer?.disconnect())
</script>

<template>
  <span class="title-box">
    <span :id="id" class="title-window" :style="{ maxHeight: expanded ? fullHeight + 'px' : undefined }">
      <span ref="content" class="title-text">{{ text }}<slot /></span>
    </span>
    <button v-if="fullHeight" type="button" class="inline-toggle" :aria-controls="id"
      :aria-label="expanded ? '收起标题' : '展开完整标题'" :aria-expanded="expanded" @click="expanded = !expanded">
      <ChevronDown aria-hidden="true" />
    </button>
  </span>
</template>

<style scoped>
.title-box { display: flex; align-items: flex-start; min-width: 0; }
.title-window { min-width: 0; overflow: clip; max-height: 3lh; transition: max-height var(--inline-motion); }
.title-text { display: block; overflow-wrap: anywhere; }
button { flex: none; width: 44px; height: 44px; color: inherit; }
svg { width: 18px; height: 18px; }
</style>
