<script setup lang="ts">
import { computed, ref } from 'vue'
import { ChevronDown, ChevronRight } from '@lucide/vue'
import { title, type Film, type Section } from './api'
import { previewBackdrop } from './artwork'
import { festivalDisplay } from './discoverModel'
import FilmCollection from './FilmCollection.vue'
import FramedStill from './FramedStill.vue'
import InlineReveal from './InlineReveal.vue'
import Poster from './Poster.vue'

const props = defineProps<{ section: Section }>()
const emit = defineEmits<{ details: [film: Film] }>()
const expanded = ref(false)
const display = computed(() => festivalDisplay(props.section))
const scene = computed(() => previewBackdrop(display.value.posters[0]))
</script>

<template>
  <section class="recents festival" :aria-label="section.title">
    <div class="block-title">
      <h2>
        <RouterLink to="/discover?list=festival" :aria-label="section.title + '，查看完整片单'">
          {{ section.title }} <ChevronRight aria-hidden="true" />
        </RouterLink>
      </h2>
      <small>取自个人片库</small>
    </div>
    <div class="showcase">
      <FramedStill v-if="scene" class="scene" :src="scene" mode="cover" priority="low" />
      <div class="copy">
        <div class="category">{{ display.label }}</div>
        <h3>{{ section.subtitle }}</h3>
        <div class="period">{{ display.caption }}</div>
      </div>
      <button type="button" class="inline-toggle" :aria-expanded="expanded" @click="expanded = !expanded">
        {{ expanded ? '收起片单' : '展开片单' }} <ChevronDown aria-hidden="true" />
      </button>
      <div class="fan">
        <button v-for="film in display.posters" :key="film.key" type="button"
          :title="title(film)" :aria-label="title(film) + '，查看详情'" @click="emit('details', film)">
          <Poster :src="film.image" />
          <span aria-hidden="true">{{ title(film) }}</span>
        </button>
      </div>
    </div>
    <InlineReveal :open="expanded">
      <FilmCollection class="program" :items="section.items" :list="false" year-only
        :style="{ '--count': section.items.length }" @details="emit('details', $event)" />
    </InlineReveal>
  </section>
</template>

<style scoped>
.festival { container: festival / inline-size }
h2 a { gap: 4px }
h2 svg { width: 18px }
h2 a:hover { color: var(--signal) }
.block-title small { color: var(--quiet) }
.showcase {
  display: grid;
  grid-template-columns: minmax(0, 1fr) min(55%, 470px);
  grid-template-rows: auto auto;
  grid-template-areas: 'copy posters' 'action posters';
  align-items: center;
  position: relative;
  isolation: isolate;
  overflow: hidden;
  border-radius: 14px;
  padding-inline: 6% max(4%, calc(23% - 158px));
  color: #fffbf0;
  background: radial-gradient(ellipse at 76% 28%, #855c37, #4f3426 35%, #261a18 77%);
}
.scene { opacity: .45; z-index: -2 }
.showcase::before {
  content: '';
  position: absolute;
  inset: 0;
  z-index: -1;
  background: linear-gradient(0deg, #0c0b0bbb, transparent 53%), linear-gradient(115deg, #150e11d9, #21151624 78%);
}
.copy { grid-area: copy; align-self: end; padding-top: 24px }
.category {
  display: flex;
  align-items: center;
  gap: 10px;
  font-size: clamp(12px, 2cqw, 14px);
  color: #ffe7d5;
  font-weight: 560;
  letter-spacing: .14em;
}
.category::before, .category::after { width: 29px; height: 2px; background: #ff9667 }
.category::before { content: '' }
.copy h3 {
  margin: 9px 0 12px;
  color: inherit;
  font: italic 500 clamp(43px, 9cqw, 72px)/1.04 var(--latin);
  letter-spacing: -.048em;
  overflow-wrap: anywhere;
  text-wrap: balance;
}
.period { font-size: clamp(13px, 2.08cqw, 15px); color: #f3efe6e6; font-variant-numeric: tabular-nums }
.inline-toggle {
  grid-area: action;
  align-self: start;
  justify-self: start;
  margin: clamp(18px, 3.8cqw, 29px) 0 24px;
  min-height: 44px;
  padding: 0 18px;
  font-size: 14px;
  font-weight: 560;
  color: #201915;
  background: #fffaf0;
  border-radius: 40px;
}
.inline-toggle:hover { background: #ffcfb7 }
.inline-toggle svg { width: 16px }
.fan { grid-area: posters; position: relative; width: 100%; aspect-ratio: 1.36 }
.fan button {
  position: absolute;
  left: 50%;
  top: 15%;
  width: 38%;
  aspect-ratio: 2/3;
  transform-origin: center 85%;
  border-radius: 7px;
  overflow: hidden;
  background: #38251f;
  box-shadow: 0 13px 25px #11080587, 0 2px 4px #130e0770;
}
.fan button:first-child { transform: translateX(-50%) rotate(-2deg); top: 8.5%; width: 40%; z-index: 1 }
.fan button:nth-child(2) { transform: translateX(-107%) rotate(-12deg) }
.fan button:nth-child(3) { transform: translateX(7%) rotate(12deg) }
.fan button:focus-visible { z-index: 2; outline: 3px solid #ff9667 }
@media (hover: hover) {
  .fan button:hover { z-index: 2; translate: 0 -4px }
}
.fan img { position: absolute; inset: 0; width: 100%; height: 100% }
.fan .placeholder, .fan img + span { display: none }
.fan button:has(.placeholder) { background: linear-gradient(135deg, #663f32, #271b19); border: 1px solid #fff2 }
.fan button .placeholder + span {
  margin: 0 8%;
  font: 600 clamp(13px, 2cqw, 20px)/1.2 var(--latin);
  display: -webkit-box;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 5;
  overflow: hidden;
  overflow-wrap: anywhere;
  text-wrap: balance;
}
/* A failed side poster only has the outer portion available for its title. */
.fan button:nth-child(2) > span:last-child { margin-inline: 5% 43% }
.fan button:nth-child(3) > span:last-child { margin-inline: 43% 5% }
.program { --poster-columns: var(--count); padding: 20px 4px 4px }
@container festival (max-width: 720px) {
  .program { --poster-columns: 3 }
}
@container festival (max-width: 530px) {
  .showcase {
    grid-template-columns: minmax(0, 1fr);
    grid-template-rows: auto auto auto;
    grid-template-areas: 'copy' 'posters' 'action';
    padding: 0 5%;
    text-align: center;
  }
  .copy { padding-top: 8% }
  .category { justify-content: center; font-size: 13px }
  .category::after { content: '' }
  .copy h3 { font-size: clamp(42px, 13cqw, 61px); margin: 5px 0 8px }
  .fan { margin-top: 10px; aspect-ratio: 1.2 }
  .fan button { width: 41% }
  .fan button:first-child { width: 46% }
  .inline-toggle { justify-self: center; margin: 14px 0 26px }
}
</style>
