<script setup lang="ts">
import { computed } from 'vue'
import { facts } from './api'
import { useFilmMedia } from './filmDetail'
import { editionFormats, listFormats } from './library'
import { episodeName, subtitleEdition, type Selected } from './subtitleCenter'
import LibraryCover from './LibraryCover.vue'

const props = defineProps<Selected>()
const media = useFilmMedia(props.film, computed(() => props.entry.season || 1))
const version = computed(() => subtitleEdition(props.entry, media.library.data.value))
const formats = computed(() => version.value ? editionFormats(version.value) : listFormats(props.entry.version))
const meta = computed(() => {
  const film = media.film.value
  const summary = props.entry.episode ? [film.year, episodeName(props.entry)] : facts(film).slice(0, 2)
  const { source, size } = props.entry.version
  return [...summary, source, size].filter(Boolean).join(' · ')
})
</script>

<template>
  <LibraryCover :media="media" :formats="formats" :meta="meta" />
</template>
