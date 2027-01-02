<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { ArrowLeft, ArrowRight } from '@lucide/vue'
import { badge, progress, title, type Film, type Section } from './api'
import { useReducedMotion } from './motion'
import Poster from './Poster.vue'
import FilmCollection from './FilmCollection.vue'
import DiscoverSectionLink from './DiscoverSectionLink.vue'

const props = defineProps<{ section: Section; list: boolean; offset?: number }>()
const emit = defineEmits<{ details: [film: Film]; leave: [offset: number] }>()
const selected = defineModel<string>('selected', { default: '' })
const summary = (film: Film) => [film.year, props.section.id === 'saved' ? (film.type === 'TV' ? '剧集' : '电影') : badge(film)]
  .filter(Boolean).join(' · ')
function listSummary(film: Film) {
  if (props.section.id !== 'trending') return summary(film)
  return [film.year, film.local && (film.progress_percent ?? 0) <= 0 && '已入库'].filter(Boolean).join(' · ')
}
const rail = ref<HTMLElement>()
const reduced = useReducedMotion()
let destination: number | undefined
const canBack = ref(false)
const canForward = ref(false)
// Scroll offsets can be fractional even when the viewport width is an integer.
const tolerance = 1

function updateEdges() {
  const el = rail.value
  if (!el) return
  if (destination !== undefined && Math.abs(el.scrollLeft - destination) <= tolerance) destination = undefined
  canBack.value = el.scrollLeft > tolerance
  canForward.value = el.scrollWidth - el.clientWidth - el.scrollLeft > tolerance
}

const resize = new ResizeObserver(updateEdges)
onMounted(() => {
  if (props.offset && !props.list) rail.value?.scrollTo({ left: props.offset, behavior: 'instant' })
  resize.observe(rail.value!)
  updateEdges()
})
onBeforeUnmount(() => {
  if (rail.value && !props.list) emit('leave', rail.value.scrollLeft)
  resize.disconnect()
})
watch([() => props.section.items.length, () => props.list], () => {
  destination = undefined
  updateEdges()
}, { flush: 'post' })
watch(reduced, enabled => {
  if (!enabled || destination === undefined) return
  rail.value?.scrollTo({ left: destination, behavior: 'instant' })
  destination = undefined
})

function turnPage(direction: -1 | 1) {
  const el = rail.value
  if (!el || el.children.length < 2) return
  const cards = Array.from(el.children, (card) => card.getBoundingClientRect())
  const start = cards[0].left
  const end = el.scrollWidth - el.clientWidth
  // Count full posters only. On phones the next cover peeks into view.
  const pageSize = Math.max(
    1,
    cards.filter((card) => card.right - start <= el.clientWidth + tolerance).length,
  )
  const stops = [0]
  for (let i = pageSize; i < cards.length; i += pageSize) {
    const left = cards[i].left - start
    if (left >= end - tolerance) break
    stops.push(left)
  }
  stops.push(end)
  if (direction < 0) stops.reverse()
  // A quick second press advances from the requested page, not a frame midway there.
  const origin = destination ?? el.scrollLeft
  const left = stops.find((offset) => (offset - origin) * direction > tolerance)
  if (left === undefined) return
  const instant = reduced.value || destination !== undefined
  destination = instant ? undefined : left
  el.scrollTo({ left, behavior: instant ? 'instant' : 'smooth' })
}

function focusPoster(index: number) {
  destination = undefined
  const card = rail.value?.children[index]
  if (card instanceof HTMLButtonElement) card.focus()
}
</script>

<template>
  <section class="recents" :aria-label="section.title">
    <div class="block-title">
      <h2><DiscoverSectionLink :section="section" /></h2>
      <small v-if="section.subtitle" class="related-title" :title="section.subtitle">
        {{ section.subtitle }}
      </small>
      <span class="shelf-tools">
        <slot />
        <template v-if="!list && (canBack || canForward)">
          <button class="small" aria-label="向前浏览" :disabled="!canBack" @click="turnPage(-1)">
            <ArrowLeft />
          </button>
          <button class="small" aria-label="向后浏览" :disabled="!canForward" @click="turnPage(1)">
            <ArrowRight />
          </button>
        </template>
      </span>
    </div>
    <FilmCollection v-if="list" v-model:selected="selected" :items="section.items" list continuous
      :summary="listSummary" :inline-progress="section.id === 'trending'" @details="emit('details', $event)" />
    <div v-show="!list" ref="rail" class="rail" :class="{ resume: section.id === 'continue' }" @scroll.passive="updateEdges"
      @pointerdown="destination = undefined" @wheel.passive="destination = undefined" @scrollend="destination = undefined">
      <button
        class="tile"
        v-for="(film, i) in section.items"
        :key="film.key"
        @click="selected = film.key; emit('details', film)"
        @keydown.left.exact.prevent="focusPoster(i - 1)"
        @keydown.right.exact.prevent="focusPoster(i + 1)"
      >
        <span class="cover">
          <Poster :src="film.image" />
          <span v-if="film.progress_percent" class="progress">
            <i :style="{ width: progress(film.progress_percent) + '%' }"></i>
          </span>
        </span>
        <span>
          <strong>{{ title(film) }}</strong>
          <small>{{ summary(film) }}</small>
        </span>
      </button>
    </div>
  </section>
</template>
