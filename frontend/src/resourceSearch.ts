import { nextTick, reactive } from 'vue'
import { useQueryClient } from '@tanstack/vue-query'
import { request, title, type Film } from './api'

type Target = { type: 'MOV' | 'TV'; id: string; title: string; season?: number; episode?: number }
type SearchState = { busy?: boolean; id?: string; error?: string }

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

export function useResourceSearch() {
  const cache = useQueryClient()
  const searches = reactive(new Map<string, SearchState>())
  const state = (target: Target): SearchState => searches.get(key(target)) ?? {}

  async function find(target: Target) {
    const previous = state(target)
    if (previous.busy || previous.id) return
    const trigger = typeof document !== 'undefined' ? document.activeElement : null
    const parent = trigger?.matches('button:focus-visible') ? trigger.parentElement : null
    const panel = parent?.closest('.fd-layout')
    const scope = key(target)
    searches.set(scope, { busy: true })
    try {
      const { search_id: id } = await request<{ search_id: string }>('searches', undefined, target)
      if (typeof id !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(id))
        throw new Error('未能获取搜索任务，请重试')
      searches.set(scope, { id })
      void cache.invalidateQueries({ queryKey: ['search-tasks'] })
      return id
    } catch (e) {
      searches.set(scope, { error: (e as Error).message })
    } finally {
      if (parent && trigger instanceof HTMLButtonElement) {
        await nextTick()
        // Restore keyboard focus only if disabling the submit button dropped it.
        if (document.activeElement === document.body) {
          const id = searches.get(scope)?.id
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
