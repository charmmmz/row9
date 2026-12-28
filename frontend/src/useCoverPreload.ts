import { onScopeDispose, ref, shallowRef, watch } from 'vue'
import { allowed, type Film } from './api'
import { imageUrl, sizedBackdrop } from './artwork'
import { savingData } from './coverImages'
import { useDiscoveryLogos } from './discoveryLogos'
import { activityFilm } from './filmCommands'
import type { Activity } from './activity'
import type { Job } from './queue'

// Keep a few decoded stills for this page. Use the exact size and framing
// variant the visible card will request. Do not probe private library items.
export function useCoverHints<T>(source: (item: T) => string | undefined, framed = false) {
  const root = ref<HTMLElement>()
  const recent = new Map<string, HTMLImageElement>()
  function warm(items: T[]) {
    if (savingData() || !navigator.onLine || document.hidden || matchMedia('(max-width:800px)').matches) return
    const box = root.value?.querySelector('.cover-stage')?.getBoundingClientRect()
    if (!box?.width || !box.height) return
    const pixels = Math.ceil(Math.max(box.width, box.height * 16 / 9) * devicePixelRatio)
    for (const item of items) {
      const src = imageUrl(source(item))
      if (!src.startsWith('/tmdb/image?')) continue
      const url = sizedBackdrop(src, pixels) + (framed ? '&framing=1' : '')
      if (recent.has(url)) continue
      const image = new Image()
      image.fetchPriority = 'low'
      image.src = url
      if (recent.size >= 4) recent.delete(recent.keys().next().value!)
      recent.set(url, image)
      image.decode().catch(() => { if (recent.get(url) === image) recent.delete(url) })
    }
    return true
  }
  let hover: number | undefined
  function cancel() { clearTimeout(hover) }
  function intent(item: T) {
    cancel()
    hover = window.setTimeout(() => warm([item]), 100)
  }
  onScopeDispose(() => { cancel(); recent.clear() })
  return { root, warm, intent, cancel }
}

type Row = Activity | Job
export function useCoverPreload(rows: () => Row[], framed = false) {
  const logos = shallowRef<Film[]>([])
  useDiscoveryLogos(() => logos.value)
  const hints = useCoverHints<Row>(row => {
    if ('review' in row && row.review) return
    const film = activityFilm(row)
    if (film && (!framed || allowed('资源搜索'))) logos.value = [film, ...logos.value.slice(0, 1)]
    return row.backdrop
  }, framed)

  // Let the selected card go first. Polling and pagination should not
  // continually fetch new cards while the reader stays on the same page.
  watch([hints.root, () => rows().slice(0, 4).map(row => row.id).join(',')], (_, __, cleanup) => {
    const timer = window.setTimeout(() => {
      const nodes = hints.root.value?.querySelectorAll<HTMLElement>('[data-entry]') ?? []
      const visible = new Set<string>()
      for (const node of nodes) {
        const box = node.getBoundingClientRect()
        if (box.top >= innerHeight) break
        if (box.height && box.bottom > 0 && !node.matches('.chosen,.current')) visible.add(node.dataset.entry!)
        if (visible.size === 2) break
      }
      if (visible.size) hints.warm(rows().filter(row => visible.has(String(row.id))))
    }, 120)
    cleanup(() => clearTimeout(timer))
  }, { flush: 'post' })
  return hints
}
