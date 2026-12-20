<script setup lang="ts">
import { nextTick, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { Heart, ListPlus, SlidersHorizontal } from '@lucide/vue'
import { canUseWatchLater } from './watchLater'

const emit = defineEmits<{ draw: []; open: [] }>()
const route = useRoute()
const profile = ref<HTMLElement>()
const trigger = ref<HTMLButtonElement>()
const open = ref(false)

function outside(event: Event) {
  if (!profile.value?.contains(event.target as Node)) open.value = false
}
function close() {
  open.value = false
  trigger.value?.focus()
}
function navigate(direction: number) {
  open.value = true
  nextTick(() => {
    if (!profile.value) return
    const links = Array.from(profile.value.querySelectorAll('a'))
    const i = links.findIndex(link => document.activeElement === link)
    links[i < 0 && direction < 0 ? links.length - 1 : (i + direction + links.length) % links.length]?.focus()
  })
}
watch(() => route.fullPath, () => { open.value = false })
watch(open, (show, _, cleanup) => {
  if (!show) return
  emit('open')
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
    <button class="draw" aria-label="今晚放映" title="今晚放映" aria-haspopup="dialog"
      @click="emit('draw')">
      <svg width="21" height="14" viewBox="0 0 21 14" fill="none" stroke="currentColor"
        stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true">
        <path d="M2 0H19Q21 0 21 2V4.2a2.8 2.8 0 0 0 0 5.6V12Q21 14 19 14H2Q0 14 0 12V9.8a2.8 2.8 0 0 0 0-5.6V2Q0 0 2 0ZM13.86 0v2.1m0 4.06v2.1m0 3.64V14"/>
      </svg>
    </button>
    <div class="personal" ref="profile" @keydown.esc.stop.prevent="close"
      @keydown.down.prevent="navigate(1)" @keydown.up.prevent="navigate(-1)">
      <button ref="trigger" aria-label="99 个人菜单" title="99 个人菜单" :aria-expanded="open"
        aria-controls="personal-links" @click="open = !open">
        <img width="40" height="40" alt="" :src="'/static/img/row9/99.webp'" />
      </button>
      <div v-show="open" id="personal-links" @click="open = false">
        <RouterLink v-if="canUseWatchLater" to="/discover?list=watch-later"
          :aria-current-value="route.query.list === 'watch-later' ? 'page' : 'false'">
          <ListPlus />我的待播
        </RouterLink>
        <RouterLink to="/discover?list=saved" :aria-current-value="route.query.list === 'saved' ? 'page' : 'false'">
          <Heart />我的收藏
        </RouterLink>
        <RouterLink to="/settings"><SlidersHorizontal />设置</RouterLink>
      </div>
    </div>
  </div>
</template>

<style scoped>
.discovery-actions { display: flex; align-items: center; gap: 10px; margin-inline-start: 6px }
button { width: 44px; height: 44px; border-radius: 50% }
.draw { background: var(--wash); color: var(--signal) }
.draw svg { overflow: visible; transform: rotate(-16deg) }
.draw:hover { color: var(--ink) }
.personal { position: relative; display: flex }
.personal img {
  background: #d4a675;
  border-radius: 50%;
  outline: 1px solid color-mix(in srgb, var(--ink) 14%, transparent);
  outline-offset: -1px;
}
.personal button:is(:hover, [aria-expanded=true]) img { outline: 2px solid var(--signal) }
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
a {
  display: flex;
  justify-content: flex-start;
  gap: 12px;
  min-height: 44px;
  padding-inline: 12px;
  border-radius: 12px;
  font-size: 14px;
}
a:is(:hover, :focus-visible) { background: var(--wash); outline-offset: -2px }
a:last-child { position: relative; margin-top: 9px }
a:last-child::before { content: ''; position: absolute; inset: -5px 9px auto; height: 1px; background: var(--line) }
</style>
