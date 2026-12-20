import { computed, onScopeDispose, reactive, shallowRef, watch } from 'vue'
import { titleLogo } from './artwork.ts'

export type LogoSources = { local?: string; online?: string; pending: boolean }

async function preload(url: string) {
  const image = new Image()
  image.fetchPriority = 'high'
  image.src = url
  await image.decode()
  return image.naturalWidth > image.naturalHeight ? image : null
}

// The key includes account, media type and library copy. Keep each request
// with its own entry so an older response can never overwrite a newer tag.
export function createLogoCache(load = preload) {
  type Entry = {
    url: string
    request: Promise<HTMLImageElement | null>
    image?: HTMLImageElement
    until: number
  }
  const entries = new Map<string, Entry>()
  function read(key: string) {
    const entry = entries.get(key)
    if (entry && entry.until > Date.now()) return entry
    entries.delete(key)
  }
  return {
    read,
    get(key: string, url: string) {
      const cached = read(key)
      if (cached?.url === url) return cached.request
      entries.delete(key)
      if (entries.size >= 32) entries.delete(entries.keys().next().value!)
      const request = load(url).catch(() => null)
      const entry: Entry = { url, request, until: Date.now() + 300_000 }
      entries.set(key, entry)
      request.then(image => {
        if (image) entry.image = image
        else if (entries.get(key) === entry) entries.delete(key)
      })
      return request
    },
    forget(key: string) { entries.delete(key) },
  }
}

const cache = createLogoCache()
const logoWaitMs = 800

// undefined reserves space, null commits to text. Loading continues after
// the deadline for the next opening, without changing this presentation.
export function useTitleLogo(key: string, sources: () => LogoSources, store = cache) {
  const failed = reactive(new Set<string>())
  const source = computed(() => titleLogo(sources().local, sources().online, failed))
  const cached = store.read(key)
  const reuse = source.value ? cached?.url === source.value : sources().pending
  const chosen = shallowRef<HTMLImageElement | null | undefined>(reuse ? cached?.image : undefined)
  const deadline = performance.now() + logoWaitMs
  const timer = setTimeout(() => finish(null), logoWaitMs)
  onScopeDispose(() => clearTimeout(timer))
  function finish(image: HTMLImageElement | null) {
    clearTimeout(timer)
    if (chosen.value === undefined) chosen.value = performance.now() < deadline ? image : null
  }
  watch([source, () => !source.value && sources().pending], async ([url, waiting], _, cleanup) => {
    if (waiting) return
    if (!url) {
      store.forget(key)
      finish(null)
      return
    }
    let current = true
    cleanup(() => { current = false })
    const image = await store.get(key, url)
    if (!current) return
    if (image) finish(image)
    else failed.add(url)
  }, { immediate: true })
  return chosen
}
