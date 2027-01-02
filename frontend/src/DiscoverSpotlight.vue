<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { Heart, Play, Star } from '@lucide/vue'
import { playLink, serverName, title, type Film } from './api'
import { isVisibleRating, ratingLabel } from './providerMarks'
import { useReducedMotion } from './motion'
import DiscoverStill from './DiscoverStill.vue'
import Poster from './Poster.vue'

const props = defineProps<{ items: Film[]; index: number; single: boolean; saved: (film: Film) => boolean; busy: boolean }>()
const emit = defineEmits<{ choose: [film: Film]; select: [film: Film]; save: [] }>()

// Keep the same grid tracks throughout a selection change, including rapid reversals.
const tracks = computed(() => props.items.map((_, i) =>
  i === props.index ? 'minmax(44px, var(--open))' : 'minmax(44px, 1fr)',
).join(' '))
const duration = (film: Film) => film.runtime_minutes ? film.runtime_minutes + ' 分钟' : ''
function label(film: Film, active: boolean) {
  const score = isVisibleRating(film.rating) && ratingLabel(film.rating) + ' ' + film.rating.display
  return [title(film), film.year, duration(film), score, active ? '查看详情' : '展开影片'].filter(Boolean).join('，')
}

// Use the same short drag for touch and mouse. Trackpads use native horizontal scrolling.
const strip = ref<HTMLElement>()
const reduced = useReducedMotion()
let target: number | undefined
let drag: { pointer: number; x: number; y: number; left: number; index: number } | undefined
let moved = false

function stride(el: HTMLElement) {
  return (el.scrollWidth - el.clientWidth) / Math.max(1, props.items.length - 1)
}
function align(instant = false) {
  const el = strip.value
  const interrupted = target !== undefined
  target = undefined
  if (!el || !props.single || props.items.length < 2) return
  const index = props.index
  const left = stride(el) * index
  if (!interrupted && Math.abs(el.scrollLeft - left) <= 1) return
  target = index
  el.scrollTo({ left, behavior: instant || interrupted || reduced.value ? 'instant' : 'smooth' })
  // A cancelled smooth scroll can deliver one last compositor frame after a rapid reversal.
  if (interrupted) requestAnimationFrame(() => {
    if (target !== index || strip.value !== el) return
    el.scrollTo({ left: stride(el) * index, behavior: 'instant' })
    target = undefined
  })
}
function scrolled() {
  const el = strip.value
  if (!el || !props.single || drag || props.items.length < 2) return
  const width = stride(el)
  if (target !== undefined) {
    if (Math.abs(el.scrollLeft - target * width) <= 1) target = undefined
    return
  }
  const index = Math.round(el.scrollLeft / width)
  if (index !== props.index && props.items[index]) emit('select', props.items[index])
}
function start(e: PointerEvent) {
  if (!e.isPrimary) return
  target = undefined
  moved = false
  if (!props.single || props.items.length < 2 || e.button !== 0) return
  drag = { pointer: e.pointerId, x: e.clientX, y: e.clientY, left: strip.value!.scrollLeft, index: props.index }
}
function move(e: PointerEvent) {
  if (!drag || drag.pointer !== e.pointerId) return
  const dx = e.clientX - drag.x
  const el = strip.value!
  if (!moved) {
    if (Math.abs(dx) < 6 || Math.abs(dx) <= Math.abs(e.clientY - drag.y)) return
    moved = true
    el.setPointerCapture(e.pointerId)
    el.classList.add('dragging')
  }
  el.scrollLeft = drag.left - dx
}
function finish(e: PointerEvent) {
  if (!drag || drag.pointer !== e.pointerId) return
  const { index, x } = drag
  drag = undefined
  if (!moved) return
  const el = strip.value!
  el.classList.remove('dragging')
  const dx = x - e.clientX
  const next = props.items[index + Math.sign(dx)]
  if (e.type === 'pointerup' && Math.abs(dx) >= 32 && next) emit('select', next)
  else align()
}
function suppressDragClick(e: MouseEvent) {
  if (!moved || !e.detail) return
  e.preventDefault()
  e.stopPropagation()
}
onMounted(() => align(true))
watch(reduced, enabled => {
  if (enabled && target !== undefined && !drag) align(true)
})
watch(() => props.index, () => {
  // An update from the scroller itself must not interrupt the finger or momentum.
  const el = strip.value
  if (!props.single || !el || props.items.length < 2) return
  if (target !== undefined || Math.round(el.scrollLeft / stride(el)) !== props.index) align()
}, { flush: 'post' })
watch([() => props.single, () => props.items.length], () => {
  drag = undefined
  moved = false
  strip.value?.classList.remove('dragging')
  align(true)
}, { flush: 'post' })
</script>

