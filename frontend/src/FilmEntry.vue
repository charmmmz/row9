<script setup lang="ts">
import { computed, ref } from 'vue'
import { ArrowUpRight, ChevronRight, Heart, Play, Star } from '@lucide/vue'
import { playLink, progress, serverName, subtitle, title, type Film } from './api'
import { previewBackdrop } from './artwork'
import { isVisibleRating, ratingLabel } from './providerMarks'
import FramedStill from './FramedStill.vue'
import Poster from './Poster.vue'

defineOptions({ inheritAttrs: false })
const props = defineProps<{
  film: Film
  artwork?: Film
  number: number
  active: boolean
  cards?: boolean
  direct?: boolean
  yearOnly?: boolean
  inlineProgress?: boolean
  summary?: string
  featured?: boolean
  continuous?: boolean
  saved?: boolean
  busy?: boolean
  ranked?: boolean
}>()
const emit = defineEmits<{ save: [] }>()
const failed = ref('')
const poster = computed(() => ({
  src: props.artwork?.image || props.film.image,
  fallback: props.artwork?.image ? props.film.image : undefined,
}))
const still = computed(() => {
  const url = previewBackdrop(props.film) || (props.artwork && previewBackdrop(props.artwork)) || ''
  return failed.value === url ? '' : url
})
const rank = computed(() => String(props.number).padStart(2, '0'))
const runtime = computed(() => props.film.runtime_minutes ? props.film.runtime_minutes + ' 分钟' : '')
const facts = computed(() => props.summary || [props.film.year, props.film.genres?.[0], runtime.value].filter(Boolean).join(' · '))
const rating = computed(() => isVisibleRating(props.film.rating) ? props.film.rating : undefined)
const score = computed(() => rating.value ? ratingLabel(rating.value) + ' ' + rating.value.display : '')
const inlineWidth = computed(() => {
  const percent = props.film.progress_percent ?? 0
  return props.inlineProgress && percent > 0 ? Math.min(100, percent) + '%' : undefined
})
const hint = computed(() => [title(props.film), props.active && !props.inlineProgress && score.value].filter(Boolean).join(' · '))
const label = computed(() => [rank.value, title(props.film), facts.value,
  inlineWidth.value && '已看 ' + inlineWidth.value, score.value,
  props.active || props.cards || props.direct ? '查看详情' : '展开影片'].filter(Boolean).join('，'))
</script>

<template>
  <div class="entry-wrap" :class="{ card: cards, featured, marked: !!$slots.marks, open: continuous && active && !cards }">
    <button v-if="cards" type="button" class="poster-card" :class="{ selected: active, 'year-only': yearOnly }"
      :aria-label="label" v-bind="$attrs">
      <span class="print">
        <Poster v-bind="poster" />
        <em v-if="ranked">{{ rank }}</em>
        <span class="progress" v-if="film.progress_percent">
          <i :style="{ width: progress(film.progress_percent) + '%' }"></i>
        </span>
      </span>
      <strong :title="title(film)">{{ title(film) }}</strong>
      <small v-if="!yearOnly">{{ [facts, rating?.display].filter(Boolean).join(' · ') }}</small>
      <small v-else-if="film.year">{{ film.year }}</small>
      <slot name="marks" />
    </button>
    <div v-else class="pick" :class="{ active, 'no-art': !still && !poster.src, 'with-progress': inlineWidth }"
      :style="{ '--watched': inlineWidth }">
      <span class="still" :class="{ continuous: continuous && still }" aria-hidden="true">
        <FramedStill v-if="still && (active || featured)" :src="still" mode="lineup" :continuous="continuous"
          :priority="active ? 'high' : 'low'" @error="failed = $event" />
        <Poster v-else-if="(active || featured) && !still && poster.src" class="fallback" v-bind="poster" />
      </span>
      <button class="pick-trigger" :aria-expanded="direct ? undefined : active" :title="hint" :aria-label="label" v-bind="$attrs">
        <em class="rank">{{ rank }}</em>
      </button>
      <span class="pick-layout compact" aria-hidden="true">
        <span class="portrait"><Poster v-bind="poster" /></span>
        <span class="names">
          <strong>{{ title(film) }}</strong>
          <small v-if="summary || (inlineProgress && rating)">{{ [summary, rating?.display].filter(Boolean).join(' · ') }}</small>
          <em v-else-if="subtitle(film)">{{ subtitle(film) }}</em>
          <slot name="marks" />
        </span>
        <small class="genre">{{ film.genres?.slice(0, 2).join(' / ') }}</small>
        <small class="runtime">{{ runtime }}</small>
        <small v-if="!summary && !inlineProgress" class="year">{{ film.year }}</small>
        <ChevronRight />
      </span>
      <span v-if="!featured && !inlineProgress && film.progress_percent" class="film-progress" :style="{width: progress(film.progress_percent) + '%'}"></span>
      <div class="pick-layout expanded">
        <div class="names" aria-hidden="true">
          <div class="headline"><strong>{{ title(film) }}</strong><ArrowUpRight /></div>
          <em v-if="subtitle(film) && !summary?.includes(subtitle(film))">{{ subtitle(film) }}</em>
          <small v-if="facts || rating">
            {{ facts }}
            <span v-if="rating" class="score">
              <span> · {{ ratingLabel(rating) }}</span><Star /> {{ rating.display }}
            </span>
          </small>
          <slot name="marks" />
        </div>
        <ArrowUpRight aria-hidden="true" />
        <div v-if="featured" class="controls">
          <template v-if="active">
            <a v-if="playLink(film)" :href="playLink(film)" target="_blank" rel="noopener noreferrer">
              <Play />打开 {{ serverName(film) }}
            </a>
            <button :aria-label="saved ? '取消收藏' : '收藏'" :title="saved ? '取消收藏' : '收藏'"
              :aria-pressed="saved" :disabled="busy" @click="emit('save')"><Heart /></button>
          </template>
        </div>
      </div>
    </div>
    <div v-if="$slots.actions" class="entry-actions"><slot name="actions" /></div>
  </div>
