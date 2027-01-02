<script setup lang="ts">
import { computed, onBeforeUnmount } from 'vue'
import { Ellipsis, Layers } from '@lucide/vue'
import { title } from './api'
import { listFormats, type Choice, type ShelfItem } from './library'
import Poster from './Poster.vue'
import FilmEntry from './FilmEntry.vue'
import FormatMark from './FormatMark.vue'
import FilmListFormats from './FilmListFormats.vue'

const props = defineProps<{
  number: number
  film: ShelfItem
  choice?: Choice
  selected: boolean
  list: boolean
  showTags: boolean
  copies: boolean
}>()
const emit = defineEmits<{ select: []; more: [el: HTMLElement, x: number, y: number] }>()
const formats = computed(() => props.showTags ? listFormats(props.choice, props.list ? 'list' : 'poster') : undefined)
const multi = computed(() => props.copies && (props.choice?.count || 0) > 1)
const secondary = computed(() => {
  const season = props.choice?.season
  const resolution = props.list && !formats.value ? props.choice?.resolution : ''
  const parts = [
    props.film.year,
    season ? '第 ' + season + ' 季' : resolution || (props.film.type === 'TV' ? '剧集' : ''),
  ]
  if (props.list && season && props.film.seasons?.[season]) parts.push(props.film.seasons[season] + ' 集')
  if ((!props.list || formats.value) && props.choice?.episode) parts.push('E' + String(props.choice.episode).padStart(2, '0'))
  if (props.list && multi.value) parts.push(props.choice!.count + ' 个版本')
  return parts.filter(Boolean).join(' · ')
})
let timer = 0,
  suppress = 0,
  x = 0,
  y = 0
function cancel() {
  clearTimeout(timer)
  timer = 0
}
function menu(e: MouseEvent | KeyboardEvent) {
  cancel()
  const el = e.currentTarget as HTMLElement
  if (Date.now() < suppress) return
  const r = el.getBoundingClientRect()
  const point = e instanceof MouseEvent && e.type === 'contextmenu' && e.clientX
  emit('more', el, point ? (e as MouseEvent).clientX : r.right, point ? (e as MouseEvent).clientY : r.bottom)
}
function hold(e: PointerEvent) {
  if (e.pointerType === 'mouse' || !e.isPrimary) return
  cancel()
  x = e.clientX
  y = e.clientY
  const el = e.currentTarget as HTMLElement
  timer = window.setTimeout(() => {
    suppress = Date.now() + 650
    emit('more', el, x, y)
  }, 460)
}
function move(e: PointerEvent) {
  if (timer && Math.hypot(x - e.clientX, y - e.clientY) > 10) cancel()
}
function choose() {
  if (Date.now() >= suppress) emit('select')
}
const events = {
  click: choose,
  contextmenu(e: MouseEvent) {
    e.preventDefault()
    menu(e)
  },
  keydown(e: KeyboardEvent) {
    if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) {
      e.preventDefault()
      menu(e)
    }
  },
  pointerdown: hold, pointermove: move, pointerup: cancel, pointerleave: cancel, pointercancel: cancel,
}
onBeforeUnmount(cancel)
</script>
<template>
  <article :class="list ? 'lib-line' : ['lib-item', { chosen: selected }]">
    <FilmEntry v-if="list" :film="film" :active="selected" :number="number"
      :summary="[secondary, choice?.size].filter(Boolean).join(' · ')"
      :data-film="film.key" :aria-description="formats?.label" v-on="events">
      <template v-if="formats" #marks><FilmListFormats :formats="formats" /></template>
    </FilmEntry>
    <button v-else type="button" class="lib-choose"
      :data-film="film.key" :aria-pressed="selected" :aria-label="'查看' + title(film)"
      :aria-description="[secondary, formats?.label].filter(Boolean).join(' · ')"
      v-on="events">
      <span class="lib-cover">
        <Poster :src="film.image" />
        <span class="lib-count" v-if="multi"><Layers />{{ choice?.count }}</span>
        <span v-if="formats" class="lib-stamps" :title="formats.label">
          <span v-if="formats.picture.length" class="lib-picture">
            <template v-for="badge in formats.picture" :key="badge.mark || badge.text">
              <FormatMark v-if="badge.mark" :name="badge.mark" />
              <span v-else class="lib-resolution">{{ badge.text }}</span>
            </template>
          </span>
          <FormatMark v-if="formats.audio" :name="formats.audio" />
        </span>
      </span>
      <span class="lib-caption">
        <strong :title="title(film)">{{ title(film) }}</strong>
        <small>{{ secondary }}</small>
      </span>
    </button>
    <button
      class="lib-icon lib-more"
      :aria-label="title(film) + '的快捷操作'"
      aria-haspopup="dialog"
      @click="menu"
    >
      <Ellipsis />
    </button>
  </article>
</template>
