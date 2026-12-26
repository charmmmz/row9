<script setup lang="ts">
import { computed, nextTick, ref, useId, watch } from 'vue'
import { ArrowUpCircle, Ellipsis, Trash2 } from '@lucide/vue'
import { allowed, session, title, type Film } from './api'
import { type EditionTarget, upgradeLocation } from './library'
import type { Holdings } from './filmDetail'
import VersionRemoval from './VersionRemoval.vue'

const props = defineProps<{ film: Film; target: EditionTarget; stock: Holdings }>()
const emit = defineEmits<{ pin: []; removed: [refreshed: boolean] }>()
const server = computed(() => props.stock.media_server || props.stock.server)
const canRemove = computed(() => props.stock.can_delete_versions && session.admin &&
  allowed('媒体整理') && !!props.target.version.file)
const upgrade = computed(() => {
  const t = props.target
  if (!allowed('资源搜索') || t.film.tmdbid === 'local') return
  return upgradeLocation(t.film.type + ':' + t.film.tmdbid, t.season, t.episode, t.version)
})
const menuId = useId()
const trigger = ref<HTMLButtonElement>()
const popup = ref<HTMLDivElement>()
const open = ref(false)
const above = ref(false)
const removing = ref(false)
function close() {
  open.value = false
  trigger.value?.focus({ preventScroll: true })
}
function escape(event: KeyboardEvent) {
  if (!open.value) return
  event.stopPropagation()
  event.preventDefault()
  close()
}
function outside(event: Event) {
  const node = event.target as Node
  if (!trigger.value?.contains(node) && !popup.value?.contains(node)) open.value = false
}
function move(step: number) {
  open.value = true
  nextTick(() => {
    const options = popup.value?.querySelectorAll<HTMLElement>('a,button')
    if (!options?.length) return
    const current = Array.from(options).findIndex(el => el === document.activeElement)
    options[current < 0 ? (step > 0 ? 0 : options.length - 1) : (current + step + options.length) % options.length]?.focus()
  })
}
watch(server, () => { open.value = removing.value = false })
watch(open, (visible, _, clean) => {
  if (!visible) return
  const edge = trigger.value?.getBoundingClientRect().bottom || 0
  above.value = edge > window.innerHeight - 180 && edge > 210
  document.addEventListener('pointerdown', outside)
  document.addEventListener('focusin', outside)
  clean(() => {
    document.removeEventListener('pointerdown', outside)
    document.removeEventListener('focusin', outside)
  })
})
</script>
<template>
  <div v-if="upgrade || canRemove" class="edition-menu" @keydown.esc="escape"
    @keydown.down.prevent="move(1)" @keydown.up.prevent="move(-1)">
    <button ref="trigger" type="button" class="edition-trigger" aria-label="当前版本的更多操作"
      :aria-expanded="open" :aria-controls="menuId" @click="open = !open"><Ellipsis /></button>
    <div v-if="open" :id="menuId" ref="popup" class="edition-popup" :class="{ above }"
      role="group" aria-label="版本操作">
      <div class="edition-name">{{ target.version.file || target.version.size }}</div>
      <RouterLink v-if="upgrade" :to="upgrade" @click="open = false">升级此版本<ArrowUpCircle /></RouterLink>
      <button v-if="canRemove" type="button" @click="close(); emit('pin'); removing = true">删除此版本<Trash2 /></button>
    </div>
  </div>
  <VersionRemoval v-if="removing && canRemove && server" :target="target" :server="server"
    :title="title(film)" :poster="film.image" @close="removing = false" @removed="emit('removed', $event)" />
</template>
<style scoped>
.edition-menu { position: relative; flex: none; margin-left: auto; display: flex }
.edition-menu .edition-trigger { width: 44px; min-height: 44px; color: var(--ink); justify-content: center }
.edition-menu .edition-trigger svg { width: 32px; height: 32px; padding: 5px; background: var(--wash); border-radius: 50% }
.edition-menu .edition-trigger:is(:hover, [aria-expanded="true"]) svg { background: var(--ink); color: var(--paper) }
.edition-popup {
  position: absolute; z-index: 6; right: 4px; top: 100%; width: min(228px, 65vw);
  border-radius: 14px; background: var(--paper); color: var(--ink); border: 1px solid var(--line);
  padding: 5px; box-shadow: 0 8px 30px #0003;
}
.edition-popup.above { bottom: 100%; top: auto }
.edition-popup .edition-name { padding: 7px 10px 9px; color: var(--quiet); font-size: 12px; overflow-wrap: anywhere; line-height: 1.4; max-height: 65px; overflow: auto }
.edition-popup :is(a,button) { font-size: 14px; padding: 0 10px; font-weight: 500; text-decoration: none;
  display: flex; width: 100%; min-height: 44px; justify-content: space-between; align-items: center; border-radius: 9px; color: inherit }
.edition-menu .edition-popup button { color: light-dark(#ae2d1e, #ff8680) }
.edition-popup :is(a,button):hover { background: var(--wash) }
.edition-popup svg { width: 17px; height: 17px }
</style>
