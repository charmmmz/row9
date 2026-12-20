import { computed, onScopeDispose, reactive, shallowRef, watch } from 'vue'
import { titleLogo } from './artwork.ts'
import type { Film } from './api'

export type LogoSources = { local?: string; online?: string; pending: boolean }

export function logoKey(film: Film, scope: string, library: boolean) {
  const id = String(film.tmdbid || '')
  const local = library && (!!film.item_id || /^[1-9]\d{0,15}$/.test(id))
  return JSON.stringify([scope, film.type || 'MOV', id || film.key, film.item_id || '', local])
}

async function preload(url: string, background = false) {
  const image = new Image()
  image.fetchPriority = background ? 'low' : 'high'
  image.src = background ? url + '&preload=1' : url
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
    get(key: string, url: string, background = false) {
      const cached = read(key)
      if (cached && (background || cached.url === url)) return cached.request
      entries.delete(key)
      if (entries.size >= 32) entries.delete(entries.keys().next().value!)
      const request = load(url, background).catch(() => null)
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

export async function preloadLogos(
  films: Film[], scope: string, library: boolean,
  lookup: (items: string[][]) => Promise<(string | null)[]>,
  signal: AbortSignal, store = cache,
) {
  const cards = new Map<string, string[]>()
  for (const film of films) {
    const id = String(film.tmdbid || '')
    const item = film.item_id || ''
    if ((!id && !item) || (id && !/^[1-9]\d{0,15}$/.test(id)) || (item && !/^[a-zA-Z0-9-]{1,128}$/.test(item))) continue
    const key = logoKey(film, scope, library)
    if (!store.read(key)) cards.set(key, [film.type || 'MOV', id, item])
    if (cards.size === 16) break
  }
  if (!cards.size || signal.aborted) return
  const paths = await lookup([...cards.values()])
  if (signal.aborted || paths.length !== cards.size) return
  const jobs = [...cards].entries()
  async function worker() {
    for (const [i, [key, [kind, id, item]]] of jobs) {
      if (signal.aborted) return
      const path = paths[i]
      if (!path || store.read(key)) continue
      const url = titleLogo(library ? path : undefined, path, new Set())
      if (!url) continue
      const query = new URLSearchParams(url.split('?')[1])
      if (url.startsWith('/mediaserver/') && (!query.get('tag') || (item && query.get('item_id') !== item))) continue
      if (url.startsWith('/tmdb/') && (query.get('kind') !== kind || query.get('id') !== id)) continue
      await store.get(key, url, true)
    }
  }
  await Promise.all([worker(), worker()])
}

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
  let closed = false
  onScopeDispose(() => { closed = true; clearTimeout(timer) })
  if (reuse && cached && !cached.image) {
    cached.request.then(image => {
      if (!closed && image && cached === store.read(key) && (!source.value || source.value === cached.url)) finish(image)
    })
  }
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
