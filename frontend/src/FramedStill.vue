<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import { detailFocus, readRegion, stillLayout, type Region, type StillMode } from './framing'
import LineupStill from './LineupStill.vue'

const props = defineProps<{ src: string; mode: StillMode; priority?: 'high' | 'low'; continuous?: boolean }>()
const emit = defineEmits<{ error: [url: string]; load: [] }>()
const host = ref<HTMLElement>()
const size = ref({ w: 0, h: 0 })
const scene = ref<{ url: string; ratio: number; bounds?: Region }>()
const observer = new ResizeObserver(([entry]) => {
  if (entry) size.value = { w: entry.contentRect.width, h: entry.contentRect.height }
})
onMounted(() => observer.observe(host.value!))
onUnmounted(() => observer.disconnect())

watch(() => props.src, async (src, _, cleanup) => {
  const controller = new AbortController()
  let blob = ''
  scene.value = undefined
  cleanup(() => {
    controller.abort()
    if (blob) URL.revokeObjectURL(blob)
  })
  if (!src) return
  try {
    const portrait = props.mode === 'portrait'
    const framed = portrait ? src.startsWith('/tmdb/image?') : /^\/(tmdb|mediaserver)\/image\?/.test(src)
    const url = framed ? src + '&framing=' + (portrait ? 'portrait' : '1') : src
    const response = await fetch(url, {
      signal: controller.signal, priority: props.priority, mode: 'same-origin',
    })
    if (!response.ok) throw new Error()
    const data = await response.blob()
    if (controller.signal.aborted) return
    blob = URL.createObjectURL(data)
    const image = new Image()
    image.src = blob
    await image.decode()
    // A server may substitute the primary poster for a missing backdrop.
    if (!portrait && image.naturalWidth <= image.naturalHeight) throw new Error()
    if (controller.signal.aborted) return
    const bounds = readRegion(response.headers.get('X-Row9-Frame'))
    scene.value = { url: blob, ratio: image.naturalWidth / image.naturalHeight,
      bounds: props.mode === 'detail' ? detailFocus(bounds, readRegion(response.headers.get('X-Row9-Faces'))) : bounds }
    emit('load')
  } catch {
    if (!controller.signal.aborted) emit('error', src)
  }
}, { immediate: true })

const composition = computed(() => {
  const { w, h } = size.value
  if (!scene.value || !w || !h) return
  const { width, height, x, y, left, right, top, bottom } = stillLayout(w, h, scene.value.ratio, props.mode, scene.value.bounds)
  const fade = (angle: number, a: number, b: number) =>
    'linear-gradient(' + angle + 'deg, transparent, black ' + a * 100 + '%, black ' + (1 - b) * 100 + '%, transparent)'
  return {
    width: width + 'px', height: height + 'px', left: x + 'px', top: y + 'px',
    maskImage: props.mode === 'portrait' ? undefined : [fade(90, left, right), fade(180, top, bottom)].join(','),
    backgroundImage: 'url("' + scene.value.url + '")',
  }
})
</script>

<template>
  <span ref="host" class="framed-still" :class="{ panorama: mode === 'lineup' }" aria-hidden="true">
    <LineupStill v-if="continuous && scene && size.w && size.h" :scene="scene" :size="size" />
    <template v-else-if="scene && composition">
      <span v-if="mode !== 'portrait'" class="extension" :style="{ backgroundImage: composition.backgroundImage }"></span>
      <span class="subject" :style="composition"></span>
    </template>
  </span>
</template>

<style scoped>
.framed-still { position: absolute; inset: 0; display: block; overflow: hidden; pointer-events: none }
.extension, .subject { position: absolute; display: block; background-position: center; background-repeat: no-repeat }
.extension { inset: -12%; background-size: cover; filter: blur(16px) brightness(.78) }
.subject { background-size: 100% 100%; mask-composite: intersect }
.panorama .extension { opacity: .52; mask-image: linear-gradient(90deg, transparent 12%, #0001 32%, black 80%) }
</style>
