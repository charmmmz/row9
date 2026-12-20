<script setup lang="ts">
import { computed, ref } from 'vue'
import { previewBackdrop } from './artwork'
import type { Film } from './api'
import FramedStill from './FramedStill.vue'
import Poster from './Poster.vue'

const props = defineProps<{ film: Film; featured?: boolean; active?: boolean }>()
const src = computed(() => previewBackdrop(props.film))
const failed = ref('')
</script>

<template>
  <span class="discover-still" aria-hidden="true">
    <FramedStill v-if="src && src !== failed" :src="src" :mode="featured ? 'lineup' : 'cover'"
      :priority="active ? 'high' : 'low'" @error="failed = $event" />
    <Poster v-else class="still-poster" :src="film.image" />
  </span>
</template>

<style scoped>
.discover-still {
  position: absolute;
  inset: 0;
  overflow: hidden;
  pointer-events: none;
  background: radial-gradient(ellipse at 76% 24%, #56636a, #1b232a 85%);
}
.still-poster { position: absolute; right: 8%; top: 5%; height: 90%; aspect-ratio: 2/3; border-radius: 4px }
.still-poster.placeholder { display: none }
</style>
