<script setup lang="ts">
import Poster from './Poster.vue'
import type { Film } from './api'

defineProps<{ items: Playback[] }>()
const emit = defineEmits<{ details: [film: Film] }>()
export type Playback = {
  film?: Film | null
  title: string
  subtitle: string
  device: string
  client: string
  state: 'paused' | 'playing'
  position_seconds: number
  duration_seconds: number
  image: string
}
function clock(seconds: number) {
  const value = Math.max(0, Math.floor(seconds))
  const hours = Math.floor(value / 3600)
  const minutes = Math.floor(value / 60) % 60
  return [hours || null, hours ? String(minutes).padStart(2, '0') : minutes, String(value % 60).padStart(2, '0')]
    .filter(n => n != null).join(':')
}
function progressTitle(item: Playback) {
  return clock(item.position_seconds) + ' / ' + clock(item.duration_seconds)
}
</script>

<template>
  <section aria-label="正在播放">
    <div class="line"><strong>正在播放</strong><span>{{ items.length }} 台设备</span></div>
    <div class="sessions">
      <article v-for="(item, index) in items" :key="[item.device, item.client, index].join('-')">
        <Poster :src="item.image" />
        <div class="copy">
          <div class="line">
            <button v-if="item.film" type="button" aria-haspopup="dialog"
              :title="[item.title || item.film.title, item.duration_seconds > 0 && progressTitle(item)].filter(Boolean).join(' · ')"
              :aria-label="[item.title || item.film.title, item.device, '查看详情'].filter(Boolean).join('，')"
              @click="emit('details', item.film)">{{ item.title || item.film.title }}</button>
            <strong v-else :title="item.title">{{ item.title || '正在播放' }}</strong>
            <span v-if="item.state === 'paused'">已暂停</span>
            <span v-else>{{ clock(item.position_seconds) }}</span>
          </div>
          <p>{{ [item.subtitle, item.device, item.client].filter(Boolean).join(' · ') }}</p>
          <progress v-if="item.duration_seconds > 0" :aria-label="item.title + ' 的播放进度'"
            :title="progressTitle(item)"
            :value="item.position_seconds" :max="item.duration_seconds" />
        </div>
      </article>
    </div>
  </section>
</template>

<style scoped>
section { padding: 9px 12px 13px; border-bottom: 1px solid var(--line); margin-bottom: 5px; color: var(--quiet); font-size: 12px }
.line { display: flex; align-items: center; justify-content: space-between; gap: 8px }
.line span { flex: none; font-variant-numeric: tabular-nums }
.sessions { max-height: 40dvh; overflow-y: auto; margin: 0 -8px -6px }
article { position: relative; display: flex; align-items: center; gap: 12px; margin-top: 6px; padding: 6px 8px; border-radius: 12px }
article:has(button:is(:hover, :focus-visible)) { background: var(--wash) }
/* Keep the progress bar accessible while making the whole row the title's hit area. */
button { display: block; text-align: left; font-weight: bold }
button::after { content: ''; position: absolute; inset: 0; border-radius: 12px }
button:active { transform: none }
button:focus-visible { outline: none }
button:focus-visible::after { outline: 2px solid var(--signal); outline-offset: -2px }
article > :first-child { width: 36px; height: 54px; object-fit: cover; border-radius: 5px; flex: none }
.copy { min-width: 0; flex: 1 }
strong, button, p { overflow: hidden; white-space: nowrap; text-overflow: ellipsis }
strong, button { font-size: 14px; color: var(--ink) }
p { margin: 3px 0 0 }
progress {
  appearance: none;
  display: block;
  width: 100%;
  height: 3px;
  border: none;
  border-radius: 2px;
  overflow: hidden;
  background: var(--line);
  margin-top: 7px;
}
progress::-webkit-progress-bar { background: var(--line) }
progress::-webkit-progress-value { background: var(--signal) }
progress::-moz-progress-bar { background: var(--signal) }
</style>
