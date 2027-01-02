<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import { Heart } from '@lucide/vue'
import { allowed, filmRuntime, subtitle, title, type Film, type Section } from './api'
import { useReducedMotion } from './motion'
import { previewBackdrop } from './artwork'
import { festivalDisplay } from './discoverModel'
import { festivalWheel, posterPosition } from './festivalSlide'
import { showWatchLater } from './watchLater'
import FilmCollection from './FilmCollection.vue'
import DiscoverSectionLink from './DiscoverSectionLink.vue'
import FramedStill from './FramedStill.vue'
import Poster from './Poster.vue'
import WatchLaterButton from './WatchLaterButton.vue'

const props = defineProps<{
  section: Section
  list: boolean
  saved: (film: Film) => boolean
  busy: boolean
}>()
const emit = defineEmits<{ details: [film: Film]; save: [film: Film] }>()
const selected = defineModel<string>('selected', { default: '' })
const display = computed(() => festivalDisplay(props.section, selected.value))
const index = computed(() => display.value.index)
const film = computed(() => display.value.current)
const last = computed(() => props.section.items.length - 1)
const middle = computed(() => Math.max(1, Math.min(index.value, last.value - 1)))
const facts = computed(() => [film.value.year, subtitle(film.value) || filmRuntime(film.value.runtime_minutes) || '已入库']
  .filter(Boolean).join(' · '))
const scene = computed(() => previewBackdrop(film.value))
const card = ref<HTMLElement>()
const dragPosition = ref<number>()
const reduced = useReducedMotion()
const wheel = festivalWheel()
const clamp = (value: number) => Math.max(0, Math.min(value, last.value))
let drag: { id: number; x: number; y: number; start: number; stride: number } | undefined
let moved = false

function select(i: number) {
  selected.value = props.section.items[clamp(i)].key
}
function posterStyle(i: number) {
  const { x, depth, tilt, opacity } = posterPosition(i, dragPosition.value ?? index.value, last.value + 1)
  return {
    '--depth': depth, '--slot': x, '--tilt': tilt + 'deg',
    zIndex: Math.round(100 - depth * 40), opacity,
  }
}
function keydown(e: KeyboardEvent) {
  if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey ||
    (e.target as Element).closest('.festival-actions, a')) return
  const next = { ArrowLeft: index.value - 1, ArrowRight: index.value + 1, Home: 0, End: last.value }
  if (!Object.hasOwn(next, e.key)) return
  e.preventDefault()
  wheel.reset()
  select(next[e.key as keyof typeof next])
  nextTick(() => card.value?.querySelector<HTMLElement>('.reel [aria-pressed=true]')?.focus({ preventScroll: true }))
}
function scroll(e: WheelEvent) {
  if (!e.cancelable || e.defaultPrevented || e.ctrlKey || e.metaKey || e.altKey || drag) return
  const horizontal = Math.abs(e.deltaX) > Math.abs(e.deltaY)
  const raw = horizontal ? e.deltaX : e.deltaY
  const box = card.value!.getBoundingClientRect()
  // Vertical wheel belongs to the page outside the poster area.
  if (!raw || (e.target as Element).closest('.festival-actions')
    || (!horizontal && !e.shiftKey && e.clientX < box.left + box.width / 2)) {
    wheel.reset()
    return
  }
  const mode = e.deltaMode
  const step = wheel.step({
    delta: raw * (mode === 1 ? 32 : mode === 2 ? box.height : 1),
    time: e.timeStamp, mode, horizontal,
    atEdge: clamp(index.value + Math.sign(raw)) === index.value,
  })
  if (step === undefined) return
  e.preventDefault()
  if (step) select(index.value + step)
}
function start(e: PointerEvent) {
  if (!e.isPrimary || e.button !== 0) return
  wheel.reset()
  moved = false
  const target = e.target as Element
  if (target.closest('.festival-actions, a')) return
  const width = card.value!.querySelector<HTMLElement>('.reel')!.offsetWidth
  drag = { id: e.pointerId, x: e.clientX, y: e.clientY, start: e.timeStamp, stride: Math.max(40, width * .72) }
  target.setPointerCapture(e.pointerId)
}
function move(e: PointerEvent) {
  if (!drag || drag.id !== e.pointerId) return
  const dx = drag.x - e.clientX
  const dy = drag.y - e.clientY
  if (!moved) {
    if (Math.max(Math.abs(dx), Math.abs(dy)) < 3) return
    moved = true
    if (Math.abs(dx) < Math.abs(dy) * 1.06) {
      drag = undefined
      return
    }
  }
  if (!reduced.value) dragPosition.value = clamp(index.value + dx / drag.stride)
}
function finish(e: PointerEvent) {
  if (!drag || drag.id !== e.pointerId) return
  const dx = drag.x - e.clientX
  const distance = Math.abs(dx)
  const flick = distance >= 8 && e.timeStamp - drag.start < 190
  if (moved && e.type === 'pointerup' && (flick || distance >= Math.min(16, drag.stride * .39)))
    select(index.value + Math.sign(dx) * Math.max(1, Math.round(distance / drag.stride)))
  dragPosition.value = undefined
  drag = undefined
}
function suppressDragClick(e: MouseEvent) {
  if (moved && e.detail) {
    e.preventDefault()
    e.stopPropagation()
  }
}
watch(() => props.list, wheel.reset)
watch(reduced, enabled => {
  if (enabled) dragPosition.value = undefined
})
watch([() => props.list, () => film.value?.key], () => {
  drag = undefined
  dragPosition.value = undefined
})
</script>

