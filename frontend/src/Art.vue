<script setup lang="ts">
import FramedStill from './FramedStill.vue'
import { computed, ref } from 'vue'
import type { Film } from './api'
import type { DetailShade } from './framing'
import { backdrop, cachedLibraryBackdrop } from './artwork'
import Poster from './Poster.vue'

const props = defineProps<{ item: Film; library?: Partial<Film>; fallback?: Film; checking?: boolean; detail?: boolean; standby?: boolean }>()
const emit = defineEmits<{ settled: []; shade: [value?: DetailShade] }>()
const failed = ref(new Set<string>())
const ready = ref(false)
const detailPoster = computed(() => !props.library?.image &&
  String(props.item.tmdbid).startsWith('DB:') && props.fallback?.image)
// A refresh can finish before image.decode(). Only the opening revision skips the fade.
const cached = props.detail ? cachedLibraryBackdrop(props.item, props.library?.backdrop) : ''
// Keep the artwork the user opened, even when the catalog supplies a different backdrop.
const source = computed<string>((previous) => {
  if (previous && (ready.value || props.checking) && !failed.value.has(previous)) return previous
  if (props.checking) return failed.value.has(cached) ? '' : cached
  const jellyfin = props.item.media_server === 'jellyfin' && props.item.item_id
  const local = props.library?.backdrop || (jellyfin ? backdrop({ ...props.item, backdrop: undefined }) : '')
  const seed = backdrop(props.item)
  return [local, local && seed.startsWith('/mediaserver/image?') ? '' : seed, props.fallback && backdrop(props.fallback)]
    .find(url => url && !failed.value.has(url)) || ''
})
function onError() {
  failed.value.add(source.value)
  ready.value = false
  if (!source.value) emit('settled')
}
</script>
<template>
  <div class="scene" aria-hidden="true">
    <div class="orbit-lines"></div>
    <div class="print" v-if="(!source && !checking) || standby">
      <Poster :src="detailPoster || library?.image || item.image" :fallback="detailPoster ? item.image : fallback?.image" />
    </div>
    <FramedStill
      v-if="source"
      class="shot"
      :class="{ ready, cached: source === cached }"
      :src="source"
      :mode="detail ? 'detail' : 'cover'"
      @shade="emit('shade', $event)"
      @load="ready = true; emit('settled')"
      @error="onError"
    />
  </div>
</template>
<style scoped>
.scene {
  position: absolute;
  inset: 0;
  overflow: hidden;
  background: radial-gradient(ellipse at 78% 10%, #656f72, #21292e 83%);
}
.shot {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  display: block;
  opacity: 0;
  transition: opacity var(--switch-motion);
}
.shot.ready {
  opacity: 1;
}
.shot.cached { transition: none }
.orbit-lines {
  position: absolute;
  left: -22%;
  top: 22%;
  width: 147%;
  height: 53%;
  transform: rotate(-23deg);
  border-radius: 50%;
  border: 1px solid #fff2;
}
.orbit-lines::after {
  content: '';
  position: absolute;
  inset: -11%;
  border: 1px solid #fff3;
  border-radius: 50%;
  transform: rotate(12deg);
}
.print {
  height: 64%;
  aspect-ratio: 2/3;
  position: absolute;
  right: 12%;
  top: 10%;
  box-shadow: 0 20px 52px #0005;
  transform: rotate(5deg);
  border-radius: 6px;
  overflow: hidden;
}
.print :deep(img),
.print :deep(.placeholder) {
  width: 100%;
  height: 100%;
}
@media (max-width: 800px) {
  .print {
    height: 45%;
    right: 19%;
  }
}
</style>
