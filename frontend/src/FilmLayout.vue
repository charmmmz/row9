<script setup lang="ts">
import { Grid2X2, List } from '@lucide/vue'
import { nextTick } from 'vue'
defineProps<{ showBoth?: boolean }>()
const list = defineModel<boolean>({ required: true })

async function choose(next: boolean, event: MouseEvent) {
  const trigger = event.currentTarget as HTMLButtonElement
  const focused = trigger === document.activeElement
  list.value = next
  await nextTick()
  // The narrow layout only shows the other view's button.
  if (focused && !trigger.getClientRects().length) {
    const alternate = trigger.parentElement?.querySelector<HTMLButtonElement>('button[aria-pressed="false"]')
    alternate?.focus({ preventScroll: true })
  }
}
</script>

<template>
  <span class="film-layout" :class="{ paired: showBoth }" role="group" aria-label="浏览方式">
    <button type="button" aria-label="海报墙" title="海报卡片" :aria-pressed="!list" @click="choose(false, $event)"><Grid2X2 /></button>
    <button type="button" aria-label="列表" title="长条片单" :aria-pressed="list" @click="choose(true, $event)"><List /></button>
  </span>
</template>

<style scoped>
.film-layout {
  display: inline-flex;
  flex: none;
  position: relative;
  isolation: isolate;
  padding: 3px;
  gap: 2px;
  background: var(--wash);
  border-radius: 24px;
}
.film-layout::before {
  content: '';
  z-index: -1;
  position: absolute;
  inset: 3px auto 3px 3px;
  width: calc(50% - 4px);
  background: var(--ink);
  border-radius: 20px;
  transition: transform var(--switch-motion);
}
.film-layout:has(> button:last-child[aria-pressed=true])::before { transform: translateX(calc(100% + 2px)) }
.film-layout button {
  min-height: 34px;
  width: 38px;
  border-radius: 20px;
  color: var(--quiet);
}
.film-layout button[aria-pressed=true] { color: var(--paper) }
.film-layout button:hover:not([aria-pressed=true]) { color: var(--signal) }
.film-layout button svg { width: 17px; height: 17px }
@media (pointer: coarse) {
  .film-layout button { min-width: 40px; min-height: 44px }
}
@media (max-width: 550px) {
  .film-layout:not(.paired) { padding: 0; background: none }
  .film-layout:not(.paired)::before { display: none }
  .film-layout:not(.paired) button { width: 42px; height: 44px; color: var(--ink) }
  .film-layout:not(.paired) button[aria-pressed=true] { display: none }
  .film-layout:not(.paired) button svg { width: 19px; height: 19px }
}
</style>
<style>
.film-cards {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(min(100%, 154px), 1fr));
  gap: 24px 16px;
  align-items: start;
}
@media (max-width: 550px) {
  .film-cards { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 20px 12px }
}
</style>
