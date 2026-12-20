<script setup lang="ts">
import { computed, ref } from 'vue'
import { subtitle, title, type Film } from './api'
import { titleLogo } from './artwork'

const props = defineProps<{
  film: Film
  logos: { local?: string; online?: string }
  compact?: boolean
}>()
const failed = ref(new Set<string>())
const source = computed(() => titleLogo(props.logos.local, props.logos.online, failed.value))
const loaded = ref('')
const ready = computed(() => !!source.value && source.value === loaded.value)
function logoResult(event: Event) {
  const image = event.currentTarget as HTMLImageElement
  const src = image.getAttribute('src')
  if (!src || src !== source.value) return
  if (event.type === 'load' && image.naturalWidth > image.naturalHeight) loaded.value = src
  else failed.value.add(src)
}
</script>

<template>
  <component :is="compact ? 'span' : 'div'" class="film-heading" :class="{ 'has-logo': ready }">
    <em v-if="subtitle(film)" :aria-hidden="ready">{{ subtitle(film) }}</em>
    <component :is="compact ? 'strong' : 'h2'">{{ title(film) }}</component>
    <img v-if="source" :key="source" class="fd-logo" :src="source" alt="" decoding="async"
      @load="logoResult" @error="logoResult" />
  </component>
</template>

<style scoped>
/* The text still sizes the cover and supplies its accessible name. */
.film-heading {
  position: relative;
  display: flow-root;
}
.fd-logo {
  position: absolute;
  inset: auto auto 10px 0;
  width: min(68%, 330px);
  height: clamp(58px, 17cqw, 84px);
  object-fit: contain;
  object-position: left bottom;
  filter: drop-shadow(0 2px 4px #0008);
  visibility: hidden;
  pointer-events: none;
}
.has-logo .fd-logo { visibility: visible }
.film-heading.has-logo :is(h2, strong, em) { opacity: 0 }
.fd-split .fd-logo {
  width: min(78%, 350px);
  filter: drop-shadow(0 1px 1px light-dark(#000b, #0005)) drop-shadow(0 2px 5px #0007);
}
.lib-title .fd-logo {
  bottom: 6px;
  height: clamp(50px, 13cqw, 68px);
}
</style>
