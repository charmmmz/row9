<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { useQuery } from '@tanstack/vue-query'
import { Heart, ListPlus, Settings } from '@lucide/vue'
import { allowed, request, session, type Film } from './api'
import NowPlaying, { type Playback } from './NowPlaying.vue'
import { canUseWatchLater } from './watchLater'

const emit = defineEmits<{ draw: []; open: []; details: [film: Film] }>()
const route = useRoute()
const profile = ref<HTMLElement>()
const trigger = ref<HTMLButtonElement>()
const open = ref(false)
const avatar = '/static/img/row9/99.webp'
const canDiscover = allowed('探索')
const canViewPlayback = canDiscover && allowed('我的媒体库')
const { data, isError, isStale, refetch } = useQuery({
  queryKey: ['now-playing', session.scope],
  queryFn: ({ signal }) => request<{ items: Playback[] }>('discover/playing', signal),
  enabled: canViewPlayback,
  staleTime: 5000,
  gcTime: 0,
  retry: false,
  refetchOnWindowFocus: true,
  refetchInterval: query => query.state.data?.items.length && !query.state.error ? 30_000 : false,
})
const sessions = computed(() => canViewPlayback && !isError.value ? data.value?.items ?? [] : [])
const playing = computed(() => sessions.value.some(item => item.state === 'playing'))
const status = computed(() => playing.value ? '正在播放' : '已暂停')

function outside(event: Event) {
  if (!profile.value?.contains(event.target as Node)) open.value = false
}
function close() {
  open.value = false
  trigger.value?.focus()
}
function details(film: Film) {
  close()
  emit('details', { ...film, initialTab: film.initialTab ?? '概览' })
}
function navigate(direction: number) {
  open.value = true
  nextTick(() => {
    if (!profile.value) return
    const links = Array.from(profile.value.querySelectorAll<HTMLElement>('#personal-links :is(button, a)'))
    const i = links.findIndex(link => document.activeElement === link)
    links[i < 0 && direction < 0 ? links.length - 1 : (i + direction + links.length) % links.length]?.focus()
  })
}
watch(() => route.fullPath, () => { open.value = false })
watch(open, (show, _, cleanup) => {
  if (!show) return
  emit('open')
  if (canViewPlayback && isStale.value) void refetch({ cancelRefetch: false })
  document.addEventListener('pointerdown', outside)
  document.addEventListener('focusin', outside)
  cleanup(() => {
    document.removeEventListener('pointerdown', outside)
    document.removeEventListener('focusin', outside)
  })
})
</script>

<template>
  <div class="discovery-actions" role="group" aria-label="快捷操作">
    <button v-if="canDiscover && route.path === '/discover'" class="draw" aria-label="今晚放映" title="今晚放映" aria-haspopup="dialog"
      @click="emit('draw')">
      <svg width="21" height="14" viewBox="0 0 21 14" fill="none" stroke="currentColor"
        stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true">
        <path d="M2 0H19Q21 0 21 2V4.2a2.8 2.8 0 0 0 0 5.6V12Q21 14 19 14H2Q0 14 0 12V9.8a2.8 2.8 0 0 0 0-5.6V2Q0 0 2 0ZM13.86 0v2.1m0 4.06v2.1m0 3.64V14"/>
      </svg>
    </button>
    <RouterLink v-if="!canDiscover" class="avatar" to="/settings" aria-label="设置" title="设置">
      <img width="40" height="40" alt="" :src="avatar" />
    </RouterLink>
    <div v-else class="personal" ref="profile" @keydown.esc.stop.prevent="close"
      @keydown.down.prevent="navigate(1)" @keydown.up.prevent="navigate(-1)">
      <button class="avatar" ref="trigger" :aria-label="sessions.length ? '99 个人菜单，' + status : '99 个人菜单'"
        :title="sessions.length ? status : '99 个人菜单'" :aria-expanded="open"
        aria-controls="personal-links" @click="open = !open">
        <img width="40" height="40" alt="" :src="avatar" />
        <span v-if="sessions.length" class="wave" :class="{ playing }" aria-hidden="true"><i/><i/><i/></span>
      </button>
      <div v-show="open" id="personal-links" :class="{ 'with-playback': sessions.length }" @click="open = false">
        <NowPlaying v-if="open && sessions.length" :items="sessions" @details="details" @click.stop />
        <RouterLink v-if="canUseWatchLater" to="/discover?list=watch-later"
          :aria-current-value="route.query.list === 'watch-later' ? 'page' : 'false'">
          <ListPlus />我的待播
        </RouterLink>
        <RouterLink to="/discover?list=saved" :aria-current-value="route.query.list === 'saved' ? 'page' : 'false'">
          <Heart />我的收藏
        </RouterLink>
        <RouterLink to="/settings"><Settings />设置</RouterLink>
      </div>
    </div>
  </div>
</template>

<style scoped>
.discovery-actions { display: flex; align-items: center; gap: 10px; margin-inline-start: 6px }
button, .avatar { width: 44px; height: 44px; border-radius: 50% }
.draw { background: var(--wash); color: var(--signal) }
.draw svg { overflow: visible; transform: rotate(-16deg) }
.draw:hover { color: var(--ink) }
.personal { position: relative; display: flex }
.avatar { position: relative }
.avatar img {
  background: #d4a675;
  border-radius: 50%;
  outline: 1px solid color-mix(in srgb, var(--ink) 14%, transparent);
  outline-offset: -1px;
}
.avatar:is(:hover, [aria-expanded=true]) img { outline: 2px solid var(--signal) }
.wave {
  position: absolute;
  right: -1px;
  bottom: -1px;
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 2px;
  width: 22px;
  height: 22px;
  border-radius: 50%;
  border: 2px solid var(--paper);
  background: var(--signal);
}
.wave i { width: 2px; height: 10px; border-radius: 1px; background: var(--paper) }
.wave.playing i:first-child { transform: scaleY(.55) }
.wave.playing i:last-child { transform: scaleY(.7) }
.wave:not(.playing) i:nth-child(2) { display: none }
@media (prefers-reduced-motion: no-preference) {
  :where(html:not(.row9-reduce)) .wave.playing i { animation: equalizer .88s ease-in-out 2 }
  .wave.playing i:nth-child(2) { animation-duration: .68s; animation-delay: -.6s }
  .wave.playing i:last-child { animation-duration: .78s; animation-delay: -.3s }
}
@keyframes equalizer {
  50% { transform: scaleY(.25) }
}
#personal-links {
  position: absolute;
  top: calc(100% + 9px);
  right: 0;
  width: 182px;
  padding: 6px;
  z-index: 2;
  border-radius: 18px;
  border: 1px solid var(--line);
  background: var(--panel);
  box-shadow: 0 10px 36px #0002;
}
#personal-links.with-playback {
  width: min(316px, 100vw - 2 * var(--edge));
  max-height: calc(100dvh - 100px);
  overflow-y: auto;
  overscroll-behavior: contain;
}
#personal-links a {
  display: flex;
  justify-content: flex-start;
  gap: 12px;
  min-height: 44px;
  padding-inline: 12px;
  border-radius: 12px;
  font-size: 14px;
}
a:is(:hover, :focus-visible) { background: var(--wash); outline-offset: -2px }
a + a:last-child { position: relative; margin-top: 9px }
a + a:last-child::before { content: ''; position: absolute; inset: -5px 9px auto; height: 1px; background: var(--line) }
</style>