<template>
  <div ref="strip" class="spotlight" :class="{ single }"
    :style="single ? undefined : { gridTemplateColumns: tracks, '--others': items.length - 1 }"
    @scroll.passive="scrolled" @wheel.passive="target = undefined" @click.capture="suppressDragClick"
    @pointerdown="start" @pointermove="move" @pointerup="finish" @pointercancel="finish" @lostpointercapture.self="finish"
    @dragstart="single && $event.preventDefault()">
    <div v-for="(film, i) in items" :key="film.key" class="slide" :class="{ active: single || index === i }"
      :inert="single && index !== i" :aria-hidden="single && index !== i ? true : undefined">
      <button type="button" class="choose" :aria-expanded="single ? undefined : index === i"
        :aria-current="single ? index === i : undefined" :aria-label="label(film, single || index === i)"
        :title="title(film)" @click="$emit('choose', film)">
        <template v-if="!single">
          <Poster class="cover-art" :src="film.image" />
          <span class="hint-title"><span>{{ title(film) }}</span></span>
        </template>
        <DiscoverStill v-if="!single || Math.abs(index - i) <= 1" class="wide-art" :film="film" featured :active="index === i" />
      </button>
      <div v-if="single || index === i" class="summary">
        <h3 :title="title(film)" :class="{ long: title(film).length > 11 }">{{ title(film) }}</h3>
        <div class="pick-facts" v-if="isVisibleRating(film.rating) || film.year || film.runtime_minutes">
          <span v-if="isVisibleRating(film.rating)" class="score" :title="ratingLabel(film.rating)"><Star />{{ film.rating.display }}</span>
          <span v-if="film.year">{{ film.year }}</span>
          <span v-if="film.runtime_minutes">{{ duration(film) }}</span>
        </div>
        <div class="pick-actions">
          <a v-if="playLink(film)" :href="playLink(film)" target="_blank" rel="noopener noreferrer"
             :aria-label="'打开 ' + serverName(film)" :title="'打开 ' + serverName(film)">
            <Play /><span>播放</span>
          </a>
          <button type="button" :aria-label="saved(film) ? '取消收藏' : '收藏'" :title="saved(film) ? '取消收藏' : '收藏'"
            :aria-pressed="saved(film)" :disabled="busy" @click="$emit('save')"><Heart /></button>
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.spotlight {
  --gap: clamp(8px, 1.5cqw, 22px);
  --open: 3.25fr;
  --room: calc(100cqw - var(--others) * var(--gap));
  --poster: max(44px, var(--room) / (3.25 + var(--others)));
  --wide: calc(var(--room) - var(--others) * var(--poster));
  --height: clamp(144px, (100cqw - 4 * var(--gap)) * 1.5 / 7.25, 292px);
  position: relative;
  display: grid;
  gap: var(--gap);
  transition: grid-template-columns var(--inline-motion);
}
.slide {
  position: relative;
  height: var(--height);
  overflow: hidden;
  border-radius: clamp(7px, .85cqw, 12px);
  color: #fffaf3;
}
.choose {
  position: relative;
  width: 100%;
  height: 100%;
  overflow: hidden;
  display: block;
  border-radius: inherit;
  text-align: left;
  background: #11161b;
  scroll-margin-block: 110px;
}
.choose:active { transform: none }
.choose:focus-visible { outline-offset: -3px }
.cover-art { position: absolute; inset: 0; width: 100%; height: 100% }
.cover-art.placeholder { display: grid; place-items: center; padding-bottom: 52px; color: #ccc; background: #363d41 }
.hint-title {
  position: absolute;
  inset: auto 0 0;
  padding: 26% 9% 9%;
  background: linear-gradient(transparent, #07090bef);
  color: white;
  font-size: clamp(12px, 1.4cqw, 17px);
  font-weight: 550;
  line-height: 1.2;
  overflow-wrap: anywhere;
  opacity: 0;
  transition: opacity .15s;
}
.hint-title span {
  display: -webkit-box;
  -webkit-line-clamp: 3;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
.slide:not(.active) :is(.choose:focus-visible .hint-title, .placeholder + .hint-title) { opacity: 1 }
@media (hover: hover) {
  .slide:not(.active) .choose:hover .hint-title { opacity: 1 }
}
/* Clip the final composition as the card opens. Resizing the still would reframe it on every frame. */
.slide .wide-art, .summary {
  position: absolute;
  inset: 0 auto 0 50%;
  width: var(--wide);
  transform: translateX(-50%);
  pointer-events: none;
}
/* The poster stays underneath the incoming still so the two never fade to black together. */
.slide .wide-art { opacity: 0; transition: opacity 160ms ease-out }
.active .wide-art { opacity: 1 }
.wide-art::after {
  content: '';
  position: absolute;
  inset: 0;
  background: linear-gradient(0deg, #070a0dd4, transparent 78%), linear-gradient(90deg, #080d13bf, transparent 80%);
}
.summary {
  display: flex;
  flex-direction: column;
  justify-content: flex-end;
  gap: clamp(5px, .75cqw, 12px);
  padding: clamp(10px, 1.85cqw, 28px);
  text-shadow: 0 1px 8px #080a0e70;
  animation: reveal-pick 180ms ease-out;
}
@keyframes reveal-pick { 0%, 20% { opacity: 0 } 100% { opacity: 1 } }
.summary h3 {
  font: 500 clamp(26px, 4.3cqw, 60px)/1.06 Georgia, var(--serif);
  letter-spacing: -.035em;
  max-width: 74%;
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
  overflow-wrap: anywhere;
  text-wrap: balance;
}
.summary h3.long { font-size: clamp(19px, 3cqw, 42px) }
.pick-facts, .score, .pick-actions { display: flex; align-items: center; gap: .55em }
.pick-facts { font-size: clamp(12px, 1.3cqw, 15px); line-height: 1.3; white-space: nowrap }
.pick-facts span + span::before { content: '·'; margin-right: .55em }
.score { gap: 4px; font-weight: 550 }
.score svg { width: 1em; height: 1em; fill: #ff986c; stroke: none }
.pick-actions { margin-top: .32em; font-size: clamp(13px, 1.35cqw, 16px) }
.pick-actions :is(a,button) {
  pointer-events: auto;
  height: 2.5em;
  border-radius: 30px;
  text-shadow: none;
  color: white;
  background: #272a2ebf;
}
.pick-actions :focus-visible { outline-offset: 1px }
.pick-actions a { padding-inline: 1.25em; background: #f8f5ed; color: #181918; font-weight: 600 }
.pick-actions a svg { width: 1em; fill: currentColor }
.pick-actions button { width: 2.5em; box-shadow: inset 0 0 0 1px #ffffff54 }
.pick-actions button[aria-pressed=true] svg { color: #ff885d; fill: currentColor }
.pick-actions a:hover { background: #ff986c }
.pick-actions button:enabled:hover { color: #ff986c }
@media (pointer: coarse) {
  .pick-actions :is(a,button) { min-width: 44px; min-height: 44px }
}
@container (max-width: 760px) {
  .summary { padding: 9px 12px; gap: 5px }
  .pick-actions { margin-top: 0 }
  .summary h3 { font-size: 24px }
  .summary h3.long { font-size: 20px }
}
.spotlight.single {
  --peek: min(18px, var(--edge));
  --height: max(166px, 56.25cqw);
  --wide: 100%;
  display: flex;
  overflow-x: auto;
  touch-action: pan-y pinch-zoom;
  overscroll-behavior-x: contain;
  scroll-snap-type: x mandatory;
  scrollbar-width: none;
  margin-inline: calc(-1 * var(--peek));
  padding-inline: var(--peek);
  user-select: none;
  -webkit-user-select: none;
  transition: none;
}
.single::-webkit-scrollbar { display: none }
.single .slide {
  flex: 0 0 100%;
  border-radius: 11px;
  scroll-snap-align: center;
  scroll-snap-stop: always;
}
.single .wide-art { transition: none }
.single .summary {
  padding: clamp(12px, 4.6cqw, 22px);
  gap: 7px;
  animation: none;
}
.single .summary h3 { font-size: clamp(28px, 9.5cqw, 42px); max-width: 90% }
.single .summary h3.long { font-size: clamp(22px, 7.4cqw, 34px); max-width: 84% }
.single .pick-facts { font-size: clamp(12px, 3.5cqw, 15px) }
.single .pick-actions { margin-top: 2px; font-size: 14px }
.single .pick-actions :is(a,button) { height: 44px }
.single .pick-actions button { width: 44px }
.single.dragging { scroll-snap-type: none }
.single.dragging, .single.dragging :is(button,a) { cursor: grabbing }
@container (max-width: 330px) {
  .single .summary { gap: 4px }
}
</style>
