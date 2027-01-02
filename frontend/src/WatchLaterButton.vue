<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { Check, CircleCheck, CirclePlay, ListPlus, Plus, RefreshCw } from '@lucide/vue'
import type { Film } from './api'
import { useWatchLater } from './watchLater'
import { addRequest, modes, queuedFor, type WatchPanel } from './watchLaterModel'
import WatchLaterDialog from './WatchLaterDialog.vue'

const props = defineProps<{ film: Film; season?: number; number?: number; placement?: 'tonight' | 'festival' }>()
const { state, busy, submit, refresh, error, readError, loading } = useWatchLater()
const entries = computed(() => (state.value?.enabled ? queuedFor(state.value.items, props.film) : []))
const playing = computed(() => !!props.film.progress_percent && props.film.type !== 'TV')
const label = computed(() =>
  readError.value ? '刷新待播' : entries.value.length ? (props.placement ? '已加入待播' : '已加入')
    : playing.value ? '续播中' : props.placement ? '加入待播' : '待播',
)
const hint = computed(() => {
  if (readError.value) return '刷新待播'
  if (!props.film.item_id) return '请从片库选择具体版本'
  if (entries.value.length) return '管理待播'
  if (playing.value) return '已在继续观看中'
  if (!state.value?.enabled) return '查看待播设置'
  return '加入待播 · ' + modes[state.value.mode]
})
const panel = ref<{ start: WatchPanel; revision: string }>()
let held: ReturnType<typeof setTimeout> | undefined
let suppress = 0
let point: { x: number; y: number } | undefined
function cancelPress() {
  clearTimeout(held)
  point = undefined
}
function show(start: WatchPanel) {
  const before = state.value
  if (busy.value || panel.value) return
  if (!before) {
    if (readError.value) void refresh()
    return
  }
  if (!props.film.item_id) {
    error.value = hint.value
    return
  }
  error.value = ''
  panel.value = { start, revision: before.revision }
}
function openOnce() {
  cancelPress()
  show(entries.value.length ? 'manage' : 'once')
}
function hold(e: PointerEvent) {
  if (e.button !== 0 || !e.isPrimary || e.pointerType === 'mouse') return
  cancelPress()
  point = { x: e.clientX, y: e.clientY }
  held = setTimeout(() => {
    suppress = Date.now() + 800
    openOnce()
  }, 500)
}
function move(e: PointerEvent) {
  if (point && Math.hypot(e.clientX - point.x, e.clientY - point.y) > 10) cancelPress()
}
function keyboard(e: KeyboardEvent) {
  if ((e.key === 'F10' && e.shiftKey) || e.key === 'ContextMenu') {
    e.preventDefault()
    e.stopPropagation()
    openOnce()
  }
}
async function activate() {
  cancelPress()
  if (Date.now() < suppress || busy.value || panel.value) return
  const before = state.value
  if (readError.value) {
    await refresh()
    return
  }
  if (!before) return
  if (entries.value.length) {
    show('manage')
    return
  }
  if (
    !props.film.item_id ||
    !before.enabled ||
    playing.value ||
    (before.mode === 'plugin' && !before.available)
  ) {
    show('once')
    return
  }
  if (before.mode === 'plugin' && props.film.type === 'TV') {
    show('episode')
    return
  }
  const change = addRequest(props.film, before.mode)
  if (change) await submit(change, before.revision)
}
watch(
  () => props.film.item_id,
  () => {
    cancelPress()
    error.value = ''
    panel.value = undefined
  },
)
onBeforeUnmount(cancelPress)
</script>

<template>
  <button
    type="button"
    class="film-queue"
    :title="hint"
    :aria-label="entries.length ? '已加入待播' : label"
    :aria-description="readError ? undefined : hint"
    :aria-pressed="state ? !!entries.length : undefined"
    :aria-busy="busy || (!state && loading) || undefined"
    :aria-expanded="panel ? true : undefined"
    :disabled="busy || (!state && loading)"
    aria-keyshortcuts="Shift+F10"
    @click.stop="activate"
    @contextmenu.stop.prevent="openOnce"
    @pointerdown="hold"
    @pointermove="move"
    @pointerup="cancelPress"
    @pointercancel="cancelPress"
    @pointerleave="cancelPress"
    @keydown="keyboard"
  >
    <RefreshCw v-if="readError" aria-hidden="true" />
    <Check v-else-if="placement && entries.length" aria-hidden="true" />
    <CircleCheck v-else-if="entries.length" aria-hidden="true" />
    <CirclePlay v-else-if="playing" aria-hidden="true" />
    <Plus v-else-if="placement" aria-hidden="true" />
    <ListPlus v-else aria-hidden="true" />
    {{ placement === 'festival' && !readError && !playing ? (entries.length ? '已待播' : '待播') : label }}
  </button>
  <span v-if="!panel && (error || readError)" class="fd-warning" role="alert">{{ error || readError?.message }}</span>
  <WatchLaterDialog
    v-if="panel"
    v-bind="panel"
    :film="film"
    :season="season"
    :number="number"
    @close="panel = undefined"
  />
</template>

<style scoped>
.film-queue {
  -webkit-touch-callout: none;
  -webkit-user-select: none;
  user-select: none;
}
.film-queue[aria-busy=true]:disabled { cursor: progress; opacity: .8 }
</style>