<template>
  <section class="recents festival" :aria-label="section.title">
    <template v-if="list">
      <div class="block-title">
        <h2><DiscoverSectionLink :section="section" /></h2>
        <small>{{ section.subtitle }}</small>
      </div>
      <FilmCollection v-model:selected="selected" :items="section.items" list continuous @details="emit('details', $event)" />
    </template>
    <div v-else-if="film" ref="card" class="showcase" :class="{ dragging: dragPosition !== undefined }"
      role="group" aria-roledescription="轮播" :aria-label="display.label + '片单'"
      @wheel="scroll" @pointerleave="wheel.reset" @keydown="keydown" @dragstart.prevent
      @pointerdown="start" @pointermove="move" @pointerup="finish" @pointercancel="finish"
      @lostpointercapture="finish" @click.capture="suppressDragClick">
      <Transition name="still" :css="!reduced">
        <FramedStill v-if="scene" :key="scene" class="scene" :src="scene" mode="cover" priority="low" />
      </Transition>
      <div class="festival-heading">
        <h2><DiscoverSectionLink :section="section" /></h2>
        <span>{{ display.label }}</span>
      </div>
      <div class="copy" aria-live="polite" aria-atomic="true">
        <h3 :class="{ long: title(film).length > 22 }">
          <button type="button" :title="title(film)" :aria-label="title(film) + '，查看详情'"
            @click="emit('details', film)">{{ title(film) }}</button>
        </h3>
        <p class="metadata">{{ facts }}</p>
        <p class="compact">{{ [film.year, '已入库'].filter(Boolean).join(' · ') }}</p>
        <p v-if="film.overview" class="hook">{{ film.overview }}</p>
      </div>
      <div class="festival-actions" role="group" :aria-label="title(film) + '的操作'">
        <WatchLaterButton v-if="showWatchLater(film) && film.item_id" :film="film" placement="festival" />
        <button v-if="allowed('探索') && (film.tmdbid || film.item_id)" type="button" class="favorite"
          :disabled="busy" :aria-pressed="saved(film)" :aria-label="saved(film) ? '取消收藏' : '收藏'"
          :title="saved(film) ? '取消收藏' : '收藏'" @click="emit('save', film)">
          <Heart aria-hidden="true" :fill="saved(film) ? 'currentColor' : 'none'" />
        </button>
      </div>
      <div class="reel" role="group" :aria-label="'海报选片，第 ' + (index + 1) + ' 部，共 ' + (last + 1) + ' 部'">
        <button v-for="(item, i) in section.items" :key="item.key" type="button" :style="posterStyle(i)"
          :inert="Math.abs(i - middle) > 1" :aria-hidden="Math.abs(i - middle) > 1"
          :aria-pressed="index === i" :title="title(item)" :aria-label="'第 ' + (i + 1) + ' 部，' + title(item)"
          @click="select(i)">
          <Poster :src="item.image" />
          <span class="fallback" aria-hidden="true">{{ title(item) }}</span>
        </button>
      </div>
    </div>
  </section>
