<script setup lang="ts">
import { Bell, Search } from '@lucide/vue'
import { computed } from 'vue'
import { resourceLabels } from './filmCommands'
import { allowed, type Film } from './api'
import FilmFavorite from './FilmFavorite.vue'
import FilmSearchAction from './FilmSearchAction.vue'
import WatchLaterButton from './WatchLaterButton.vue'
import { showWatchLater } from './watchLater'

const props = defineProps<{
  film: Film
  canSearch: boolean
  canFollow: boolean
  subscribed: boolean
  busy: boolean
  searchId?: string
  episode?: boolean
  seasonSearch?: boolean
  season?: number
  number?: number
  subscriptionError?: boolean
}>()
defineEmits<{ find: []; subscribe: [] }>()
const labels = computed(() => resourceLabels(props.seasonSearch ? props.season : undefined,
  props.episode ? props.number : undefined))
const subscriptionLabel = computed(() => props.subscribed ? '管理订阅' : props.subscriptionError
  ? '核对订阅状态' : props.film.type === 'TV' ? '订阅本季' : '添加订阅')
</script>

<template>
  <div class="film-actions" role="group" aria-label="影片操作">
    <slot />
    <FilmSearchAction
      v-if="canSearch"
      class="film-find"
      :search-id="searchId"
      :result-label="labels.result"
      :busy="busy"
      :hint="labels.action"
      @find="$emit('find')"
    >
      <Search aria-hidden="true" />{{ busy ? '提交中…' : labels.action }}
    </FilmSearchAction>
    <button
      v-if="canFollow"
      type="button"
      class="film-bell"
      :class="{ subscribed }"
      :title="subscriptionLabel"
      :aria-label="subscriptionLabel"
      :aria-pressed="subscriptionError && !subscribed ? undefined : subscribed"
      @click="$emit('subscribe')"
    >
      <Bell aria-hidden="true" :fill="subscribed ? 'currentColor' : 'none'" />
      {{ subscribed ? '已订阅' : subscriptionError ? '待核对' : '订阅' }}
    </button>
    <WatchLaterButton
      v-if="showWatchLater(film)"
      :film="film"
      :season="season"
      :number="number"
    />
    <FilmFavorite v-if="allowed('探索')" :film="film" />
  </div>
</template>

<style>
.film-actions {
  --action-ink: var(--ink);
  --action-tint: var(--wash);
  --action-active: var(--signal);
  display: flex;
  position: relative;
  align-items: center;
  flex-wrap: wrap;
  gap: 0 5px;
}
.film-actions:not(:has(> button, > a)) {
  display: none;
}
.film-actions > :is(button, a) {
  position: relative;
  display: inline-flex;
  flex: 1 1 0;
  flex-direction: column;
  justify-content: center;
  color: var(--action-ink);
  align-items: center;
  gap: 8px;
  font-size: clamp(11.5px, 3.7cqw, 13px);
  font-weight: 520;
  letter-spacing: 0.015em;
  line-height: 1.35;
  text-align: center;
  white-space: normal;
  text-wrap: balance;
  overflow-wrap: anywhere;
  border-radius: 11px;
  min-height: 68px;
  min-width: 44px;
}
.film-actions > :is(button, a) svg.lucide {
  width: 23px;
  height: 23px;
  stroke-width: 1.65;
}
.film-actions .fd-favorite span {
  display: inline-flex;
}
.film-actions > button[aria-pressed='true'] svg {
  color: var(--action-active);
}
.film-actions .film-bell.subscribed svg {
  fill: color-mix(in srgb, currentColor 18%, transparent);
}
.film-actions .fd-warning {
  flex-basis: 100%;
  order: 1;
  font-size: 13px;
  color: var(--action-ink);
}
@media (hover: hover) {
  .film-actions > :is(button, a):not(:disabled):hover {
    background: var(--action-tint);
  }
}
</style>
