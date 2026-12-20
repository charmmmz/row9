<script setup lang="ts">
import { subtitle, title, type Film } from './api'

const props = defineProps<{
  film: Film
  logo?: HTMLImageElement | null
  compact?: boolean
}>()
const cached = !!props.logo
</script>

<template>
  <component :is="compact ? 'span' : 'div'" class="film-heading" :class="{ 'has-logo': logo !== null }">
    <em v-if="subtitle(film)" :aria-hidden="logo !== null">{{ subtitle(film) }}</em>
    <component :is="compact ? 'strong' : 'h2'">{{ title(film) }}</component>
    <img v-if="logo" class="fd-logo" :class="{ arriving: !cached }" :src="logo.src" alt="" />
  </component>
</template>

<style scoped>
/* Keep the accessible text title in the same slot while the logo is loading. */
.film-heading {
  position: relative;
  display: flow-root;
}
.fd-logo {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  object-fit: contain;
  object-position: left center;
  filter: drop-shadow(0 2px 4px #0008);
  pointer-events: none;
}
@media (prefers-reduced-motion: no-preference) {
  .fd-logo.arriving { animation: logo-arrive 140ms ease-out }
}
@keyframes logo-arrive { from { opacity: 0 } to { opacity: 1 } }
.film-heading.has-logo :is(h2, strong, em) { opacity: 0 }
.lib-title .fd-logo {
  inset: auto auto 6px 0;
  width: min(68%, 330px);
  height: clamp(50px, 13cqw, 68px);
  object-position: left bottom;
}
</style>
