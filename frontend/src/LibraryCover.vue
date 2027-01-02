<script setup lang="ts">
import { computed } from 'vue'
import { title } from './api'
import { ChevronRight } from '@lucide/vue'
import { useLibraryBackdrop } from './artwork'
import type { useFilmMedia } from './filmDetail'
import type { ListFormats } from './library'
import FilmHeading from './FilmHeading.vue'
import FilmListFormats from './FilmListFormats.vue'
import FramedStill from './FramedStill.vue'
import Poster from './Poster.vue'

const props = defineProps<{
  media: ReturnType<typeof useFilmMedia>
  meta: string
  formats?: ListFormats
  onOverview?: () => void
  onGuide?: () => void
}>()
const { seed, film, logo, info, library, metadata } = props.media
const catalog = info.data
const { art, reject } = useLibraryBackdrop(seed, catalog,
  computed(() => metadata.value?.backdrop), library.isFetching)
const showPoster = computed(() => !art.value && !!(film.value.image || catalog.value?.image)
  && !info.isLoading.value && !library.isFetching.value)
</script>

<template>
  <div class="lib-still" :class="{ blurred: showPoster }">
    <FramedStill v-if="art" :key="art" class="lib-scenery" :src="art" mode="cover" @error="reject" />
    <div v-else-if="showPoster" class="lib-scenery"><Poster :src="film.image" :fallback="catalog?.image" /></div>
    <slot />
    <component
      :is="onOverview ? 'button' : 'div'"
      class="lib-title"
      :aria-label="onOverview ? title(film) + '，查看详情' : undefined"
      :onClick="onOverview"
    >
      <span v-if="showPoster" class="lib-mini"><Poster :src="film.image" :fallback="catalog?.image" /></span>
      <span class="lib-heading">
        <FilmHeading compact :film="film" :logo="logo"
          :role="onOverview ? undefined : 'heading'" :aria-level="onOverview ? undefined : 2" />
        <small>{{ meta }}</small>
      </span>
    </component>
    <component
      v-if="formats"
      :is="onGuide ? 'button' : 'div'"
      class="lib-rail"
      :aria-label="onGuide ? '查看影音规格图例' : undefined"
      :onClick="onGuide"
    >
      <FilmListFormats :formats="formats" detail />
      <ChevronRight v-if="onGuide" />
    </component>
  </div>
</template>
