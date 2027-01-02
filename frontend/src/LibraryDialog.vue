<script setup lang="ts">
import { onMounted, onBeforeUnmount, ref, nextTick } from 'vue'
import { X } from '@lucide/vue'
const props = defineProps<{ title: string; anchor?: { x: number; y: number }; motion: boolean }>()
const emit = defineEmits<{ close: [] }>()
const el = ref<HTMLDialogElement>()
// The release of the long press may be retargeted to the newly opened dialog.
// Require the next pointer activation to have started inside this dialog.
let pressed = false
function acceptClick(event: MouseEvent) {
  if (props.anchor && event.detail && !pressed) {
    event.preventDefault()
    event.stopImmediatePropagation()
  }
  pressed = false
}
function position() {
  const dialog = el.value
  if (!dialog || !props.anchor) return
  if (window.innerWidth <= 800) {
    dialog.style.removeProperty('left')
    dialog.style.removeProperty('top')
    return
  }
  const { x, y } = props.anchor
  dialog.style.left = Math.max(10, Math.min(x - 16, window.innerWidth - dialog.offsetWidth - 14)) + 'px'
  dialog.style.top = Math.max(10, Math.min(y + 5, window.innerHeight - dialog.offsetHeight - 14)) + 'px'
}
function close() {
  emit('close')
}
onMounted(async () => {
  el.value?.showModal()
  position()
  window.addEventListener('resize', position)
  await nextTick()
  el.value
    ?.querySelector<HTMLElement>(props.anchor ? '.lib-action' : '.lib-icon')
    ?.focus({ preventScroll: true })
})
onBeforeUnmount(() => {
  window.removeEventListener('resize', position)
  el.value?.close()
})
</script>
<template>
  <dialog
    ref="el"
    :aria-label="title"
    class="lib-dialog"
    :class="{ 'lib-anchored': anchor, 'lib-reduce': !motion }"
    @pointerdown.capture="pressed = true"
    @click.capture="acceptClick"
    @cancel.prevent="close"
    @click.self="close"
    @keydown.stop
  >
    <div class="lib-dialog-content">
      <header class="lib-flex">
        <h2>{{ title }}</h2>
        <button class="lib-icon" aria-label="关闭" @click="close"><X /></button>
      </header>
      <slot />
    </div>
  </dialog>
</template>
