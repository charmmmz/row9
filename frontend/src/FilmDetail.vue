<script setup lang="ts">
import { computed, nextTick, onUnmounted, ref, shallowRef } from 'vue'
import { type Film } from './api'
import type { FilmTab, FilmographyPosition, OverviewPosition } from './filmDetail'
import FilmPanel from './FilmPanel.vue'

const props = defineProps<{
  film: Film
  inline?: boolean
  start?: FilmTab
  full?: boolean
  dismissible?: boolean
  pending?: boolean
  message?: string
  returnToSearch?: boolean
}>()
const emit = defineEmits<{ close: []; backToSearch: []; dismiss: []; resolution: [value: string];target:[film:Film] }>()
const media = matchMedia('(max-width:800px)')
const mobile = ref(media.matches)
const expanded = ref(!!props.full)
type Step = {
  parent?: Film
  overview: OverviewPosition
  expanded: boolean
  top: number
  inset: number
  hero: number
}
const trail = shallowRef<Step[]>([])
const child = shallowRef<Film>()
const restore = shallowRef<OverviewPosition>()
const current = computed(() => child.value || props.film)
const panel = ref<InstanceType<typeof FilmPanel>>()
const container = ref<HTMLElement>()
const half = computed(() => mobile.value && !expanded.value)
function resize() {
  // A resize must not unmount the selected tab by switching to the half sheet.
  if (media.matches) expanded.value = true
  mobile.value = media.matches
}
media.addEventListener('change', resize)
onUnmounted(() => media.removeEventListener('change', resize))
function top() {
  nextTick(() => {
    const target = container.value
    if (!target) return
    const dialog = target.closest('dialog')
    if (dialog) dialog.scrollTop = 0
    else if (target.getBoundingClientRect().top < 0) target.scrollIntoView({ block: 'start' })
    target.querySelector<HTMLElement>('.fd-exit')?.focus({ preventScroll: true })
  })
}
function expand(value: boolean) {
  expanded.value = value
  top()
}
function related(film: Film, works?: FilmographyPosition) {
  const target = container.value
  if (!panel.value || !target) return
  const step: Step = {
    parent: child.value,
    overview: panel.value.overviewPosition(works),
    expanded: expanded.value,
    top: target.closest('dialog')?.scrollTop ?? window.scrollY,
    inset: target.querySelector('.fd-inset')?.scrollTop ?? 0,
    hero: target.querySelector('.fd-hero')?.scrollTop ?? 0,
  }
  // Bound the trail without keeping hidden panels, requests or dialogs alive.
  const history = trail.value
  trail.value = history.length < 9 ? [...history, step] : [history[0], ...history.slice(2), step]
  restore.value = undefined
  child.value = film
  top()
}
function previous() {
  const step = trail.value.at(-1)
  if (!step) {
    if (props.returnToSearch) emit('backToSearch')
    return
  }
  trail.value = trail.value.slice(0, -1)
  restore.value = step.overview
  child.value = step.parent
  expanded.value = mobile.value || step.expanded
  nextTick(() => {
    const target = container.value
    if (!target || restore.value !== step.overview) return
    const dialog = target.closest('dialog')
    if (dialog) dialog.scrollTop = step.top
    else window.scrollTo({ top: step.top, behavior: 'instant' })
    const inset = target.querySelector('.fd-inset')
    const hero = target.querySelector('.fd-hero')
    if (inset) inset.scrollTop = step.inset
    if (hero) hero.scrollTop = step.hero
    if (target.querySelector('dialog[open]')) return
    const trigger = step.overview.works
      ? target.querySelector<HTMLElement>('.faces [data-credit-id="' + CSS.escape(step.overview.works.id) + '"]')
      : target.querySelector<HTMLElement>('.fd-recs [data-collection-key="' + CSS.escape(step.overview.related) + '"]')
    const focus = trigger || target.querySelector<HTMLElement>('.fd-exit')
    focus?.focus({ preventScroll: true })
  })
}
function back() {
  if (panel.value?.back()) return
  if (trail.value.length || props.returnToSearch) previous()
  else if (expanded.value) expand(false)
  else emit('close')
}
function entry() {
  const currentEntry = panel.value?.entry() ?? { film: current.value, tab: props.start ?? '概览' }
  return { ...currentEntry, full: expanded.value }
}
defineExpose({ back, entry, manageSubscription:()=>panel.value?.manageSubscription() })
</script>
<template>
  <div
    class="film-detail"
    ref="container"
    :class="{ 'detail-wide': expanded, 'detail-half': half, 'detail-inline': inline }"
    @keydown.esc.stop.prevent="back"
  >
    <FilmPanel
      ref="panel"
      :key="current.key + ':' + trail.length"
      :seed="current"
      :has-back="!!trail.length"
      :back-to-search="returnToSearch"
      :restore="restore"
      :expanded="expanded"
      :mobile="mobile"
      :half="half"
      :start="!trail.length && !restore ? start : '概览'"
      :dismissible="dismissible && !trail.length"
      :pending="pending"
      :message="message"
      @expand="expand"
      @close="emit('close')"
      @previous="previous"
      @related="related"
      @target="emit('target',$event)"
      @dismiss="emit('dismiss')"
      @resolution="!trail.length && emit('resolution', $event)"
    />
  </div>
</template>
<style src="./filmDetail.css"></style>
