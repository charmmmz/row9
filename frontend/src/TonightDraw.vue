<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, shallowRef, watch } from 'vue'
import { useQuery } from '@tanstack/vue-query'
import { ArrowUpRight, Info, RotateCcw, SlidersHorizontal, X } from '@lucide/vue'
import { playLink, request, serverName, subtitle, title, validFilmId, type Discovery, type Film } from './api'
import { previewBackdrop } from './artwork'
import { useReducedMotion } from './motion'
import type { Catalog } from './filmDetail'
import { assignSeats, drawThree, tonightDeck, type DrawPreferences } from './tonight'
import { showWatchLater } from './watchLater'
import FramedStill from './FramedStill.vue'
import LoadingStatus from './LoadingStatus.vue'
import ResourceModal from './ResourceModal.vue'
import Row9Lettering from './Row9Lettering.vue'
import TicketPreferences from './TicketPreferences.vue'
import TicketStub from './TicketStub.vue'
import WatchLaterButton from './WatchLaterButton.vue'

const emit = defineEmits<{ close: []; details: [film: Film] }>()
const { data, isFetching, error, refetch } = useQuery({
  queryKey: ['discover'],
  queryFn: ({ signal }) => request<Discovery>('discover', signal),
})
const deck = computed(() => tonightDeck(data.value?.sections ?? []))
const preferences = ref<DrawPreferences>({ duration: '不限', genre: '不限', mood: '不限' })
const editing = ref(false)
const options = ref(false)
const panel = ref<HTMLDialogElement>()
const heading = ref<HTMLElement>()
const hand = shallowRef<Film[]>([])
const round = ref(0)
const canShuffle = ref(false)
const selection = ref<number>()
const reduced = useReducedMotion()
const effect = ref<'deal' | 'turn'>()
watch(reduced, enabled => { if (enabled) effect.value = undefined })
const pick = computed(() => selection.value == null ? undefined : hand.value[selection.value])
const seats = [8, 9, 10]
const horizon = '/static/img/row9/horizon-dark.webp'
const seatLabel = (seat: number) => '第 9 排，' + seat + ' 座'
const id = computed(() => String(pick.value?.tmdbid || ''))
const { data: catalog } = useQuery({
  queryKey: computed(() => ['film-info', 'MOV:' + id.value] as const),
  enabled: computed(() => validFilmId(id.value)),
  queryFn: ({ signal }) => request<Catalog>('films/MOV/' + id.value + '/info', signal),
  staleTime: 600000,
  retry: false,
})
const note = computed(() => {
  if (selection.value == null) return hand.value.length ? '选一张电影票，揭晓片名' : '该类型的影片不足三部'
  const director = catalog.value?.directors?.[0]
  return director ? '导演 · ' + director : seatLabel(seats[selection.value])
})
function deal(previous: Film[] = []) {
  const { cards, canShuffle: more } = drawThree(deck.value, preferences.value, previous)
  effect.value = previous.length && !reduced.value ? 'deal' : undefined
  selection.value = undefined
  hand.value = assignSeats(cards)
  canShuffle.value = more
  round.value++
}
function reveal(index: number) {
  effect.value = reduced.value ? undefined : 'turn'
  selection.value = index
}
watch(deck, () => { if (!pick.value) deal() }, { immediate: true })
watch(selection, () => nextTick(() => {
  panel.value?.scrollTo(0, 0)
  heading.value?.focus({ preventScroll: true })
}))
function apply(choice: DrawPreferences) {
  editing.value = false
  preferences.value = choice
  deal()
}
function details() {
  options.value = false
  if (pick.value) emit('details', pick.value)
}

let holdTimer: ReturnType<typeof setTimeout> | undefined
let start: { x: number; y: number } | undefined
function cancelPress() {
  clearTimeout(holdTimer)
  start = undefined
}
function menu() {
  cancelPress()
  if (pick.value && playLink(pick.value)) options.value = true
}
function press(e: PointerEvent) {
  if (e.pointerType === 'mouse' || !e.isPrimary) return
  cancelPress()
  start = { x: e.clientX, y: e.clientY }
  holdTimer = setTimeout(menu, 500)
}
function move(e: PointerEvent) {
  if (start && Math.hypot(start.x - e.clientX, start.y - e.clientY) > 10) cancelPress()
}
onMounted(() => panel.value?.showModal())
onBeforeUnmount(() => {
  cancelPress()
  panel.value?.close()
})
</script>

