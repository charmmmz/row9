import { ref, computed } from 'vue'
import { useQuery, useQueryClient, useIsMutating, useMutation } from '@tanstack/vue-query'
import { allowed, request, title, type Film } from './api'
import { baseLayout, bookmarkKey, type DiscoverySettings } from './discoverModel'

const prefsKey = ['discover-settings']
export function useDiscoverySettings() {
  const cache = useQueryClient()
  const message = ref('')
  const query = useQuery({
    queryKey: prefsKey,
    queryFn: ({ signal }) => request<DiscoverySettings>('discover/preferences', signal),
    enabled: allowed('探索'),
    retry: false,
    staleTime: 60000,
    refetchOnWindowFocus: 'always',
  })
  const count = useIsMutating({ mutationKey: prefsKey })
  const submitting = ref(false)
  const write = useMutation({
    mutationKey: prefsKey,
    mutationFn: (values: Record<string, unknown>) =>
      request<DiscoverySettings>('discover/preferences', undefined, values),
    onSuccess: (data, { action }) => {
      cache.setQueryData(prefsKey, data)
      if (action === 'save' || action === 'unsave')
        cache.invalidateQueries({ queryKey: ['following', 'agenda'] })
    },
  })
  const busy = computed(() => submitting.value || !!count.value || write.isPending.value)
  const settings = query.data
  async function change(action: string, values: Record<string, unknown> = {}) {
    const revision = settings.value?.revision
    if (!revision || busy.value) return false
    submitting.value = true
    message.value = ''
    try {
      await cache.cancelQueries({ queryKey: prefsKey })
      await write.mutateAsync({ ...values, action, revision })
      return true
    } catch (e) {
      message.value = (e as Error).message
      if ((e as { status?: number }).status === 409 || action === 'save' || action === 'unsave')
        await query.refetch()
      return false
    } finally {
      submitting.value = false
    }
  }
  const favorite = (film: Film) =>
    settings.value?.saved?.find((item) => bookmarkKey(item) === bookmarkKey(film) ||
      (!!film.item_id && item.item_id === film.item_id && item.type === film.type))
  const saved = (film: Film) => !!favorite(film)
  const toggle = (film: Film) => {
    if (busy.value || query.isFetching.value) return
    if (settings.value?.favorites_error || query.error.value) return query.refetch({ cancelRefetch: false })
    const key = bookmarkKey(film)
    const existing = favorite(film)
    if (existing) return change('unsave', { key: existing.key })
    // Omit playback progress, credentials, third-party links, and the server URL.
    return change('save', {
      key,
      card: {
        title: title(film),
        type: film.type,
        year: film.year,
        tmdbid: film.tmdbid,
        image: film.image,
        item_id: film.item_id,
      },
    })
  }
  return {
    settings,
    busy,
    refreshing: query.isFetching,
    change,
    message,
    saved,
    toggle,
    layout: computed(() => settings.value?.layout || baseLayout()),
    error: query.error,
    retry: query.refetch,
  }
}
