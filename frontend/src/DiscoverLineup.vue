<script setup lang="ts">
import FilmEntry from './FilmEntry.vue'
import FilmLayout from './FilmLayout.vue'
import DiscoverSpotlight from './DiscoverSpotlight.vue'
import { useFilmLayout } from './filmLayout'
import { computed, nextTick, onMounted, onUnmounted, ref } from 'vue'
import { ChevronLeft, ChevronRight, Heart, Play } from '@lucide/vue'
import { playLink, serverName, type Film, type Section } from './api'
import type { lineupView } from './discoverModel'

const props = defineProps<{
  section: Section
  lineup: ReturnType<typeof lineupView>
  full: boolean
  preview?: boolean
  saved: (film: Film) => boolean
  busy: boolean
}>()
const emit = defineEmits<{ select: [film: Film]; details: [film: Film]; save: [] }>()
const root = ref<HTMLElement>()
const list = useFilmLayout('top-picks', false)
const spotlight = computed(() => !props.full && !list.value)
const narrow = ref<boolean>()
function measure(width: number) {
  narrow.value = width <= 560
}
const resize = new ResizeObserver(([entry]) => measure(entry.contentRect.width))
const single = computed(() => spotlight.value && !!narrow.value)
const selectedSaved = computed(() => props.saved(props.lineup.current))
const display = computed(() => single.value ? props.lineup.carousel : props.lineup)

function choose(film: Film) {
  const current = film.key === props.lineup.current.key
  if (!current) emit('select', film)
  if (current || (props.full && !list.value)) emit('details', film)
}
function keys(e: KeyboardEvent) {
  if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return
  if (!list.value && !(spotlight.value && e.target instanceof Element && e.target.matches('.choose'))) return
  if (e.isComposing || e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey ||
      document.querySelector('dialog[open]') || !root.value || root.value.getBoundingClientRect().bottom < 120) return
  if (e.target !== document.body && !root.value.contains(e.target as Node)) return
  e.preventDefault()
  const { visible, index } = display.value
  const step = e.key === 'ArrowLeft' ? -1 : 1
  if (single.value && !visible[index + step]) return
  emit('select', visible[(index + step + visible.length) % visible.length])
  if (e.target !== document.body)
    nextTick(() => root.value?.querySelector<HTMLButtonElement>('[aria-expanded="true"], .choose[aria-current="true"]')?.focus({ preventScroll: spotlight.value }))
}
onMounted(() => {
  measure(root.value!.clientWidth)
  resize.observe(root.value!)
  if (!props.preview) document.addEventListener('keydown', keys)
})
onUnmounted(() => {
  resize.disconnect()
  document.removeEventListener('keydown', keys)
})
</script>

<template>
  <section ref="root" class="picks" :aria-label="section.title">
    <div class="lineup-head">
      <h1 v-if="full">
        {{ section.title }} <small>共 {{ section.items.length }} 部</small>
      </h1>
      <h2 v-else>
        <RouterLink to="/discover?list=top_picks" :aria-label="section.title + '，查看全部 ' + section.items.length + ' 部电影'">
          <span>{{ section.title }} <ChevronRight /></span>
          <small v-if="!single">{{ section.items.length }} 部</small>
        </RouterLink>
      </h2>
      <output v-if="single" class="position" aria-label="当前影片">{{ display.index + 1 }} / {{ section.items.length }}</output>
      <FilmLayout v-model="list" />
      <div v-if="!spotlight" class="controls" :class="{ 'in-row': list }">
        <button :aria-label="selectedSaved ? '取消收藏' : '收藏'" :title="selectedSaved ? '取消收藏' : '收藏'"
          :aria-pressed="selectedSaved" :disabled="busy" @click="emit('save')"><Heart /></button>
        <a v-if="playLink(lineup.current)" :href="playLink(lineup.current)" target="_blank" rel="noopener noreferrer"
           :aria-label="'打开 ' + serverName(lineup.current)" :title="'打开 ' + serverName(lineup.current)"><Play /></a>
      </div>
      <div v-if="display.previous || display.next" class="pages">
        <button type="button" :aria-label="single ? '上一部影片' : '上一组影片'" :disabled="!display.previous"
          @click="emit('select', display.previous)"><ChevronLeft /></button>
        <button type="button" :aria-label="single ? '下一部影片' : '下一组影片'" :disabled="!display.next"
          @click="emit('select', display.next)"><ChevronRight /></button>
      </div>
    </div>
    <DiscoverSpotlight v-if="spotlight && narrow !== undefined" :single="single" :items="display.visible" :index="display.index"
      :busy="busy" :saved="saved" @select="emit('select', $event)" @choose="choose" @save="emit('save')" />
    <div v-else-if="!spotlight" :class="{ 'film-cards': !list }">
      <FilmEntry v-for="(film, index) in lineup.visible" :key="film.key"
        :film="film" :number="lineup.offset + index + 1" :active="index === lineup.index" featured ranked continuous
        :cards="!list" :busy="busy" :saved="selectedSaved" @save="emit('save')"
        @click="choose(film)" />
    </div>
  </section>
</template>

<style scoped>
.picks {
  container-type: inline-size;
  font-variant-numeric: tabular-nums;
}
.lineup-head, .controls, .pages, h2 span {
  display: flex;
  align-items: center;
}
.lineup-head {
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 4px;
  padding-bottom: 14px;
}
h1 { font-size: clamp(28px, 3.2vw, 41px); margin-block: 12px }
h1 small { font: 500 13px system-ui; letter-spacing: 0; white-space: nowrap }
h2 a { font-weight: inherit; gap: 9px }
h2 span, .pages { gap: 4px }
h2 small { font: 400 13px/1.4 system-ui; letter-spacing: 0; white-space: nowrap }
.pages button { width: 36px; height: 36px; color: var(--quiet); background: var(--wash); border-radius: 50% }
.pages button:enabled:hover { color: var(--signal) }
.position { margin-left: auto; color: var(--quiet); font-size: 12px; white-space: nowrap }
.position + .film-layout { margin-left: 2px }
@media (pointer: coarse) { .pages button { width: 44px; height: 44px } }
.controls { color: var(--quiet) }
.controls :is(button, a) { width: 44px; height: 44px }
.controls [aria-pressed=true] svg { fill: var(--signal); color: var(--signal) }
.controls :disabled { opacity: .3; cursor: default }
.controls :is(a, button:enabled):hover { color: var(--signal) }
.film-layout { margin-left: auto; margin-right: 6px }
@container (min-width: 960px) {
  .lineup-head .controls.in-row { display: none }
  h2 { display: flex }
}
@container (max-width: 680px) { h2 { font-size: 23px } }
@container (max-width: 410px) {
  h2 small { display: none }
  .film-layout { margin-right: 0 }
  .pages { gap: 0 }
}
@container (max-width: 330px) {
  .lineup-head { padding-bottom: 6px }
  .lineup-head:has(.position) { gap: 0 }
  .lineup-head:has(.position) h2 svg { display: none }
  h1 { font-size: 24px }
}
</style>
