import { computed, onMounted, onUnmounted, ref } from 'vue'
import { sizedBackdrop } from './artwork'
import type { StillMode } from './framing'

// Measure the image box, not the window. A split pane can change width without
// a viewport resize, and moving between displays can change only the pixel ratio.
export function useBackdropSize(source: () => string, mode?: () => StillMode) {
  const host = ref<HTMLElement>()
  const size = ref({ w: 0, h: 0 })
  const scale = ref(window.devicePixelRatio)
  const observer = new ResizeObserver(([entry]) => {
    if (entry) size.value = { w: entry.contentRect.width, h: entry.contentRect.height }
  })
  let resolution: MediaQueryList
  function observeScale() {
    scale.value = window.devicePixelRatio
    resolution = window.matchMedia(`(resolution: ${scale.value}dppx)`)
    resolution.addEventListener('change', observeScale, { once: true })
  }
  onMounted(() => {
    observer.observe(host.value!)
    observeScale()
  })
  onUnmounted(() => {
    observer.disconnect()
    resolution.removeEventListener('change', observeScale)
  })
  const request = computed<{ src: string; url: string; pixels: number } | undefined>((previous) => {
    const src = source()
    const { w, h } = size.value
    if (!src) return
    if (!w || !h) return previous?.src === src ? previous : undefined
    const kind = mode?.()
    const width = kind === 'detail' ? Math.min(w, h * 16 / 9)
      : kind === 'lineup' ? Math.min(w, h * 3) : Math.max(w, h * 16 / 9)
    const pixels = Math.ceil(width * scale.value)
    if (previous?.src === src && pixels <= previous.pixels) return previous
    const url = kind === 'portrait' ? src : sizedBackdrop(src, pixels)
    return previous?.src === src && previous.url === url ? previous : { src, url, pixels }
  })
  function measure() {
    const box = host.value?.getBoundingClientRect()
    if (box) size.value = { w: box.width, h: box.height }
  }
  return { host, size, request, measure }
}