<template>
  <dialog ref="panel" class="screening" aria-label="今晚放映" @cancel.prevent="emit('close')"
    @keydown.stop @click.self="emit('close')">
    <div class="program" :class="{ ready: pick || deck.length >= 3 }">
      <header>
        <div ref="heading" tabindex="-1" autofocus>
          <h2>{{ pick ? '今晚放映' : '今晚看什么' }}</h2>
          <p v-if="pick || deck.length >= 3">{{ note }}</p>
        </div>
        <button aria-label="关闭" title="关闭" @click="emit('close')"><X /></button>
      </header>
      <div v-if="!pick && deck.length < 3" class="empty">
        <LoadingStatus v-if="isFetching" label="正在加载影片" />
        <template v-else>
          <p role="status">{{ error ? '暂时无法加载影片' : '推荐影片不足三部' }}</p>
          <button @click="refetch()">重试</button>
        </template>
      </div>
      <template v-else>
        <div class="stage" :class="effect">
          <div class="hand" :key="round" :class="{ revealed: pick, shortage: !hand.length }"
            :inert="!!pick || !hand.length" :aria-hidden="!!pick || !hand.length">
            <button v-for="(seat, i) in seats" :key="seat" class="paper back"
              :class="{ chosen: selection === i }" :style="{ '--index': i }"
              :aria-label="seatLabel(seat) + '，揭晓电影'" :disabled="!!pick || !hand[i]"
              @click="reveal(i)">
              <span class="landscape">
                <img :src="horizon" alt="" />
                <Row9Lettering theme="dark" />
              </span>
              <TicketStub :seat="seat" />
            </button>
          </div>
          <!-- Keep only this hand's three framed stills warm. Hidden titles cannot spoil the draw. -->
          <button v-for="(film, i) in hand" :key="film.key" class="paper face"
            :class="{ shown: i === selection }" :inert="i !== selection"
            :aria-label="title(film) + '，' + seatLabel(seats[i]) + '，查看影片详情'"
            :title="playLink(film) ? '查看影片详情 · 右键或长按打开播放器' : '影片详情'"
            @click="!options && details()" @contextmenu.prevent="menu" @keydown.shift.f10.prevent="menu"
            @pointerdown="press" @pointermove="move" @pointerup="cancelPress"
            @pointercancel="cancelPress" @pointerleave="cancelPress">
            <span class="face-main">
              <span class="scene" :style="{ backgroundImage: 'url(' + horizon + ')' }">
                <FramedStill v-if="previewBackdrop(film)" :src="previewBackdrop(film)" mode="ticket" priority="low" />
                <Row9Lettering theme="dark" />
              </span>
              <span class="caption">
                <strong>{{ title(film) }}</strong>
                <em v-if="subtitle(film)">{{ subtitle(film) }}</em>
                <span>{{ [film.year, film.runtime_minutes && film.runtime_minutes + ' 分钟', film.genres?.[0]].filter(Boolean).join(' · ') }}</span>
                <progress v-if="film.progress_percent" :value="film.progress_percent" max="100" aria-label="观看进度" />
              </span>
            </span>
            <TicketStub :seat="seats[i]" vertical />
          </button>
        </div>
        <div v-if="!pick" class="buttons">
          <button @click="editing = true"><SlidersHorizontal />调整偏好</button>
          <button v-if="!hand.length" class="accent" @click="apply({ ...preferences, genre: '不限' })">查看全部类型</button>
          <button v-else-if="canShuffle" class="shuffle" @click="deal(hand)"><RotateCcw />换一批</button>
        </div>
        <div v-else class="buttons">
          <button @click="deal([pick])"><RotateCcw />再抽一次</button>
          <WatchLaterButton v-if="showWatchLater(pick) && pick.item_id" :key="pick.key" :film="pick" placement="tonight" />
          <a v-else-if="playLink(pick)" class="action" :href="playLink(pick)" target="_blank" rel="noopener noreferrer">
            <ArrowUpRight />打开 {{ serverName(pick) }}
          </a>
          <button v-else class="action" @click="details">影片详情</button>
        </div>
      </template>
    </div>
    <TicketPreferences v-if="editing" :initial="preferences" @close="editing = false" @apply="apply" />
    <ResourceModal v-if="options && pick" :title="title(pick)" @close="options = false">
      <div class="choices">
        <button @click="details"><Info />影片详情</button>
        <a :href="playLink(pick)" target="_blank" rel="noopener noreferrer" @click="options = false">
          <ArrowUpRight />打开 {{ serverName(pick) }}
        </a>
      </div>
    </ResourceModal>
  </dialog>