</template>

<style scoped>
.entry-wrap {
  display: grid;
  grid-template-columns: minmax(0, 1fr) auto;
  container-type: inline-size;
  min-width: 0;
  position: relative;
  font-variant-numeric: tabular-nums;
}
.entry-actions { display: flex; align-items: center; gap: 4px; padding-left: 6px; border-top: 1px solid var(--line) }
.card { display: block }
.card .entry-actions { border: none; padding: 0; justify-content: flex-start; flex-wrap: wrap }
.poster-card { display: grid; width: 100%; grid-template-columns: minmax(0, 1fr); gap: 5px; text-align: left }
.print { position: relative; aspect-ratio: 2/3; border-radius: 9px; overflow: hidden; margin-bottom: 4px; background: var(--wash) }
.print > :is(img, .placeholder) { width: 100%; height: 100%; position: absolute; inset: 0 }
.print em { position: absolute; left: 8px; top: 8px; padding: 1px 9px; background: #121212c9; color: white; border-radius: 8px; font-size: 19px }
.print .progress { position: absolute; left: 6%; bottom: 8px; width: 88%; background: #fff8 }
.selected:not(:focus-visible) .print { outline: 2px solid var(--signal); outline-offset: 2px }
.poster-card:focus-visible { border-radius: 9px }
.poster-card:is(:hover, :focus-visible) strong { color: var(--signal) }
@media (hover: hover) and (prefers-reduced-motion: no-preference) {
  html:not(.row9-reduce) .poster-card .print > img { transition: transform var(--switch-motion) }
  html:not(.row9-reduce) .poster-card:hover .print > img { transform: scale(1.02) }
}
.poster-card strong { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; overflow: hidden; overflow-wrap: anywhere; line-height: 1.35 }
.year-only .print { width: 100%; margin-bottom: clamp(4px, 4cqw, 8px) }
.print .placeholder, .portrait .placeholder { display: grid; place-items: center; color: var(--quiet) }
.poster-card small { overflow-wrap: anywhere }
.year-only strong { font-size: clamp(13px, 9cqw, 17px); line-height: 1.23; font-weight: 620; letter-spacing: -.025em; text-wrap: balance }
.year-only small { font-size: clamp(12px, 7cqw, 14px); line-height: 1.35; color: var(--quiet) }
.marked .pick:not(.active) { height: var(--row-height, 108px) }
.marked .compact strong { -webkit-line-clamp: 1 }
.film-progress { position: absolute; inset: auto auto 0 0; height: 3px; background: var(--signal); pointer-events: none; transition: width var(--switch-motion) }
.with-progress .names::after {
  content: '';
  width: min(104px, 100%);
  height: 2px;
  margin-top: 3px;
  border-radius: 2px;
  --fill: color-mix(in srgb, var(--signal) 68%, var(--line));
  background: linear-gradient(to right, var(--fill) max(1px, var(--watched)), var(--line) 0);
}
.with-progress .pick-trigger:is(:hover, :focus-visible) ~ .pick-layout .names::after { --fill: var(--signal) }
.pick-trigger, .poster-card { scroll-margin-block: 110px }
@container (max-width: 680px) {
  .entry-wrap:not(.featured) .expanded .names { width: 70% }
  .entry-actions { flex-direction: column; justify-content: center }
  .card .entry-actions { flex-direction: row }
}
.controls, .pick { color: var(--quiet) }
.controls :is(button, a) { width: 44px; height: 44px }
.controls [aria-pressed=true] svg { fill: var(--signal); color: var(--signal) }
.controls :disabled { opacity: .3; cursor: default }
.controls :is(a, button:enabled):hover { color: var(--signal) }
.pick {
  --expanded: 112px;
  --duration: 220ms;
  --reveal-delay: calc(var(--duration) * .2);
  position: relative;
  isolation: isolate;
  display: grid;
  --rank: 28px;
  grid-template-columns: var(--rank) minmax(0, 1fr);
  grid-template-rows: minmax(0, 1fr);
  overflow: hidden;
  width: 100%;
  height: 74px;
  border-top: 1px solid var(--line);
  text-align: left;
  gap: 16px;
  padding-inline: 8px 16px;
  transition: height var(--inline-motion);
}
/* Keep the full-row trigger separate from the selected film's actions. */
.pick-trigger { position: absolute; inset: 0; width: 100%; padding-inline: inherit; justify-content: flex-start }
.pick-trigger:active { transform: none }
.pick-trigger:focus-visible { outline-offset: -2px }
.pick-layout {
  grid-area: 1 / 2;
  display: flex;
  min-width: 0;
  align-items: center;
  gap: inherit;
  pointer-events: none;
  transition: opacity calc(var(--duration) - var(--reveal-delay)) ease-out var(--reveal-delay);
}
.pick.active .compact, .pick:not(.active) .expanded {
  opacity: 0;
  transition: opacity calc(var(--duration) * .4) ease-in;
}
.portrait {
  position: relative;
  width: 34px;
  height: 49px;
  flex: none;
  display: grid;
  place-items: center;
}
.portrait > :is(img, .placeholder) {
  width: 100%;
  height: 100%;
  position: absolute;
  border-radius: 4px;
  transform: rotate(-4deg);
}
.still { transition: opacity var(--duration) ease-out }
.rank { width: var(--rank); font-size: 22px; text-align: center }
.names { display: grid; grid-template-columns: minmax(0, 1fr); flex: 1; min-width: 0; gap: 2px; line-height: 1.2 }
.names strong {
  display: -webkit-box;
  overflow: hidden;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow-wrap: anywhere;
  color: var(--ink);
  font-size: 16px;
}
.names em, .names small, .genre { overflow: hidden; white-space: nowrap; text-overflow: ellipsis }
.names em { font-size: 15px }
.genre { width: 18%; text-align: left }
.runtime { width: 11% }
.year { width: 48px; text-align: right }
.pick.active { height: var(--expanded) }
.open > :is(.pick, .entry-actions),
.open + .entry-wrap > :is(.pick, .entry-actions) { border-top-color: transparent }
.expanded .names { flex: none; width: 52%; gap: 4px }
.expanded > svg { margin-left: auto; color: white; filter: drop-shadow(0 1px 2px #000a) }
.pick.active .rank, .pick-trigger:hover ~ .compact strong { color: var(--signal) }
.still {
  position: absolute;
  inset: 50% 0 auto auto;
  height: var(--expanded);
  transform: translateY(-50%);
  width: 54%;
  z-index: -1;
  opacity: 0;
  overflow: hidden;
  background: linear-gradient(90deg, transparent, var(--wash));
  mask-image: linear-gradient(90deg, transparent, black 27%);
}
.still::after { content: ''; position: absolute; inset: 0; background: linear-gradient(90deg, transparent 82%, #0007) }
.pick.active .still { opacity: 1 }
.expanded .controls, .headline svg, .score svg { display: none }
.fallback {
  position: absolute;
  height: 84%;
  aspect-ratio: 2 / 3;
  top: 8%;
  right: 12%;
  border-radius: 5px;
  transform: rotate(4deg);
}
@container (width < 960px) {
  .marked .pick { --expanded: 150px }
  .featured .fallback { display: none }
  .entry-wrap:not(.featured) .score { margin-left: 6px }
  .entry-wrap:not(.featured) .score span { display: none }
  .entry-wrap:not(.featured) .score svg { display: inline; width: 11px; height: 11px; color: var(--signal); fill: currentColor }
}
@container (min-width: 960px) {
  .expanded > svg, .score span, .still::after { display: none }
  .pick { --expanded: clamp(194px, 16cqw, 228px) }
  .still {
    width: 71%;
    mask-image: linear-gradient(90deg, transparent, #0002 28%, black 65%);
  }
  /* The wide gradient already feathers the extension into the paper. */
  .still :deep(.panorama .extension) { opacity: 1; mask-image: none }
  .expanded { flex-direction: column; align-items: flex-start; justify-content: center; width: 52% }
  .expanded .names { width: 100%; gap: 6px }
  .headline, .expanded .controls { display: flex; align-items: center }
  .headline { gap: 10px }
  .headline strong { font: 650 clamp(27px, 2.7cqw, 38px)/1.12 var(--latin), var(--serif); letter-spacing: -.025em }
  .headline svg { display: block; color: var(--ink) }
  .pick-trigger:hover ~ .expanded .headline svg { color: var(--signal) }
  .expanded small { font-size: 14px }
  .score { display: inline-flex; align-items: center; gap: 5px; margin-left: 10px; color: var(--ink); font-weight: 600 }
  .score svg { display: block; width: 14px; height: 14px; color: var(--signal); fill: currentColor }
  .expanded .controls { position: relative; gap: 6px; min-height: 44px }
  .controls :is(button, a) { pointer-events: auto; border-radius: 24px }
  .controls a { width: auto; padding: 0 18px; font-size: 14px; font-weight: 550; background: var(--ink); color: var(--paper) }
  .controls a svg { width: 15px; fill: currentColor }
  .controls a:hover { background: var(--signal); color: var(--paper) }
  .controls button { color: var(--ink) }
  .controls button:enabled:hover { background: var(--wash) }
}
@container (max-width: 680px) {
  .pick { --expanded: 94px; height: 66px; --rank: 23px; gap: 10px; padding-inline: 0 8px }
  .with-progress .compact .names { line-height: 1.125; gap: 1px }
  .with-progress .compact .names::after { margin-top: 2px }
  .portrait { width: 31px; height: 44px }
  .rank { font-size: 19px }
  .genre, .runtime, .featured .names small span { display: none }
  .names em { font-size: 14px }
  .year { width: auto }
  .expanded .names { width: calc(65cqw - 33px); gap: 3px }
  .still.continuous ~ .expanded .names { max-width: calc(52cqw - 33px) }
  .still { width: 54%; mask-image: linear-gradient(90deg, transparent 4%, #0003 30%, black 59%) }
}
@container (max-width: 420px) {
  .marked .names small {
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    white-space: normal;
    word-break: keep-all;
    text-wrap: balance;
  }
  .marked .expanded .names em { display: none }
  .marked .expanded .names { width: 64% }
  .marked .still { mask-image: linear-gradient(90deg, transparent 14%, #0002 38%, black 74%) }
}
@container (max-width: 330px) {
  .names small { font-size: 12px }
  .expanded .names { width: calc(70cqw - 33px) }
  .still { width: 54% }
}
.still.continuous { width: 100%; background: none; mask-image: none }
.pick:is(.no-art, :has(.still > .placeholder)) .still { display: none }
.entry-wrap .pick:is(.no-art, :has(.still > .placeholder)) .expanded { width: 100% }
.entry-wrap .pick:is(.no-art, :has(.still > .placeholder)) .expanded .names { width: 100%; flex-shrink: 1 }
.pick:is(.no-art, :has(.still > .placeholder)) .expanded > svg { color: var(--quiet); filter: none }
.still.continuous::after { background: linear-gradient(90deg, transparent 89%, #0007) }
.pick:not(.active) .still.continuous {
  visibility: hidden;
  transition: opacity var(--duration) ease-out, visibility 0s var(--duration);
}
.row9-reduce .pick { --duration: 0ms }
@media (prefers-reduced-motion: reduce) {
  .pick { --duration: 0ms }
}
</style>
