<script setup lang="ts">
import { computed } from 'vue'
import { lineupLayout, type Region } from './framing'

const props = defineProps<{
  scene: { url: string; ratio: number; bounds?: Region }
  size: { w: number; h: number }
}>()
const shot = computed(() => lineupLayout(props.size.w, props.size.h, props.scene.ratio, props.scene.bounds))
const geometry = computed(() => {
  const { width, height, x, y, top, bottom } = shot.value
  return {
    '--image': 'url("' + props.scene.url + '")',
    '--edge': x + 'px', '--width': width + 'px', '--y': y + 'px', '--height': height + 'px',
    '--vertical': top || bottom
      ? `linear-gradient(transparent ${y}px, black ${y + top * height}px, black ${y + (1 - bottom) * height}px, transparent ${y + height}px)`
      : 'none',
  }
})
</script>

<template>
  <span class="scene" :class="{ tight: shot.tight, full: shot.full }" :style="geometry">
    <span class="layer depth"></span>
    <span class="foreground">
      <span class="layer medium"></span>
      <span class="layer near"></span>
      <span class="layer clear"></span>
    </span>
  </span>
</template>

<style scoped>
.scene, .foreground, .layer, .scene::after { position: absolute; inset: 0 }
.scene {
  background: var(--paper);
  mask-image: linear-gradient(90deg, transparent 20%, #00000004 26%, #00000017 32%, #0000003b 38%,
    #00000074 44%, #000000ac 50%, #000000d9 56%, #000000f5 62%, black 68%);
}
@container (max-width: 470px) {
  .scene { mask-image: linear-gradient(90deg, transparent 28%, #0001 38%, #0004 46%, #000a 55%, #000e 65%, black 72%) }
}
.foreground { mask-image: var(--vertical) }
/* Only paint the visible part of the reflection. Share the exact edge pixels
   with the sharp shot, then progressively soften them towards the title. */
.layer::before, .layer::after {
  content: '';
  position: absolute;
  top: var(--y);
  height: var(--height);
  background: var(--image) left center / 100% 100% no-repeat;
}
.layer::after { left: var(--edge); width: var(--width) }
.layer::before {
  left: 0;
  width: calc(var(--edge) + 1px);
  transform: scaleX(-1);
  background-size: max(100%, var(--width) * var(--stretch)) 100%;
}
.depth::before, .depth::after { top: min(0px, var(--y)); height: max(100%, var(--height)) }
.depth { --stretch: 3.5; filter: blur(4.6cqw) brightness(.78) }
.medium {
  --stretch: 3;
  filter: blur(1.65cqw) brightness(.94);
  mask-image: linear-gradient(90deg, transparent calc(var(--edge) - 26%), #0009 calc(var(--edge) - 13%), black calc(var(--edge) - 3%));
}
.near {
  --stretch: 2;
  filter: blur(.46cqw);
  mask-image: linear-gradient(90deg, transparent calc(var(--edge) - 11%), #0008 calc(var(--edge) - 5.8%), black calc(var(--edge) - 1%));
}
.clear {
  --stretch: 1.5;
  mask-image: linear-gradient(90deg, transparent calc(var(--edge) - 2.7%), #0003 calc(var(--edge) - 1.1%),
    #0009 var(--edge), #000e calc(var(--edge) + 1.4%), black calc(var(--edge) + 2.8%));
}
/* When the group reaches the edge, shorten the reflection to avoid a second face. */
.tight .depth { --stretch: 3.6; filter: blur(5.2cqw) brightness(.67) }
.tight .medium {
  --stretch: 4;
  filter: blur(2.3cqw) brightness(.84);
  mask-image: linear-gradient(96deg, transparent calc(var(--edge) - 14%), #0004 calc(var(--edge) - 7%), black calc(var(--edge) + 4%));
}
.tight .near {
  --stretch: 4;
  filter: blur(.77cqw);
  mask-image: linear-gradient(96deg, transparent calc(var(--edge) - 5.4%), #0005 calc(var(--edge) - 2%), black calc(var(--edge) + 2.7%));
}
.tight .clear {
  mask-image: linear-gradient(92deg, transparent calc(var(--edge) - .8%), #0002 var(--edge),
    #000b calc(var(--edge) + 1.6%), black calc(var(--edge) + 3.2%));
}
.scene::after {
  content: '';
  background: linear-gradient(color-mix(in srgb, var(--paper) 15%, transparent), transparent 10%,
    transparent 85%, color-mix(in srgb, var(--paper) 20%, transparent));
}
.full .depth { filter: blur(6cqw) brightness(.46) }
.full::after {
  background: radial-gradient(ellipse 16% 75% at calc(var(--edge) - 7%) 96%,
    color-mix(in srgb, var(--paper) 62%, transparent), transparent 87%);
}
</style>
