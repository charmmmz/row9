import { ref, onUnmounted } from 'vue'
import { useQueryClient } from '@tanstack/vue-query'
import { request, type Film, type Discovery } from './api'

export function useFeedback() {
  const cache = useQueryClient()
  const undoToken = ref('')
  const pending = ref(false)
  const error = ref('')
  let timer: number
  function clear() {
    clearTimeout(timer)
    error.value = ''
    undoToken.value = ''
  }
  function fail(reason: unknown) {
    clearTimeout(timer)
    error.value = (reason as Error).message
    timer = window.setTimeout(clear, undoToken.value ? 10000 : 5000)
  }
  onUnmounted(() => clearTimeout(timer))
  async function hide(film: Film, section: string) {
    if (pending.value) return false
    pending.value = true
    error.value = ''
    try {
      const result = await request<{ undo_token: string }>('discover/hide', undefined, {
        section,
        key: film.key,
      })
      await cache.cancelQueries({ queryKey: ['discover'] })
      cache.setQueryData<Discovery>(
        ['discover'],
        (data) =>
          data && {
            ...data,
            sections: data.sections.map((s) => ({ ...s, items: s.items.filter((i) => i.key !== film.key) })),
          },
      )
      clear()
      undoToken.value = result.undo_token
      timer = window.setTimeout(clear, 10000)
      return true
    } catch (reason) {
      fail(reason)
      return false
    } finally {
      pending.value = false
    }
  }
  async function undo() {
    if (!undoToken.value || pending.value) return
    pending.value = true
    clearTimeout(timer)
    error.value = ''
    try {
      await request('discover/undo', undefined, { token: undoToken.value })
      clear()
      await cache.invalidateQueries({ queryKey: ['discover'] })
    } catch (reason) {
      fail(reason)
    } finally {
      pending.value = false
    }
  }
  return { error, undoToken, pending, hide, undo }
}
