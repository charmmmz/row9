<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, useId, watch } from 'vue'
import { ChevronDown } from '@lucide/vue'
import { prefersReducedMotion } from './motion'

const props = defineProps<{ text: string }>()
const id = useId()
const ruler = ref<HTMLParagraphElement>()
const toggle = ref<HTMLButtonElement>()
const expanded = ref(false)
const closing = ref(false)
const preview = ref('')
const fullHeight = ref(0)
const shortHeight = ref(0)
let observer: ResizeObserver | undefined

// Measure with the real font and reserve room for the toggle only on the last line.
function measure() {
  const node = ruler.value
  if (!node?.clientWidth || !toggle.value) return
  const limit = parseFloat(getComputedStyle(node).lineHeight) * 3 + 0.5
  node.textContent = props.text
  if (node.getBoundingClientRect().height <= limit) {
    preview.value = ''
    expanded.value = false
    return
  }
  const space = document.createElement('span')
  space.style.cssText = 'display:inline-block;width:' + (toggle.value.offsetWidth + 6) + 'px'
  const height = (text: string) => {
    node.replaceChildren(text, space)
    return node.getBoundingClientRect().height
  }
  fullHeight.value = height(props.text)
  const chars = Array.from(props.text)
  const snippet = (n: number) => chars.slice(0, n).join('').replace(/[\s，、。；：《]+$/u, '') + '…'
  let low = 0, high = chars.length
  while (high - low > 1) {
    const mid = Math.floor((low + high) / 2)
    if (height(snippet(mid)) <= limit) low = mid
    else high = mid
  }
  preview.value = snippet(low)
  shortHeight.value = height(preview.value)
}
function toggleText() {
  closing.value = expanded.value && !prefersReducedMotion()
  expanded.value = !expanded.value
}
onMounted(() => {
  observer = new ResizeObserver(measure)
  observer.observe(ruler.value!)
  observer.observe(toggle.value!)
  measure()
})
watch(() => props.text, measure, { flush: 'post' })
onBeforeUnmount(() => observer?.disconnect())
</script>

<template>
  <div class="biography">
    <p ref="ruler" aria-hidden="true" class="measure"></p>
    <p :id="id" class="clip" :style="{ height: preview ? (expanded ? fullHeight : shortHeight) + 'px' : undefined }"
      @transitionend="closing = false" @transitioncancel="closing = false">
      {{ expanded || closing || !preview ? text : preview }}
    </p>
    <button ref="toggle" class="inline-toggle" :style="{ visibility: preview ? 'visible' : 'hidden' }"
      :aria-controls="id" :aria-expanded="expanded" :aria-label="expanded ? '收起简介' : '展开简介'"
      @click="toggleText">
      {{ expanded ? '收起' : '展开' }}<ChevronDown />
    </button>
  </div>
</template>

<style scoped>
.biography { position: relative; margin-bottom: 18px; color: var(--quiet); font: inherit; line-height: 1.72; }
p { margin: 0; font: inherit; overflow-wrap: anywhere; white-space: pre-line; }
.measure { visibility: hidden; position: absolute; inset: 0 0 auto; pointer-events: none; }
.clip { overflow: clip; transition: height var(--inline-motion); }
button {
  position: absolute;
  bottom: 0;
  right: 0;
  gap: 3px;
  height: 24px;
  padding-left: 5px;
  background: var(--panel);
  color: var(--signal);
  font-size: 13px;
  font-weight: 500;
}
button::after { content: ''; position: absolute; inset: -9px -6px -9px 0; }
svg { width: 14px; height: 14px; }
</style>
