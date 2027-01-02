import { nextTick, shallowReactive } from 'vue'
import { useQueryClient, type QueryClient } from '@tanstack/vue-query'
import { request, title, type Film } from './api'

type Target = { type: 'MOV' | 'TV'; id: string; title: string; season?: number; episode?: number }
type SearchState = { busy?: boolean; id?: string; error?: string }
type Entry = { state: SearchState; owner?: symbol }
const sessions = new WeakMap<QueryClient, Map<string, Entry>>()
const validID = (id: unknown): id is string => typeof id === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(id)

export function searchTarget(film: Film, season?: number, episode?: number): Target {
  return {
    type: film.type || 'MOV',
    id: String(film.tmdbid),
    title: title(film),
    ...(film.type === 'TV' && season ? { season, episode: episode || undefined } : {}),
  }
}

// The same title can have a whole-season request and several episode requests in flight.
function key(target: Target) {
  return [target.type, target.id, target.season || 0, target.episode || 0].join(':')
}

// A replacement is valid only when replaying the same stored criteria.
export function updateSearchResult(cache: QueryClient, previous: string, replacement?: string) {
  const searches = sessions.get(cache)
  if (!searches || !previous) return
  for (const [scope, entry] of searches) {
    if (entry.state.id !== previous) continue
    if (validID(replacement)) searches.set(scope, { state: { id: replacement } })
    else searches.delete(scope)
  }
}

function sessionSearches(cache: QueryClient) {
  const existing = sessions.get(cache)
  if (existing) return existing
  const searches = shallowReactive(new Map<string, Entry>())
  sessions.set(cache, searches)
  return searches
}

export function useResourceSearch() {
  const cache = useQueryClient()
  const searches = sessionSearches(cache)
  const owner = Symbol()
  const state = (target: Target): SearchState => {
    const entry = searches.get(key(target))
    // A submission error belongs only to the control where it happened.
    return entry && (!entry.owner || entry.owner === owner) ? entry.state : {}
  }

  async function find(target: Target) {
    const previous = state(target)
    if (previous.busy || previous.id) return
    const trigger = typeof document !== 'undefined' ? document.activeElement : null
    const parent = trigger?.matches('button:focus-visible') ? trigger.parentElement : null
    const panel = parent?.closest('.fd-layout')
    const scope = key(target)
    searches.delete(scope)
    searches.set(scope, { state: { busy: true } })
    try {
      const { search_id: id } = await request<{ search_id: string }>('searches', undefined, target)
      if (!validID(id)) throw new Error('未能获取搜索任务，请重试')
      searches.set(scope, { state: { id } })
      void cache.invalidateQueries({ queryKey: ['search-tasks'] })
      return id
    } catch (e) {
      searches.set(scope, { owner, state: { error: (e as Error).message } })
    } finally {
      // Keep a bounded list of recent links without ever evicting an in-flight search.
      if (searches.size > 100) {
        for (const [candidate, entry] of searches) {
          if (entry.state.busy || candidate === scope) continue
          searches.delete(candidate)
          if (searches.size <= 100) break
        }
      }
      if (parent && trigger instanceof HTMLButtonElement) {
        await nextTick()
        // Restore keyboard focus only if disabling the submit button dropped it.
        if (document.activeElement === document.body) {
          const id = searches.get(scope)?.state.id
          const selector = `a[href="/resources/${id}"]`
          const next = id && !trigger.isConnected
            ? parent.querySelector<HTMLAnchorElement>(selector) ?? panel?.querySelector<HTMLAnchorElement>(selector)
            : trigger
          next?.focus({ preventScroll: true })
        }
      }
    }
  }
  return { state, find }
}