</template>
<style scoped>
.screening {
  width: min(576px, calc(100% - 24px));
  max-height: 94dvh;
  border-radius: 30px;
  overflow: auto;
  overscroll-behavior: contain;
  background: var(--panel);
}
.program { display: grid; grid-template-columns: minmax(0, 1fr); padding: clamp(16px, 4vw, 28px); gap: 24px }
header, .buttons { display: flex; justify-content: space-between; gap: 8px }
header div { outline: none }
h2 { font-size: clamp(26px, 5vw, 30px) }
header p { margin-top: 6px; font-size: 14px; color: var(--quiet); overflow-wrap: anywhere }
header button { width: 36px; height: 36px; flex: none; border-radius: 50%; background: var(--wash) }
.empty { min-height: 180px; display: grid; justify-items: center; align-content: center; gap: 10px }
.empty button { min-height: 44px; color: var(--signal) }
.stage {
  container-type: inline-size;
  display: grid;
  align-items: center;
  position: relative;
  min-width: 0;
  filter: drop-shadow(0 3px 5px #0003);
}
.hand, .face { grid-area: 1 / 1; min-width: 0 }
.hand {
  --gap: 10px;
  --leaf: calc((100cqw - 2 * var(--gap)) / 3);
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  align-items: center;
  min-height: 64.23cqw;
  gap: var(--gap);
}
.paper {
  display: grid;
  position: relative;
  gap: 0;
  overflow: hidden;
  border-radius: var(--cut);
  background: linear-gradient(135deg, #f7ebd1, #ebdec4);
  color: #261f1a;
  backface-visibility: hidden;
  user-select: none;
  -webkit-user-select: none;
  -webkit-touch-callout: none;
}
.paper:focus-visible { outline: 3px solid var(--red); outline-offset: -4px }
.paper::after { content: ''; position: absolute; pointer-events: none }
.back {
  --cut: calc(var(--leaf) * .061);
  --fold: calc(var(--leaf) * 1.225);
  width: 100%;
  grid-template-columns: 1fr;
  grid-template-rows: var(--fold) calc(var(--leaf) * .63);
  mask-image: radial-gradient(circle at 0 var(--fold), transparent calc(var(--cut) - .5px), black var(--cut)),
    radial-gradient(circle at 100% var(--fold), transparent calc(var(--cut) - .5px), black var(--cut));
  mask-composite: intersect;
}
.back::after { top: var(--fold); inset-inline: 0; border-top: 1px dashed #261f1a73 }
.landscape {
  --lettering-height: calc(var(--leaf) * .18);
  display: flex;
  position: relative;
  align-self: start;
  justify-content: center;
  height: calc(var(--leaf) * 1.16);
  padding-top: calc(var(--leaf) * .09);
  overflow: hidden;
}
.landscape img {
  position: absolute;
  width: 100cqw;
  max-width: none;
  left: calc(-1 * var(--index) * (var(--leaf) + var(--gap)));
  top: calc(-.035 * var(--leaf));
}
.lettering { filter: drop-shadow(0 1px 3px #0008) }
.shortage { opacity: .4 }
.revealed .back { opacity: 0 }
.face {
  --cut: 2.4cqw;
  position: absolute;
  visibility: hidden;
  width: 100%;
  grid-template-columns: 76% 24%;
  mask-image: radial-gradient(circle at 76% 0, transparent calc(var(--cut) - .5px), black var(--cut)),
    radial-gradient(circle at 76% 100%, transparent calc(var(--cut) - .5px), black var(--cut));
  mask-composite: intersect;
}
.face::after { left: 76%; inset-block: 0; border-left: 1px dashed #261f1a73 }
.face.shown { position: relative; visibility: visible }
.face-main { min-width: 0; display: flex; flex-direction: column; align-self: stretch }
.scene {
  --lettering-height: min(27px, 6.3cqw);
  position: relative;
  display: block;
  aspect-ratio: 2.6;
  background: center / cover;
}
.scene::after { content: ''; position: absolute; inset: 0; background: linear-gradient(145deg, #0008, transparent 48%) }
.scene .lettering { position: absolute; top: 3.4cqw; left: 3.4cqw; z-index: 1 }
.caption {
  display: flex;
  flex-direction: column;
  justify-content: center;
  text-align: left;
  gap: 3px;
  padding: 4.4cqw;
  min-height: 35cqw;
  overflow-wrap: anywhere;
}
.caption strong, .caption em {
  display: -webkit-box;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 2;
  overflow: hidden;
}
.caption strong { font: 650 clamp(20px, 6cqw, 28px)/1.16 var(--latin), var(--serif) }
.caption em { font-size: clamp(15px, 4.2cqw, 18px); line-height: 1.2; color: #261f1acc }
.caption span { margin-top: 12px; font-size: 13px; font-weight: 520 }
progress { width: 100%; height: 5px; accent-color: #a64224; margin-top: 4px }
.buttons { position: relative; align-items: center; font-size: 14px; flex-wrap: wrap; font-weight: 530 }
.buttons > button:first-child { color: var(--quiet) }
.buttons > button, .buttons > a, .buttons :deep(.film-queue), .choices > * { min-height: 44px }
.shuffle, .action, .buttons :deep(.film-queue) { border-radius: 24px; padding-inline: 18px }
.shuffle { border: 1px solid color-mix(in srgb, var(--ink) 18%, transparent) }
.action, .buttons :deep(.film-queue) { color: var(--paper); background: var(--ink) }
.buttons :deep(.film-queue[aria-pressed=true]) { background: var(--signal) }
.buttons :deep(.film-queue:disabled) { opacity: .56 }
.buttons :deep(.fd-warning) {
  position: static; transform: none; width: 100%; justify-content: center; text-align: center;
}
.choices { display: grid }
.choices > * { justify-content: flex-start; gap: 12px }
@media (hover: hover) {
  .buttons > button:first-child:hover, .choices > :hover, header button:hover { color: var(--signal) }
  .shuffle:hover { background: var(--wash) }
  .hand:not(.revealed) button:enabled:hover { filter: brightness(1.08) }
}
@media (prefers-reduced-motion: no-preference) {
  .deal .hand { animation: deal 150ms ease-out }
  .turn { --flip: 320ms ease-in-out }
  .turn .back:not(.chosen) { transition: opacity 120ms ease-out }
  .turn .chosen { animation: turn var(--flip) }
  .turn .shown { animation: reveal var(--flip) }
}
@keyframes deal { from { opacity: .55 } }
@keyframes turn {
  from { opacity: 1 }
  50% { transform: translateX(calc((1 - var(--index)) * (100% + var(--gap)))) perspective(900px) rotateY(-90deg) }
  to { opacity: 1; transform: translateX(calc((1 - var(--index)) * (100% + var(--gap)))) perspective(900px) rotateY(-180deg) }
}
@keyframes reveal { from { transform: perspective(900px) rotateY(180deg) } }
@media (max-height: 550px) and (min-width: 600px) {
  .screening:has(.ready) { width: min(720px, calc(100% - 24px)) }
  .ready { grid-template-columns: minmax(0, 1fr) 210px; padding-block: 16px; align-items: end }
  .stage { grid-area: 1 / 1 / 3 }
  .buttons { flex-direction: column; align-self: start }
}
@media (max-width: 375px) {
  .program { gap: 16px }
  .buttons { font-size: 13px }
  .buttons :deep(.film-queue), .action, .shuffle { padding-inline: 11px }
}
</style>
