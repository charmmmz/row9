<script setup lang="ts">
import { Captions, ChevronRight } from '@lucide/vue'
import { RouterLink } from 'vue-router'
import ProviderMark from './ProviderMark.vue'

defineProps<{ icon: string; title: string; detail: string; status?: string; to?: string }>()
</script>

<template>
  <component :is="to ? RouterLink : 'button'" v-bind="to ? { to } : { type: 'button' }" class="connection-row">
    <span class="mark" aria-hidden="true">
      <Captions v-if="icon === 'assrt'" />
      <ProviderMark v-else :name="icon" />
    </span>
    <span class="label">{{ title }}<span>{{ detail }}</span></span>
    <span class="state">{{ status }}</span>
    <ChevronRight class="next" aria-hidden="true" />
  </component>
</template>

<style scoped>
.connection-row {
  --provider-size: 21px;
  display: flex;
  align-items: center;
  gap: 12px;
  width: 100%;
  min-height: 72px;
  padding: 12px 0;
  text-align: left;
  border-bottom: 1px solid var(--line);
}
.mark {
  width: 38px;
  height: 38px;
  display: grid;
  place-items: center;
  flex: none;
  background: var(--wash);
  border-radius: 12px;
  color: var(--mark-ink);
}
.mark svg { width: 22px; height: 22px }
.label { flex: 1; min-width: 0; font-weight: 550; font-size: 16px; line-height: 1.35 }
.label span { display: block; font-size: 13px; margin-top: 3px; color: var(--quiet); font-weight: 400 }
.state { color: var(--quiet); font-size: 14px; max-width: 35%; text-align: right; overflow-wrap: anywhere }
.next { flex: none; width: 16px; height: 16px; color: var(--soft) }
.connection-row:hover .next, .connection-row:hover .label { color: var(--signal) }
@media(max-width: 480px) {
  .connection-row { min-height: 68px; gap: 10px }
  .mark { width: 35px; height: 35px }
  .next { margin-left: -5px }
}
</style>
