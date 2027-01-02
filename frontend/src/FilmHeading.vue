<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { subtitle, title, type Film } from './api'

const props = defineProps<{
  film: Film
  logo?: HTMLImageElement | null
  compact?: boolean
}>()
const cached = !!props.logo
const failed = ref('')
const showLogo = computed(() => props.logo !== null && failed.value !== props.logo?.src)
const name = computed(() => title(props.film) || '')
const heading = ref<HTMLElement>()
const emit = defineEmits<{ clipped: [value: boolean] }>()
function measure() {
  const node = heading.value
  if (!props.compact && node) emit('clipped', node.scrollHeight > node.clientHeight + 1)
}
let observer: ResizeObserver | undefined
onMounted(() => {
  if (props.compact || !heading.value) return
  observer = new ResizeObserver(measure)
  observer.observe(heading.value)
})
watch([name, showLogo], measure, { flush: 'post' })
onBeforeUnmount(() => observer?.disconnect())
</script>

<template>
  <component :is="compact ? 'span' : 'div'" class="film-heading" :title="name"
    :class="{ 'has-logo': showLogo, 'long-name': name.length > 12 }">
    <em v-if="subtitle(film)" :aria-hidden="showLogo">{{ subtitle(film) }}</em>
    <component :is="compact ? 'strong' : 'h2'" ref="heading">{{ name }}</component>
    <img v-if="logo && showLogo" :key="logo.src" class="fd-logo" :class="{ arriving: !cached }"
      :src="logo.src" alt="" @error="failed = ($event.target as HTMLImageElement).src" />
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
