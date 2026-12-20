<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { Film as FilmIcon } from '@lucide/vue'
import { imageUrl } from './api'
const props = defineProps<{ src?: string; fallback?: string }>()
const failed = ref(new Set<string>())
const url = computed(() => [imageUrl(props.src), imageUrl(props.fallback)].find(u => u && !failed.value.has(u)))
watch(() => props.src, () => failed.value.clear())
</script>
<template>
  <img v-if="url" :key="url" alt="" :src="url" loading="lazy" @error="failed.add(url)" />
  <span v-else class="placeholder" aria-hidden="true"><FilmIcon /></span>
</template>
