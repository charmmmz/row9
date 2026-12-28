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

// undefined reserves space, null commits to text. A late image is kept for the next opening.
function useLogoChoice(initial?: HTMLImageElement, wait = logoWaitMs) {
  const chosen = shallowRef<HTMLImageElement | null | undefined>(initial)
  const deadline = performance.now() + wait
  const timer = setTimeout(() => finish(null), wait)
  const controller = new AbortController()
  onScopeDispose(() => { controller.abort(); clearTimeout(timer) })
  function finish(image: HTMLImageElement | null) {
    clearTimeout(timer)
    if (!controller.signal.aborted && chosen.value === undefined)
      chosen.value = performance.now() < deadline ? image : null
  }
  return { chosen, finish, signal: controller.signal }
}

function checkedLogo(path: string | undefined, library: boolean, kind: string, id: string, item = '') {
  const url = titleLogo(library ? path : undefined, library ? undefined : path, new Set())
  if (!url) return ''
  const query = new URLSearchParams(url.split('?')[1])
  if (library) return query.get('tag') && query.get('item_id') && (!item || query.get('item_id') === item) ? url : ''
  return query.get('kind') === kind && query.get('id') === id ? url : ''
}

// Only the open task asks for live artwork. A queue refresh may replace the row
// object while the work (and this heading's deadline) stays the same.
export function useTaskLogo(
  film: Film, scope: string, library: boolean,
  lookup: (path: string, signal: AbortSignal) => Promise<{ metadata?: { logo?: string }; logo?: string }>,
  store = cache, wait = logoWaitMs,
) {
  const id = String(film.tmdbid || ''), kind = film.type
  if (!/^[1-9]\d{0,15}$/.test(id) || (kind !== 'MOV' && kind !== 'TV')) return shallowRef(null)
  const key = logoKey(film, scope, library)
  const cached = store.read(key)
  if (cached?.image) return shallowRef(cached.image)
  const { chosen, finish, signal } = useLogoChoice(undefined, wait)
  const path = 'films/' + kind + '/' + id
  const load = async () => {
    if (cached) {
      const image = await cached.request
      if (image && store.read(key) === cached) return image
    }
    if (library && !signal.aborted) {
      const item = film.item_id ? '&item=' + encodeURIComponent(film.item_id) : ''
      const data = await lookup(path + '/library?metadata=1&fields=logo' + item, signal).catch(() => undefined)
      const url = checkedLogo(data?.metadata?.logo, true, kind, id, film.item_id)
      if (url && !signal.aborted) {
        const image = await store.get(key, url)
        if (image) return image
      }
    }
    if (signal.aborted) return null
    const data = await lookup(path + '/info?fields=logo', signal)
    const url = checkedLogo(data.logo, false, kind, id)
    return url && !signal.aborted ? store.get(key, url) : null
  }
  load().then(finish, () => finish(null))
  return chosen
}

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
      const url = checkedLogo(path, library && path.startsWith('/mediaserver/'), kind, id, item)
      if (!url) continue
      await store.get(key, url, true)
    }
  }
  await Promise.all([worker(), worker()])
}

export function useTitleLogo(key: string, sources: () => LogoSources, store = cache) {
  const failed = reactive(new Set<string>())
  const source = computed(() => titleLogo(sources().local, sources().online, failed))
  const cached = store.read(key)
  const reuse = source.value ? cached?.url === source.value : sources().pending
  const { chosen, finish } = useLogoChoice(reuse ? cached?.image : undefined)
  if (reuse && cached && !cached.image) {
    cached.request.then(image => {
      if (image && cached === store.read(key) && (!source.value || source.value === cached.url)) finish(image)
    })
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
