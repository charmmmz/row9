<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { detailShade, readRegion, stillLayout, type DetailShade, type Region, type StillMode } from './framing'
import { useBackdropSize } from './useBackdropSize'
import LineupStill from './LineupStill.vue'

const props = defineProps<{ src: string; mode: StillMode; priority?: 'high' | 'low'; continuous?: boolean }>()
const emit = defineEmits<{ error: [url: string]; load: []; shade: [value?: DetailShade] }>()
const { host, size, request } = useBackdropSize(() => props.src, () => props.mode)
const scene = ref<{ url: string; ratio: number; bounds?: Region; faces?: Region }>()
const shade = computed(() => props.mode === 'detail' && scene.value
  ? detailShade(size.value.w, size.value.h, scene.value.ratio, scene.value.faces)
  : undefined)
watch(shade, value => emit('shade', value))
function release() {
  if (scene.value) URL.revokeObjectURL(scene.value.url)
  scene.value = undefined
}
onBeforeUnmount(() => {
  if (shade.value) emit('shade')
  release()
})

watch(request, async (next, previous, cleanup) => {
  if (next?.src !== previous?.src) release()
  if (!next) return
  const controller = new AbortController()
  cleanup(() => controller.abort())
  const portrait = props.mode === 'portrait'
  const framed = portrait ? next.src.startsWith('/tmdb/image?') : /^\/(tmdb|mediaserver|fanart)\/image\?/.test(next.src)
  for (const src of new Set([next.url, next.src])) {
    let blob = ''
    try {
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
      if (controller.signal.aborted) return
      // A server may substitute the primary poster for a missing backdrop.
      if (!portrait && image.naturalWidth <= image.naturalHeight) throw new Error()
      release()
      scene.value = { url: blob, ratio: image.naturalWidth / image.naturalHeight,
        bounds: readRegion(response.headers.get('X-Row9-Frame')),
        faces: props.mode === 'detail' ? readRegion(response.headers.get('X-Row9-Faces')) : undefined }
      blob = ''
      emit('load')
      return
    } catch {
      // Keep a decoded still during resize, even if the higher resolution fails.
      if (controller.signal.aborted || scene.value) return
    } finally {
      if (blob) URL.revokeObjectURL(blob)
    }
  }
  emit('error', next.src)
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
  <span ref="host" class="framed-still" :class="{ panorama: mode === 'lineup', detail: mode === 'detail' }" aria-hidden="true">
    <LineupStill v-if="continuous && scene && size.w && size.h" :scene="scene" :size="size" />
    <template v-else-if="scene && composition">
      <span v-if="mode !== 'portrait' && mode !== 'detail'" class="extension" :style="{ backgroundImage: composition.backgroundImage }"></span>
      <span class="subject" :style="composition"></span>
    </template>
  </span>
</template>

<style scoped>
.framed-still { position: absolute; inset: 0; display: block; overflow: hidden; pointer-events: none }
.framed-still.detail { background: #0b0e10 }
.extension, .subject { position: absolute; display: block; background-position: center; background-repeat: no-repeat }
.extension { inset: -12%; background-size: cover; filter: blur(16px) brightness(.78) }
.subject { background-size: 100% 100%; mask-composite: intersect }
.panorama .extension { opacity: .52; mask-image: linear-gradient(90deg, transparent 12%, #0001 32%, black 80%) }
</style>