</template>

<style scoped>
.festival { container: festival / inline-size }
.showcase {
  --cream: #fff9ee;
  --coral: #ff9169;
  --inset: clamp(22px, 4.75cqw, 78px);
  --cap: 21px;
  --poster: min(11.4cqw, 112px);
  --spread: 1.075;
  --gutter: clamp(12px, 1.95cqw, 24px);
  position: relative;
  isolation: isolate;
  overflow: hidden;
  height: 200px;
  border-radius: 15px;
  background: linear-gradient(105deg, #201619 10%, #724535 51%, #221815);
  color: var(--cream);
  touch-action: pan-y pinch-zoom;
  user-select: none;
  -webkit-user-select: none;
  cursor: grab;
}
.scene {
  z-index: -2;
  opacity: .9;
  mask-image: linear-gradient(90deg, transparent 7%, black 39%, black 68%, transparent 99%);
}
.still-enter-active, .still-leave-active { transition: opacity var(--switch-motion) }
.still-enter-from, .still-leave-to { opacity: 0 }
.showcase::before {
  content: '';
  position: absolute;
  inset: 0;
  z-index: -1;
  background: linear-gradient(0deg, #080609c7, transparent 74%),
    linear-gradient(90deg, #110d11ac, #160f119c 30%, #160d0e22 50%, #160c0e4d 68%, #140d1044);
}
.showcase :focus-visible { outline: 2px solid var(--cream); outline-offset: 3px }
.festival-heading {
  position: absolute;
  top: var(--cap);
  left: var(--inset);
  display: flex;
  align-items: center;
  gap: 10px;
  max-width: 49%;
  white-space: nowrap;
}
.festival-heading::before { content: ''; flex: none; width: 23px; height: 2px; background: var(--coral) }
.festival-heading h2 { font-family: inherit; font-weight: 600; font-size: 14px; line-height: 18px; letter-spacing: .09em }
.festival-heading :deep(svg) { width: 1em; height: 1em }
.festival-heading span { border-left: 1px solid #fff4ec63; padding-left: 10px; color: #f2e8dd; font-size: 13px; line-height: 1.15; letter-spacing: .11em }
.copy {
  position: absolute;
  inset: calc(var(--cap) + 18px) auto calc(var(--cap) + 36px) var(--inset);
  width: 49%;
  display: flex;
  flex-direction: column;
  justify-content: center;
  text-shadow: 0 1px 5px #120a0b88;
}
.copy h3 { font: 500 clamp(29px, 5.5cqw, 40px)/1.1 var(--latin), var(--serif); letter-spacing: -.038em }
.copy h3.long { font-size: clamp(19px, 3.7cqw, 32px) }
.copy button {
  display: block;
  text-align: left;
  max-width: 100%;
  letter-spacing: inherit;
  text-shadow: inherit;
}
.festival-heading span, .copy p, .copy button { white-space: nowrap; overflow: hidden; text-overflow: ellipsis }
.copy p { margin: 3px 0 0; font-size: clamp(12px, 1.76cqw, 14px); line-height: 1.4; color: #ebded3 }
.copy .hook { margin-top: 5px; font-size: clamp(12px, 1.9cqw, 15px); color: var(--cream) }
.compact { display: none }
.festival-actions {
  position: absolute;
  z-index: 1;
  bottom: var(--cap);
  left: var(--inset);
  display: flex;
  align-items: center;
  gap: 9px;
  width: min(90%, 420px);
  pointer-events: none;
}
.festival-actions > :deep(*) { pointer-events: auto }
.festival-actions :deep(.film-queue), .favorite {
  height: 36px;
  border-radius: 99px;
  gap: 6px;
  font-size: 13px;
  font-weight: 580;
}
.festival-actions :deep(.film-queue) { color: #201b19; background: var(--cream); padding: 0 15px }
.festival-actions :deep(.film-queue svg) { width: 16px; height: 16px }
.favorite { width: 36px; background: #f9efe820; box-shadow: inset 0 0 0 1px #fffaf044 }
.favorite[aria-pressed=true] { color: var(--coral) }
.festival-actions :deep(.fd-warning) {
  position: absolute;
  left: 0;
  bottom: calc(100% + 4px);
  font-size: 13px;
  background: #211719;
  border-radius: 10px;
  padding: 8px;
}
.reel {
  /* Reserve half a tilted print beyond the outer poster's center. */
  --extent: calc((var(--spread) + .53) * var(--poster));
  position: absolute;
  left: min(83%, 100% - var(--extent) - var(--gutter));
  top: 50%;
  transform: translate(-50%, -50%);
  width: var(--poster);
  aspect-ratio: 2 / 3;
}
.reel button {
  position: absolute;
  inset: 0;
  border-radius: clamp(4px, .72cqw, 7px);
  background: linear-gradient(135deg, #663f32, #271b19);
  box-shadow: 0 8px 20px #0704057d, 0 2px 5px #0d080935, inset 0 0 0 1px #ffffff12;
  transform: translate(calc(var(--slot) * var(--spread) * 100%), calc(var(--depth) * 1.4%))
    rotate(var(--tilt)) scale(calc(1 - var(--depth) * .136));
  transition: transform 180ms var(--ease), opacity 150ms ease;
  cursor: grab;
}
.reel button[inert] { pointer-events: none }
.reel button::before { content: ''; position: absolute; inset: -5px }
.reel button::after {
  content: '';
  position: absolute;
  inset: 0;
  border-radius: inherit;
  background: #120f14;
  opacity: calc(var(--depth) * .146);
  transition: opacity 155ms ease;
}
.reel :deep(img) { position: absolute; inset: 0; width: 100%; height: 100%; border-radius: inherit; pointer-events: none }
.reel :deep(.placeholder) { display: none }
.reel .fallback {
  display: none;
}
.reel button :deep(.placeholder + .fallback) {
  margin: 0 8%;
  font: 600 clamp(10px, 2cqw, 16px)/1.2 var(--latin), var(--serif);
  display: -webkit-box;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 5;
  overflow: hidden;
  overflow-wrap: anywhere;
  text-wrap: balance;
}
.dragging, .dragging .reel button { cursor: grabbing }
.dragging .reel button, .dragging .reel button::after { transition: none }
@media (hover: hover) {
  .showcase:not(.dragging) .reel button:hover::after { opacity: 0 }
  .copy button:hover { color: var(--coral) }
  .festival-actions :deep(.film-queue:hover) { background: #ffe1cc }
  .favorite:hover { background: #fff7ed36 }
}
@media (pointer: coarse) {
  .festival-actions :deep(.film-queue), .favorite { height: 44px }
  .favorite { width: 44px }
}
@container festival (max-width: 610px) {
  .showcase { --poster: min(12.5cqw, 72px); --spread: 1.025 }
}
@container festival (max-width: 529px) {
  .showcase {
    --cap: 17px;
    --inset: 4.5cqw;
    height: 180px;
  }
  .festival-heading { gap: 7px }
  .festival-heading::before { width: 16px }
  .festival-heading h2 { font-size: 13px }
  .festival-heading span { font-size: 12px; padding-left: 7px }
  .copy { width: 44% }
  .copy h3, .copy h3.long { font: 600 clamp(17px, 6cqw, 24px)/1.18 var(--latin), var(--serif); letter-spacing: -.03em }
  .copy h3.long { font-size: clamp(15px, 4.9cqw, 19px) }
  .copy button { white-space: normal; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; overflow-wrap: anywhere }
  .compact { display: block }
  .copy .compact { font-size: clamp(11px, 3.45cqw, 14px); margin-top: 5px }
  .metadata, .hook { display: none }
}
@container festival (max-width: 440px) {
  .showcase { --poster: clamp(min(44px, 15.5cqw), 14.5cqw, 62px); --spread: .98 }
}
@container festival (max-width: 310px) {
  .showcase { --spread: .9; --gutter: 8px }
}
</style>
