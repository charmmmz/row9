<script setup lang="ts">
import { Bell, Search } from '@lucide/vue'
import { allowed, type Film } from './api'
import FilmFavorite from './FilmFavorite.vue'
import FilmSearchAction from './FilmSearchAction.vue'
import WatchLaterButton from './WatchLaterButton.vue'
import { showWatchLater } from './watchLater'

defineProps<{
  film: Film
  canSearch: boolean
  canFollow: boolean
  subscribed: boolean
  busy: boolean
  searchId?: string
  episode?: boolean
  season?: number
  number?: number
  subscriptionError?: boolean
}>()
defineEmits<{ find: []; subscribe: [] }>()
</script>

<template>
  <div class="film-actions" role="group" aria-label="影片操作">
    <slot />
    <FilmSearchAction
      v-if="canSearch"
      class="film-find"
      :search-id="searchId"
      :result-label="episode ? '本集结果' : film.type === 'TV' ? '本季结果' : undefined"
      :busy="busy"
      :hint="episode ? '查找本集' : film.type === 'TV' ? '查找本季' : '查找资源'"
      @find="$emit('find')"
    >
      <Search aria-hidden="true" />{{ busy ? '提交中…' : episode ? '查找本集' : '查找资源' }}
    </FilmSearchAction>
    <button
      v-if="canFollow"
      type="button"
      class="film-bell"
      :class="{ subscribed }"
      :title="
        subscribed
          ? '管理订阅'
          : subscriptionError
            ? '核对订阅状态'
            : film.type === 'TV'
              ? '订阅本季'
              : '添加订阅'
      "
      :aria-label="subscribed ? '管理订阅' : subscriptionError ? '核对订阅状态' : '添加订阅'"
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
  --action-line: var(--line);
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
  white-space: nowrap;
  border-radius: 11px;
  min-height: 68px;
  min-width: 0;
}
.film-actions > button:not(:first-of-type):before {
  content: '';
  position: absolute;
  height: 46%;
  width: 1px;
  background: var(--action-line);
  left: -3px;
  top: 27%;
}
.film-actions > :is(button, a) svg.lucide {
  width: 23px;
  height: 23px;
  stroke-width: 1.65;
}
.film-actions .fd-favorite span {
  display: inline-flex;
}
.film-actions > button[aria-pressed='true'] {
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
