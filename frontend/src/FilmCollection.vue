<script setup lang="ts" generic="T extends Film">
import type { Film } from './api'
import FilmEntry from './FilmEntry.vue'

const props = defineProps<{
  items: T[]
  list: boolean
  direct?: boolean
  yearOnly?: boolean
  inlineProgress?: boolean
  continuous?: boolean
  ranked?: boolean
  offset?: number
  identify?: (film: T) => string
  summary?: (film: T) => string
}>()
const emit = defineEmits<{ details: [film: T]; select: [film: T] }>()
const selected = defineModel<string>('selected', { default: '' })
const key = (film: T) => props.identify?.(film) || film.key
function select(film: T) {
  const open = props.direct || !props.list || selected.value === key(film)
  selected.value = key(film)
  emit('select', film)
  if (open) emit('details', film)
}
</script>

<template>
  <div class="film-collection" :class="{ 'film-cards': !list, 'year-cards': yearOnly && !list }">
    <FilmEntry v-for="(film, i) in items" :key="key(film)"
      :film="film" :data-collection-key="key(film)" :number="i + 1 + (offset || 0)"
      :active="(!list || !direct) && selected === key(film)" :direct="direct"
      :cards="!list" :year-only="yearOnly" :summary="summary?.(film)" :inline-progress="inlineProgress"
      :ranked="ranked" :continuous="continuous" @click="select(film)">
      <template v-if="$slots.actions" #actions><slot name="actions" :film="film" /></template>
    </FilmEntry>
  </div>
</template>

<style scoped>
.film-cards.year-cards {
  grid-template-columns: repeat(var(--poster-columns, 3), minmax(0, 1fr));
  gap: 20px clamp(10px, 2.65cqw, 19px);
}
</style>
